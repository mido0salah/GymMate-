import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { publish } from "../lib/events.js";
import { BUCKETS, type ObjectStorage } from "../lib/storage.js";
import { activateLink, closeLink } from "../services/coaching.js";
import { ProgramIn, ProgramOut, loadProgram, strip, writeProgramDays } from "./programs.js";
import { Uuid, errorResponses } from "./schemas.js";

const SPECIALTIES = ["fat_loss", "muscle_gain", "strength", "powerlifting", "bodybuilding", "women", "nutrition", "rehab", "calisthenics", "endurance", "beginners", "seniors"] as const;

const ProfileIn = z.object({
  displayName: z.string().trim().min(2).max(80),
  headline: z.string().trim().max(120).default(""),
  bio: z.string().trim().max(2000).default(""),
  specialties: z.array(z.enum(SPECIALTIES)).max(6).default([]),
  languages: z.array(z.enum(["ar", "en", "fr", "de"])).min(1).default(["ar"]),
  modes: z.array(z.enum(["online", "in_gym"])).min(1).default(["online"]),
  yearsExperience: z.number().int().min(0).max(60).default(0),
  city: z.string().trim().max(60).default(""),
  maxClients: z.number().int().min(1).max(1000).default(50),
});
export const CoachProfileOut = z.object({
  userId: z.string(), displayName: z.string(), headline: z.string(), bio: z.string(), specialties: z.array(z.string()), languages: z.array(z.string()),
  modes: z.array(z.string()), yearsExperience: z.number(), city: z.string(), status: z.string(), verified: z.boolean(), ratingAvg: z.number(),
  ratingCount: z.number(), maxClients: z.number(),
});
export const toCoachProfile = (p: {
  user_id: string; display_name: string; headline: string; bio: string; specialties: string[]; languages: string[]; modes: string[]; years_experience: number;
  city: string; status: string; verified_at: Date | null; rating_avg: string; rating_count: number; max_clients: number;
}) => ({
  userId: p.user_id, displayName: p.display_name, headline: p.headline, bio: p.bio, specialties: p.specialties, languages: p.languages, modes: p.modes,
  yearsExperience: p.years_experience, city: p.city, status: p.status, verified: p.verified_at !== null, ratingAvg: Number(p.rating_avg),
  ratingCount: p.rating_count, maxClients: p.max_clients,
});

const LinkOut = z.object({
  id: z.string(), coachUserId: z.string(), clientUserId: z.string(), otherName: z.string(), mode: z.string(), status: z.string(), source: z.string(),
  startedAt: z.date().nullable(), createdAt: z.date(), lastWorkoutAt: z.date().nullable(),
});
const CheckinIn = z.object({
  weightKg: z.number().min(25).max(350).nullable().default(null),
  adherencePct: z.number().int().min(0).max(100).nullable().default(null),
  energy: z.number().int().min(1).max(5).nullable().default(null),
  sleepHours: z.number().min(0).max(24).nullable().default(null),
  notes: z.string().max(2000).default(""),
});
const CheckinOut = z.object({
  id: z.string(), weekStart: z.string(), weightKg: z.number().nullable(), adherencePct: z.number().nullable(), energy: z.number().nullable(),
  sleepHours: z.number().nullable(), notes: z.string(), coachReply: z.string().nullable(), repliedAt: z.date().nullable(),
});
const n = (v: string | null) => (v === null ? null : Number(v));
const toCheckin = (c: {
  id: string; week_start: string; weight_kg: string | null; adherence_pct: number | null; energy: number | null; sleep_hours: string | null; notes: string;
  coach_reply: string | null; replied_at: Date | null;
}) => ({
  id: c.id, weekStart: c.week_start, weightKg: n(c.weight_kg), adherencePct: c.adherence_pct, energy: c.energy, sleepHours: n(c.sleep_hours), notes: c.notes,
  coachReply: c.coach_reply, repliedAt: c.replied_at,
});

