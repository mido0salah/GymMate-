import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { forbidden, notFound } from "../lib/errors.js";
import { slugify, withSuffix } from "../lib/slug.js";
import { BranchOut, GymOut, Uuid, errorResponses, toBranch, toGym, patchOf } from "./schemas.js";

const GymIn = z.object({
  name: z.string().trim().min(2).max(80),
  city: z.string().trim().max(60).default(""),
  currency: z.enum(["EGP", "SAR", "AED", "USD"]).default("EGP"),
  firstBranch: z.object({ name: z.string().trim().min(2).max(80), address: z.string().trim().max(200).default("") }).optional(),
});

const GymPatch = z.object({ name: z.string().trim().min(2).max(80), city: z.string().trim().max(60), listed: z.boolean() }).partial().strict();

const BranchIn = z.object({
  name: z.string().trim().min(2).max(80),
  city: z.string().trim().max(60).default(""),
  address: z.string().trim().max(200).default(""),
  latitude: z.number().min(-90).max(90).nullable().default(null),
  longitude: z.number().min(-180).max(180).nullable().default(null),
  timezone: z.string().max(60).default("Africa/Cairo"),
  openingHours: z
    .partialRecord(z.enum(["sat", "sun", "mon", "tue", "wed", "thu", "fri"]), z.array(z.string().regex(/^\d{2}:\d{2}-\d{2}:\d{2}$/)).max(4))
    .default({}),
  /** Roughly how many people fit at once; drives the "busy" label members see. */
  capacity: z.number().int().min(1).max(5000).nullable().default(null),
  /** Public https links to photos of the branch (up to 8). */
  photoUrls: z.array(z.string().url().max(500).refine((u) => u.startsWith("https://"), "Use an https link")).max(8).default([]),
});
const BranchPatch = patchOf(BranchIn).extend({ status: z.enum(["active", "closed"]).optional() }).strict();

const GymParams = z.object({ gymId: Uuid });
const BranchParams = z.object({ gymId: Uuid, branchId: Uuid });

