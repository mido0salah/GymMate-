import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { errorResponses } from "./schemas.js";
import type { ObjectStorage } from "../lib/storage.js";
import { badRequest } from "../lib/errors.js";
import { deleteAccount, deletionBlockers, exportData, type AuthAdmin } from "../services/account.js";

const ProfileIn = z
  .object({
    displayName: z.string().trim().min(1).max(80),
    birthDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).nullable(),
    sex: z.enum(["male", "female"]).nullable(),
    heightCm: z.number().min(80).max(260).nullable(),
    weightKg: z.number().min(25).max(350).nullable(),
    goal: z.enum(["lose_fat", "build_muscle", "tone", "maintain"]).nullable(),
    activityLevel: z.enum(["sedentary", "light", "moderate", "active", "very_active"]).nullable(),
    experience: z.enum(["beginner", "intermediate", "advanced"]).nullable(),
    language: z.enum(["ar", "en"]),
  })
  .partial()
  .strict();

const ProfileOut = z.object({
  displayName: z.string(),
  avatarPath: z.string().nullable(),
  birthDate: z.string().nullable(),
  sex: z.string().nullable(),
  heightCm: z.number().nullable(),
  weightKg: z.number().nullable(),
  goal: z.string().nullable(),
  activityLevel: z.string().nullable(),
  experience: z.string().nullable(),
  language: z.string(),
});

const MeOut = z.object({
  id: z.string(),
  email: z.string().nullable(),
  phone: z.string().nullable(),
  country: z.string(),
  profile: ProfileOut,
  roles: z.array(z.object({ role: z.string(), gymId: z.string().nullable(), branchId: z.string().nullable() })),
});

export const meRoutes: FastifyPluginAsyncZod<{ db: Db; storage?: ObjectStorage | null; authAdmin?: AuthAdmin | null }> = async (app, { db, storage = null, authAdmin = null }) => {
  // ---------------------------------------------------------------- privacy
  app.get("/me/export", { schema: { tags: ["me"], summary: "Download everything we hold about me (JSON)" } }, async (req, reply) => {
    const data = await exportData(db, req.user.id);
    return reply.header("content-disposition", `attachment; filename="gymmate-${new Date().toISOString().slice(0, 10)}.json"`).header("cache-control", "no-store").send(data);
  });

  const Blocker = z.object({ code: z.string(), en: z.string(), ar: z.string() });
  app.get("/me/deletion-check", { schema: { tags: ["me"], summary: "Can I delete my account now", response: { 200: z.object({ canDelete: z.boolean(), blockers: z.array(Blocker) }) } } }, async (req) => {
    const blockers = await deletionBlockers(db, req.user.id);
    return { canDelete: blockers.length === 0, blockers };
  });

  app.post(
    "/me/delete",
    { schema: { tags: ["me"], summary: "Delete my account and personal data", body: z.object({ confirm: z.string() }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      if (req.body.confirm !== "DELETE") throw badRequest('Send {"confirm": "DELETE"}');
      await deleteAccount(db, storage, req.user.id, req.auditCtx, authAdmin, (msg, err) => req.log.warn({ err }, msg));
      return reply.code(204).send(null);
    },
  );

  app.addHook("onRequest", app.authenticate);

  const loadProfile = async (userId: string) => {
    const p = await db.selectFrom("profiles").selectAll().where("user_id", "=", userId).executeTakeFirstOrThrow();
    return {
      displayName: p.display_name,
      avatarPath: p.avatar_path,
      birthDate: p.birth_date as string | null,
      sex: p.sex,
      heightCm: p.height_cm === null ? null : Number(p.height_cm),
      weightKg: p.weight_kg === null ? null : Number(p.weight_kg),
      goal: p.goal,
      activityLevel: p.activity_level,
      experience: p.experience,
      language: p.language,
    };
  };

  app.get("/me", { schema: { tags: ["me"], summary: "Current user, profile and roles", response: { 200: MeOut, ...errorResponses } } }, async (req) => ({
    id: req.user.id,
    email: req.user.email,
    phone: req.user.phone,
    country: req.user.country,
    profile: await loadProfile(req.user.id),
    roles: req.authz.grants.map((g) => ({ role: g.role, gymId: g.gymId, branchId: g.branchId })),
  }));

  app.patch(
    "/me/profile",
    { schema: { tags: ["me"], summary: "Update my profile", body: ProfileIn, response: { 200: ProfileOut, ...errorResponses } } },
    async (req) => {
      const b = req.body;
      await db
        .updateTable("profiles")
        .set({
          ...(b.displayName !== undefined && { display_name: b.displayName }),
          ...(b.birthDate !== undefined && { birth_date: b.birthDate }),
          ...(b.sex !== undefined && { sex: b.sex }),
          ...(b.heightCm !== undefined && { height_cm: b.heightCm }),
          ...(b.weightKg !== undefined && { weight_kg: b.weightKg }),
          ...(b.goal !== undefined && { goal: b.goal }),
          ...(b.activityLevel !== undefined && { activity_level: b.activityLevel }),
          ...(b.experience !== undefined && { experience: b.experience }),
          ...(b.language !== undefined && { language: b.language }),
        })
        .where("user_id", "=", req.user.id)
        .execute();
      return loadProfile(req.user.id);
    },
  );

  app.put(
    "/me/devices",
    {
      schema: {
        tags: ["me"],
        summary: "Register this device for push notifications",
        body: z.object({
          token: z.string().min(10).max(4096),
          platform: z.enum(["android", "ios", "web"]),
          appVersion: z.string().max(20).optional(),
        }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { token, platform, appVersion } = req.body;
      // A token moves to whoever signed in last on that device.
      await db
        .insertInto("push_devices")
        .values({ user_id: req.user.id, token, platform, app_version: appVersion ?? null })
        .onConflict((oc) =>
          oc.column("token").doUpdateSet({ user_id: req.user.id, platform, app_version: appVersion ?? null, last_seen_at: new Date() }),
        )
        .execute();
      return reply.code(204).send(null);
    },
  );

  app.delete(
    "/me/devices",
    {
      schema: {
        tags: ["me"],
        summary: "Unregister a device (on sign-out)",
        body: z.object({ token: z.string().min(10).max(4096) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      await db.deleteFrom("push_devices").where("token", "=", req.body.token).where("user_id", "=", req.user.id).execute();
      return reply.code(204).send(null);
    },
  );
};