export const coachRoutes: FastifyPluginAsyncZod<{ db: Db; storage: ObjectStorage | null }> = async (app, { db, storage }) => {
  app.addHook("onRequest", app.authenticate);

  const myProfile = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").selectAll().where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };

  const links = (where: "coach" | "client", userId: string) =>
    db
      .selectFrom("coach_clients as l")
      .innerJoin("profiles as p", "p.user_id", where === "coach" ? "l.client_user_id" : "l.coach_user_id")
      .leftJoin("coach_profiles as cp", "cp.user_id", "l.coach_user_id")
      .selectAll("l")
      .select(["p.display_name", "cp.display_name as coach_name"])
      .select((eb) =>
        eb.selectFrom("workout_sessions as s").select((e2) => e2.fn.max("s.started_at").as("m")).whereRef("s.user_id", "=", "l.client_user_id").as("last_workout_at"),
      )
      .where(where === "coach" ? "l.coach_user_id" : "l.client_user_id", "=", userId);

  const toLink = (l: {
    id: string; coach_user_id: string; client_user_id: string; display_name: string; coach_name: string | null; mode: string; status: string; source: string;
    started_at: Date | null; created_at: Date; last_workout_at: Date | null;
  }, side: "coach" | "client") => ({
    id: l.id, coachUserId: l.coach_user_id, clientUserId: l.client_user_id, otherName: side === "coach" ? l.display_name : (l.coach_name ?? l.display_name),
    mode: l.mode, status: l.status, source: l.source, startedAt: l.started_at, createdAt: l.created_at, lastWorkoutAt: l.last_workout_at,
  });

  // ------------------------------------------------------------- profile
  app.get(
    "/coach/profile",
    { schema: { tags: ["coach"], summary: "My coach profile", response: { 200: CoachProfileOut, ...errorResponses } } },
    async (req) => toCoachProfile(await myProfile(req.user.id)),
  );

  app.put(
    "/coach/profile",
    { schema: { tags: ["coach"], summary: "Create or update my coach profile", body: ProfileIn, response: { 200: CoachProfileOut, ...errorResponses } } },
    async (req) => {
      const b = req.body;
      const values = {
        display_name: b.displayName, headline: b.headline, bio: b.bio, specialties: b.specialties, languages: b.languages, modes: b.modes,
        years_experience: b.yearsExperience, city: b.city, max_clients: b.maxClients,
      };
      const row = await db.transaction().execute(async (tx) => {
        const existing = await tx.selectFrom("coach_profiles").select("status").where("user_id", "=", req.user.id).executeTakeFirst();
        if (existing?.status === "suspended") throw forbidden("Your coach profile is suspended");
        const r = await tx
          .insertInto("coach_profiles")
          .values({ user_id: req.user.id, ...values })
          .onConflict((oc) => oc.column("user_id").doUpdateSet(values))
          .returningAll()
          .executeTakeFirstOrThrow();
        await tx.insertInto("user_roles").values({ user_id: req.user.id, role_code: "online_coach" }).onConflict((oc) => oc.doNothing()).execute();
        if (!existing) await audit(tx, req.auditCtx, { action: "coach.profile_created", entityType: "coach_profile", entityId: req.user.id });
        return r;
      });
      return toCoachProfile(row);
    },
  );

  app.post(
    "/coach/profile/publish",
    { schema: { tags: ["coach"], summary: "Show my profile in coach search", body: z.object({ published: z.boolean() }), response: { 200: CoachProfileOut, ...errorResponses } } },
    async (req) => {
      const p = await myProfile(req.user.id);
      if (req.body.published && (p.bio.length < 50 || p.specialties.length === 0)) {
        throw badRequest("Add a bio (50+ characters) and at least one specialty before publishing");
      }
      const row = await db.updateTable("coach_profiles").set({ status: req.body.published ? "published" : "draft" }).where("user_id", "=", p.user_id).returningAll().executeTakeFirstOrThrow();
      return toCoachProfile(row);
    },
  );

  // ------------------------------------------------------ certifications
  const CertOut = z.object({ id: z.string(), title: z.string(), issuer: z.string(), issuedOn: z.string().nullable(), status: z.string(), reviewNote: z.string().nullable(), hasFile: z.boolean() });
  const toCert = (c: { id: string; title: string; issuer: string; issued_on: string | null; status: string; review_note: string | null; storage_path: string | null }) => ({
    id: c.id, title: c.title, issuer: c.issuer, issuedOn: c.issued_on, status: c.status, reviewNote: c.review_note, hasFile: c.storage_path !== null,
  });

  app.post(
    "/coach/certifications",
    {
      schema: {
        tags: ["coach"],
        summary: "Add a certification for review (optionally with a file upload URL)",
        body: z.object({
          title: z.string().trim().min(2).max(120),
          issuer: z.string().trim().min(2).max(120),
          issuedOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).nullable().default(null),
          file: z.object({ contentType: z.enum(BUCKETS.certifications.mime), bytes: z.number().int().min(1).max(BUCKETS.certifications.maxBytes) }).nullable().default(null),
        }),
        response: { 201: z.object({ certification: CertOut, uploadUrl: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      await myProfile(req.user.id);
      const id = crypto.randomUUID();
      const ext = { "application/pdf": "pdf", "image/jpeg": "jpg", "image/png": "png" }[req.body.file?.contentType ?? "application/pdf"];
      const path = req.body.file ? `${req.user.id}/${id}.${ext}` : null;
      if (path && !storage) throw new ApiError(503, "storage_unavailable", "File storage isn't configured on this server");
      const row = await db
        .insertInto("coach_certifications")
        .values({ id, coach_user_id: req.user.id, title: req.body.title, issuer: req.body.issuer, issued_on: req.body.issuedOn, storage_path: path })
        .returningAll()
        .executeTakeFirstOrThrow();
      const uploadUrl = path ? await storage!.createUploadUrl(BUCKETS.certifications.id, path) : null;
      return reply.code(201).send({ certification: toCert(row), uploadUrl });
    },
  );

  app.get(
    "/coach/certifications",
    { schema: { tags: ["coach"], response: { 200: z.object({ items: z.array(CertOut) }), ...errorResponses } } },
    async (req) => ({
      items: (await db.selectFrom("coach_certifications").selectAll().where("coach_user_id", "=", req.user.id).orderBy("created_at", "desc").execute()).map(toCert),
    }),
  );

  app.get(
    "/admin/coach-certifications",
    {
      schema: {
        tags: ["admin"],
        summary: "Certifications waiting for review",
        response: { 200: z.object({ items: z.array(CertOut.extend({ coachUserId: z.string(), coachName: z.string(), fileUrl: z.string().nullable() })) }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.coaches.verify");
      const rows = await db
        .selectFrom("coach_certifications as c")
        .innerJoin("coach_profiles as p", "p.user_id", "c.coach_user_id")
        .selectAll("c")
        .select("p.display_name")
        .where("c.status", "=", "pending")
        .orderBy("c.created_at")
        .limit(100)
        .execute();
      return {
        items: await Promise.all(
          rows.map(async (c) => ({
            ...toCert(c), coachUserId: c.coach_user_id, coachName: c.display_name,
            fileUrl: c.storage_path && storage ? await storage.createDownloadUrl(BUCKETS.certifications.id, c.storage_path, 600) : null,
          })),
        ),
      };
    },
  );

  app.post(
    "/admin/coach-certifications/:id/review",
    {
      schema: {
        tags: ["admin"],
        summary: "Approve or reject a certification (approval verifies the coach)",
        params: z.object({ id: Uuid }),
        body: z.object({ decision: z.enum(["approved", "rejected"]), note: z.string().max(500).nullable().default(null) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.coaches.verify");
      await db.transaction().execute(async (tx) => {
        const c = await tx.selectFrom("coach_certifications").selectAll().where("id", "=", req.params.id).forUpdate().executeTakeFirst();
        if (!c) throw notFound("Certification");
        if (c.status !== "pending") throw conflict("Already reviewed");
        await tx
          .updateTable("coach_certifications")
          .set({ status: req.body.decision, review_note: req.body.note, reviewed_by: req.user.id, reviewed_at: new Date() })
          .where("id", "=", c.id)
          .execute();
        if (req.body.decision === "approved") {
          await tx.updateTable("coach_profiles").set({ verified_at: new Date(), verified_by: req.user.id }).where("user_id", "=", c.coach_user_id).where("verified_at", "is", null).execute();
        }
        await audit(tx, req.auditCtx, { action: `coach.certification_${req.body.decision}`, entityType: "coach_certification", entityId: c.id, after: req.body });
      });
      return reply.code(204).send(null);
    },
  );

  // -------------------------------------------------------------- clients
  app.get(
    "/coach/clients",
    {
      schema: {
        tags: ["coach"],
        summary: "My clients",
        querystring: z.object({ status: z.enum(["pending", "active", "paused", "ended", "declined"]).optional() }),
        response: { 200: z.object({ items: z.array(LinkOut) }), ...errorResponses },
      },
    },
    async (req) => {
      let q = links("coach", req.user.id);
      if (req.query.status) q = q.where("l.status", "=", req.query.status);
      else q = q.where("l.status", "in", ["pending", "active", "paused"]);
      return { items: (await q.orderBy("l.created_at", "desc").execute()).map((l) => toLink(l, "coach")) };
    },
  );

  app.post(
    "/coach/clients/invite",
    {
      schema: {
        tags: ["coach"],
        summary: "Invite a GymMate member to be your client",
        body: z.object({ email: z.string().email().optional(), phone: z.string().regex(/^\+\d{8,15}$/).optional(), mode: z.enum(["online", "in_gym"]) })
          .refine((b) => !!b.email !== !!b.phone, { message: "Give exactly one of email or phone" }),
        response: { 201: LinkOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const coach = await myProfile(req.user.id);
      if (!coach.modes.includes(req.body.mode)) throw badRequest(`Your profile doesn't offer ${req.body.mode} coaching`);
      let q = db.selectFrom("users").select(["id", "status"]);
      q = req.body.email ? q.where("email", "=", req.body.email.toLowerCase()) : q.where("phone", "=", req.body.phone!);
      const client = await q.executeTakeFirst();
      if (!client || client.status !== "active") throw new ApiError(404, "user_not_registered", "No active GymMate account with that email or phone");
      if (client.id === req.user.id) throw badRequest("You can't coach yourself");
      const active = await db.selectFrom("coach_clients").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).where("status", "in", ["active", "paused"]).executeTakeFirstOrThrow();
      if (Number(active.n) >= coach.max_clients) throw conflict("You've reached your client limit");
      const id = await db.transaction().execute(async (tx) => {
        const row = await tx
          .insertInto("coach_clients")
          .values({ coach_user_id: req.user.id, client_user_id: client.id, mode: req.body.mode, source: "invite" })
          .onConflict((oc) => oc.doNothing())
          .returning("id")
          .executeTakeFirst();
        if (!row) throw conflict("You already have an open link with this member");
        await publish(tx, { type: "coach.invited", userIds: [client.id], linkId: row.id, coachName: coach.display_name });
        return row.id;
      });
      return reply.code(201).send(toLink((await links("coach", req.user.id).where("l.id", "=", id).executeTakeFirstOrThrow()), "coach"));
    },
  );

  app.post(
    "/coach/clients/:clientId/status",
    {
      schema: {
        tags: ["coach"],
        summary: "Pause, resume or end coaching a client",
        params: z.object({ clientId: Uuid }),
        body: z.object({ status: z.enum(["active", "paused", "ended"]) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      await db.transaction().execute(async (tx) => {
        const l = await tx
          .selectFrom("coach_clients")
          .select(["id", "status", "client_user_id"])
          .where("coach_user_id", "=", req.user.id)
          .where("client_user_id", "=", req.params.clientId)
          .where("status", "in", ["pending", "active", "paused"])
          .forUpdate()
          .executeTakeFirst();
        if (!l) throw notFound("Client");
        const to = req.body.status;
        if (to === "active" && l.status !== "paused") throw conflict("Only a paused client can be resumed (the member accepts invites)");
        if (to === "paused" && l.status !== "active") throw conflict("Only an active client can be paused");
        if (to === "active") await activateLink(tx, l.id);
        else await closeLink(tx, l.id, to, req.user.id);
        await audit(tx, req.auditCtx, { action: `coach.client_${to}`, entityType: "coach_client", entityId: l.id, before: { status: l.status }, after: { status: to } });
        await publish(tx, { type: "coach.link_changed", userIds: [l.client_user_id], linkId: l.id, status: to });
      });
      return reply.code(204).send(null);
    },
  );

  // ----------------------------------------------- programs for a client
  const activeLink = async (coachId: string, clientId: string) => {
    const l = await db.selectFrom("coach_clients").select(["id"]).where("coach_user_id", "=", coachId).where("client_user_id", "=", clientId).where("status", "=", "active").executeTakeFirst();
    if (!l) throw notFound("Client");
    return l.id;
  };

  app.get(
    "/coach/clients/:clientId/programs",
    {
      schema: {
        tags: ["coach"],
        summary: "Programs you assigned to this client (newest first)",
        params: z.object({ clientId: Uuid }),
        response: { 200: z.object({ items: z.array(ProgramOut) }), ...errorResponses },
      },
    },
    async (req) => {
      await activeLink(req.user.id, req.params.clientId);
      const ids = await db
        .selectFrom("workout_programs")
        .select("id")
        .where("owner_user_id", "=", req.params.clientId)
        .where("created_by", "=", req.user.id)
        .where("source", "=", "coach")
        .orderBy("is_active", "desc")
        .orderBy("updated_at", "desc")
        .limit(10)
        .execute();
      const items = [];
      for (const { id } of ids) items.push(strip((await loadProgram(db, id))!));
      return { items };
    },
  );

  app.post(
    "/coach/clients/:clientId/programs",
    {
      schema: {
        tags: ["coach"],
        summary: "Assign a program to a client (it becomes their active plan)",
        params: z.object({ clientId: Uuid }),
        body: ProgramIn,
        response: { 201: z.object({ id: z.string(), version: z.number() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const linkId = await activeLink(req.user.id, req.params.clientId);
      const b = req.body;
      const id = await db.transaction().execute(async (tx) => {
        await tx.updateTable("workout_programs").set({ is_active: false }).where("owner_user_id", "=", req.params.clientId).where("is_active", "=", true).execute();
        const p = await tx
          .insertInto("workout_programs")
          .values({
            owner_user_id: req.params.clientId, created_by: req.user.id, source: "coach", coach_client_id: linkId, template_id: null,
            title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, is_active: true,
          })
          .returning("id")
          .executeTakeFirstOrThrow();
        await writeProgramDays(tx, db, p.id, req.user.id, b.days);
        await audit(tx, req.auditCtx, { action: "coach.program_assigned", entityType: "workout_program", entityId: p.id, after: { clientId: req.params.clientId } });
        await publish(tx, { type: "program.assigned", userIds: [req.params.clientId], programId: p.id });
        return p.id;
      });
      return reply.code(201).send({ id, version: 1 });
    },
  );

  app.put(
    "/coach/clients/:clientId/programs/:programId",
    {
      schema: {
        tags: ["coach"],
        summary: "Update a program you assigned (the member gets the new version)",
        params: z.object({ clientId: Uuid, programId: Uuid }),
        body: ProgramIn,
        response: { 200: z.object({ id: z.string(), version: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const linkId = await activeLink(req.user.id, req.params.clientId);
      const p = await loadProgram(db, req.params.programId);
      if (!p || p.ownerUserId !== req.params.clientId || p.source !== "coach" || p.createdBy !== req.user.id) throw notFound("Program");
      const b = req.body;
      const version = await db.transaction().execute(async (tx) => {
        const r = await tx
          .updateTable("workout_programs")
          .set((eb) => ({ title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, coach_client_id: linkId, version: eb("version", "+", 1) }))
          .where("id", "=", p.id)
          .returning("version")
          .executeTakeFirstOrThrow();
        await writeProgramDays(tx, db, p.id, req.user.id, b.days);
        await audit(tx, req.auditCtx, { action: "coach.program_updated", entityType: "workout_program", entityId: p.id, after: { version: r.version } });
        await publish(tx, { type: "program.updated", userIds: [req.params.clientId], programId: p.id, version: r.version });
        return r.version;
      });
      return { id: p.id, version };
    },
  );

  // ------------------------------------------------------------ check-ins
  app.get(
    "/coach/clients/:clientId/checkins",
    { schema: { tags: ["coach"], params: z.object({ clientId: Uuid }), response: { 200: z.object({ items: z.array(CheckinOut) }), ...errorResponses } } },
    async (req) => {
      const linkId = await activeLink(req.user.id, req.params.clientId);
      return { items: (await db.selectFrom("coach_checkins").selectAll().where("coach_client_id", "=", linkId).orderBy("week_start", "desc").limit(52).execute()).map(toCheckin) };
    },
  );

  app.post(
    "/coach/checkins/:id/reply",
    {
      schema: {
        tags: ["coach"],
        params: z.object({ id: Uuid }),
        body: z.object({ reply: z.string().trim().min(1).max(2000) }),
        response: { 200: CheckinOut, ...errorResponses },
      },
    },
    async (req) => {
      const c = await db
        .selectFrom("coach_checkins as c")
        .innerJoin("coach_clients as l", "l.id", "c.coach_client_id")
        .select(["c.id", "l.client_user_id"])
        .where("c.id", "=", req.params.id)
        .where("l.coach_user_id", "=", req.user.id)
        .where("l.status", "=", "active")
        .executeTakeFirst();
      if (!c) throw notFound("Check-in");
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("coach_checkins").set({ coach_reply: req.body.reply, replied_at: new Date() }).where("id", "=", c.id).returningAll().executeTakeFirstOrThrow();
        await publish(tx, { type: "checkin.replied", userIds: [c.client_user_id], checkinId: c.id });
        return r;
      });
      return toCheckin(row);
    },
  );

  // ========================================================= member side
  app.get(
    "/me/coaches",
    { schema: { tags: ["my coaches"], summary: "My coaches and pending invites", response: { 200: z.object({ items: z.array(LinkOut) }) } } },
    async (req) => ({
      items: (await links("client", req.user.id).where("l.status", "in", ["pending", "active", "paused"]).orderBy("l.created_at", "desc").execute()).map((l) => toLink(l, "client")),
    }),
  );

  const myLink = async (userId: string, linkId: string, statuses: string[]) => {
    const l = await db.selectFrom("coach_clients").selectAll().where("id", "=", linkId).where("client_user_id", "=", userId).executeTakeFirst();
    if (!l) throw notFound("Coach");
    if (!statuses.includes(l.status)) throw conflict(`This link is ${l.status}`);
    return l;
  };

  app.post(
    "/me/coaches/:linkId/respond",
    {
      schema: {
        tags: ["my coaches"],
        summary: "Accept or decline a coach's invite",
        params: z.object({ linkId: Uuid }),
        body: z.object({ accept: z.boolean() }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const l = await myLink(req.user.id, req.params.linkId, ["pending"]);
      if (l.source === "request") throw conflict("You sent this request; wait for the coach to answer");
      await db.transaction().execute(async (tx) => {
        if (req.body.accept) await activateLink(tx, l.id);
        else await closeLink(tx, l.id, "declined", req.user.id);
        await publish(tx, { type: "coach.link_changed", userIds: [l.coach_user_id], linkId: l.id, status: req.body.accept ? "active" : "declined" });
      });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/me/coaches/:linkId/end",
    {
      schema: {
        tags: ["my coaches"],
        summary: "Stop working with a coach (they lose access to your data immediately)",
        params: z.object({ linkId: Uuid }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const l = await myLink(req.user.id, req.params.linkId, ["active", "paused"]);
      await db.transaction().execute(async (tx) => {
        await closeLink(tx, l.id, "ended", req.user.id);
        await audit(tx, req.auditCtx, { action: "coach.client_ended_by_member", entityType: "coach_client", entityId: l.id });
        await publish(tx, { type: "coach.link_changed", userIds: [l.coach_user_id], linkId: l.id, status: "ended" });
      });
      return reply.code(204).send(null);
    },
  );

  app.put(
    "/me/coaches/:linkId/checkins/:weekStart",
    {
      schema: {
        tags: ["my coaches"],
        summary: "Send (or update) this week's check-in",
        description: "weekStart is the Saturday that starts the week.",
        params: z.object({ linkId: Uuid, weekStart: z.string().regex(/^\d{4}-\d{2}-\d{2}$/) }),
        body: CheckinIn,
        response: { 200: CheckinOut, ...errorResponses },
      },
    },
    async (req) => {
      const l = await myLink(req.user.id, req.params.linkId, ["active"]);
      const d = new Date(`${req.params.weekStart}T00:00:00Z`);
      if (Number.isNaN(d.getTime()) || d.getUTCDay() !== 6) throw badRequest("weekStart must be a Saturday");
      if (d.getTime() > Date.now() + 86_400_000) throw badRequest("That week hasn't started");
      const b = req.body;
      const values = { weight_kg: b.weightKg, adherence_pct: b.adherencePct, energy: b.energy, sleep_hours: b.sleepHours, notes: b.notes };
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx
          .insertInto("coach_checkins")
          .values({ coach_client_id: l.id, week_start: req.params.weekStart, ...values })
          .onConflict((oc) => oc.columns(["coach_client_id", "week_start"]).doUpdateSet(values))
          .returningAll()
          .executeTakeFirstOrThrow();
        await publish(tx, { type: "checkin.submitted", userIds: [l.coach_user_id], checkinId: r.id, clientId: req.user.id });
        return r;
      });
      return toCheckin(row);
    },
  );

  app.get(
    "/me/coaches/:linkId/checkins",
    { schema: { tags: ["my coaches"], params: z.object({ linkId: Uuid }), response: { 200: z.object({ items: z.array(CheckinOut) }), ...errorResponses } } },
    async (req) => {
      const l = await myLink(req.user.id, req.params.linkId, ["active", "paused", "ended"]);
      return { items: (await db.selectFrom("coach_checkins").selectAll().where("coach_client_id", "=", l.id).orderBy("week_start", "desc").limit(52).execute()).map(toCheckin) };
    },
  );

  // --------------------------------------------------------------- public
  app.get(
    "/coaches",
    {
      schema: {
        tags: ["coaches"],
        summary: "Find published coaches",
        querystring: z.object({
          q: z.string().trim().max(60).optional(),
          specialty: z.enum(SPECIALTIES).optional(),
          mode: z.enum(["online", "in_gym"]).optional(),
          city: z.string().trim().max(60).optional(),
          limit: z.coerce.number().int().min(1).max(50).default(20),
        }),
        response: { 200: z.object({ items: z.array(CoachProfileOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const f = req.query;
      let q = db.selectFrom("coach_profiles").selectAll().where("status", "=", "published");
      if (f.q) q = q.where((eb) => eb.or([eb("display_name", "ilike", `%${f.q}%`), eb("headline", "ilike", `%${f.q}%`)]));
      if (f.specialty) q = q.where(sql<boolean>`${f.specialty} = any(specialties)`);
      if (f.mode) q = q.where(sql<boolean>`${f.mode} = any(modes)`);
      if (f.city) q = q.where("city", "ilike", f.city);
      const rows = await q.orderBy("verified_at", (o) => o.desc().nullsLast()).orderBy("rating_avg", "desc").orderBy("user_id").limit(f.limit).execute();
      return { items: rows.map(toCoachProfile) };
    },
  );

  app.post(
    "/coaches/:userId/request",
    {
      schema: {
        tags: ["coaches"],
        summary: "Ask a coach to take you on",
        params: z.object({ userId: Uuid }),
        body: z.object({ mode: z.enum(["online", "in_gym"]) }),
        response: { 201: LinkOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const c = await db.selectFrom("coach_profiles").selectAll().where("user_id", "=", req.params.userId).where("status", "=", "published").executeTakeFirst();
      if (!c) throw notFound("Coach");
      if (c.user_id === req.user.id) throw badRequest("You can't coach yourself");
      if (!c.modes.includes(req.body.mode)) throw badRequest(`This coach doesn't offer ${req.body.mode} coaching`);
      const id = await db.transaction().execute(async (tx) => {
        const row = await tx
          .insertInto("coach_clients")
          .values({ coach_user_id: c.user_id, client_user_id: req.user.id, mode: req.body.mode, source: "request" })
          .onConflict((oc) => oc.doNothing())
          .returning("id")
          .executeTakeFirst();
        if (!row) throw conflict("You already have an open request or coaching with this coach");
        await publish(tx, { type: "coach.requested", userIds: [c.user_id], linkId: row.id });
        return row.id;
      });
      return reply.code(201).send(toLink(await links("client", req.user.id).where("l.id", "=", id).executeTakeFirstOrThrow(), "client"));
    },
  );

  app.post(
    "/coach/requests/:linkId/respond",
    {
      schema: {
        tags: ["coach"],
        summary: "Accept or decline a member's coaching request",
        params: z.object({ linkId: Uuid }),
        body: z.object({ accept: z.boolean() }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const coach = await myProfile(req.user.id);
      const l = await db.selectFrom("coach_clients").selectAll().where("id", "=", req.params.linkId).where("coach_user_id", "=", req.user.id).executeTakeFirst();
      if (!l || l.source !== "request") throw notFound("Request");
      if (l.status !== "pending") throw conflict(`This request is ${l.status}`);
      if (req.body.accept) {
        const active = await db.selectFrom("coach_clients").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).where("status", "in", ["active", "paused"]).executeTakeFirstOrThrow();
        if (Number(active.n) >= coach.max_clients) throw conflict("You've reached your client limit");
      }
      await db.transaction().execute(async (tx) => {
        if (req.body.accept) await activateLink(tx, l.id);
        else await closeLink(tx, l.id, "declined", req.user.id);
        await publish(tx, { type: "coach.link_changed", userIds: [l.client_user_id], linkId: l.id, status: req.body.accept ? "active" : "declined" });
      });
      return reply.code(204).send(null);
    },
  );

  app.get(
    "/coaches/:userId",
    {
      schema: {
        tags: ["coaches"],
        summary: "A published coach's profile",
        params: z.object({ userId: Uuid }),
        response: { 200: CoachProfileOut.extend({ certifications: z.array(z.object({ title: z.string(), issuer: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const p = await db.selectFrom("coach_profiles").selectAll().where("user_id", "=", req.params.userId).where("status", "=", "published").executeTakeFirst();
      if (!p) throw notFound("Coach");
      const certs = await db.selectFrom("coach_certifications").select(["title", "issuer"]).where("coach_user_id", "=", p.user_id).where("status", "=", "approved").execute();
      return { ...toCoachProfile(p), certifications: certs };
    },
  );

};