export const gymRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const getGym = async (gymId: string) => {
    const g = await db.selectFrom("gyms").selectAll().where("id", "=", gymId).executeTakeFirst();
    if (!g) throw notFound("Gym");
    return g;
  };

  app.post(
    "/gyms",
    { schema: { tags: ["gyms"], summary: "Register a gym (you become its owner)", body: GymIn, response: { 201: GymOut, ...errorResponses } } },
    async (req, reply) => {
      const { name, city, currency, firstBranch } = req.body;
      const gym = await db.transaction().execute(async (tx) => {
        let slug = slugify(name);
        for (let i = 0; ; i++) {
          const taken = await tx.selectFrom("gyms").select("id").where("slug", "=", slug).executeTakeFirst();
          if (!taken) break;
          if (i > 5) throw new Error("Could not allocate a slug");
          slug = withSuffix(slugify(name));
        }
        const g = await tx
          .insertInto("gyms")
          .values({ name, slug, city, currency, owner_user_id: req.user.id })
          .returningAll()
          .executeTakeFirstOrThrow();
        await tx.insertInto("user_roles").values({ user_id: req.user.id, role_code: "gym_owner", gym_id: g.id, granted_by: req.user.id }).execute();
        await tx
          .insertInto("gym_branches")
          .values({ gym_id: g.id, name: firstBranch?.name ?? name, city, address: firstBranch?.address ?? "", opening_hours: "{}" })
          .execute();
        await audit(tx, req.auditCtx, { action: "gym.created", entityType: "gym", entityId: g.id, gymId: g.id, after: g });
        return g;
      });
      return reply.code(201).send(toGym(gym));
    },
  );

  app.get(
    "/gyms",
    { schema: { tags: ["gyms"], summary: "Gyms I own or work at", response: { 200: z.object({ items: z.array(GymOut) }) } } },
    async (req) => {
      const ids = req.authz.gymIds();
      if (!ids.length) return { items: [] };
      const rows = await db.selectFrom("gyms").selectAll().where("id", "in", ids).orderBy("name").execute();
      return { items: rows.map(toGym) };
    },
  );

  app.get(
    "/gyms/:gymId",
    { schema: { tags: ["gyms"], params: GymParams, response: { 200: GymOut, ...errorResponses } } },
    async (req) => {
      if (!req.authz.scopeIn("gym.read", req.params.gymId)) throw notFound("Gym"); // don't reveal existence
      return toGym(await getGym(req.params.gymId));
    },
  );

  app.patch(
    "/gyms/:gymId",
    { schema: { tags: ["gyms"], params: GymParams, body: GymPatch, response: { 200: GymOut, ...errorResponses } } },
    async (req) => {
      req.authz.require("gym.update", req.params.gymId);
      const updated = await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("gyms").selectAll().where("id", "=", req.params.gymId).forUpdate().executeTakeFirst();
        if (!before) throw notFound("Gym");
        const after = await tx.updateTable("gyms").set(req.body).where("id", "=", before.id).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "gym.updated", entityType: "gym", entityId: before.id, gymId: before.id, before, after });
        return after;
      });
      return toGym(updated);
    },
  );

  // ------------------------------------------------------------ branches
  app.get(
    "/gyms/:gymId/branches",
    { schema: { tags: ["branches"], params: GymParams, response: { 200: z.object({ items: z.array(BranchOut) }), ...errorResponses } } },
    async (req) => {
      const scope = req.authz.scopeIn("gym.read", req.params.gymId);
      if (!scope) throw notFound("Gym");
      let q = db.selectFrom("gym_branches").selectAll().where("gym_id", "=", req.params.gymId);
      if (!scope.all) q = q.where("id", "in", scope.branchIds);
      return { items: (await q.orderBy("name").execute()).map(toBranch) };
    },
  );

  app.post(
    "/gyms/:gymId/branches",
    { schema: { tags: ["branches"], params: GymParams, body: BranchIn, response: { 201: BranchOut, ...errorResponses } } },
    async (req, reply) => {
      req.authz.require("branch.manage", req.params.gymId);
      const gym = await getGym(req.params.gymId);
      if (gym.status !== "active") throw forbidden("This gym is not active");
      const b = req.body;
      const branch = await db.transaction().execute(async (tx) => {
        const row = await tx
          .insertInto("gym_branches")
          .values({
            gym_id: gym.id, name: b.name, city: b.city, address: b.address, latitude: b.latitude, longitude: b.longitude,
            timezone: b.timezone, opening_hours: JSON.stringify(b.openingHours), capacity: b.capacity, photo_urls: b.photoUrls,
          })
          .returningAll()
          .executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "branch.created", entityType: "gym_branch", entityId: row.id, gymId: gym.id, after: row });
        return row;
      });
      return reply.code(201).send(toBranch(branch));
    },
  );

  app.patch(
    "/gyms/:gymId/branches/:branchId",
    { schema: { tags: ["branches"], params: BranchParams, body: BranchPatch, response: { 200: BranchOut, ...errorResponses } } },
    async (req) => {
      req.authz.require("branch.manage", req.params.gymId);
      const b = req.body;
      const branch = await db.transaction().execute(async (tx) => {
        const before = await tx
          .selectFrom("gym_branches")
          .selectAll()
          .where("id", "=", req.params.branchId)
          .where("gym_id", "=", req.params.gymId)
          .forUpdate()
          .executeTakeFirst();
        if (!before) throw notFound("Branch");
        const after = await tx
          .updateTable("gym_branches")
          .set({
            ...(b.name !== undefined && { name: b.name }),
            ...(b.city !== undefined && { city: b.city }),
            ...(b.address !== undefined && { address: b.address }),
            ...(b.latitude !== undefined && { latitude: b.latitude }),
            ...(b.longitude !== undefined && { longitude: b.longitude }),
            ...(b.timezone !== undefined && { timezone: b.timezone }),
            ...(b.openingHours !== undefined && { opening_hours: JSON.stringify(b.openingHours) }),
            ...(b.status !== undefined && { status: b.status }),
            ...(b.capacity !== undefined && { capacity: b.capacity }),
            ...(b.photoUrls !== undefined && { photo_urls: b.photoUrls }),
          })
          .where("id", "=", before.id)
          .returningAll()
          .executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "branch.updated", entityType: "gym_branch", entityId: before.id, gymId: before.gym_id, before, after });
        return after;
      });
      return toBranch(branch);
    },
  );
};
