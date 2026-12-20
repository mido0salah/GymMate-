import { sql } from "kysely";
import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { GymOut, Uuid, errorResponses, toGym } from "./schemas.js";
import { notify } from "../services/payments.js";

const Version = z.string().regex(/^\d+\.\d+\.\d+$/);
const RuleIn = z.object({
  priority: z.number().int().min(-1000).max(1000).default(0),
  country: z.string().length(2).toUpperCase().nullable().default(null),
  gymId: Uuid.nullable().default(null),
  cohort: z.string().max(40).nullable().default(null),
  minAppVersion: Version.nullable().default(null),
  maxAppVersion: Version.nullable().default(null),
  percentage: z.number().int().min(0).max(100).nullable().default(null),
  enabled: z.boolean(),
});
const FlagIn = z.object({ description: z.string().max(300).default(""), enabled: z.boolean(), rules: z.array(RuleIn).max(50).default([]) });
const FlagOut = z.object({
  key: z.string(),
  description: z.string(),
  enabled: z.boolean(),
  rules: z.array(RuleIn.extend({ id: z.string() })),
});

const AuditOut = z.object({
  id: z.string(),
  actorUserId: z.string().nullable(),
  action: z.string(),
  entityType: z.string(),
  entityId: z.string().nullable(),
  gymId: z.string().nullable(),
  before: z.unknown(),
  after: z.unknown(),
  createdAt: z.date(),
});

const UserOut = z.object({
  id: z.string(), email: z.string().nullable(), phone: z.string().nullable(), status: z.string(), displayName: z.string(), createdAt: z.date(),
});

export const auditQuery = (db: Db) =>
  db.selectFrom("audit_logs").select(["id", "actor_user_id", "action", "entity_type", "entity_id", "gym_id", "before", "after", "created_at"]);

export const toAudit = (a: {
  id: string; actor_user_id: string | null; action: string; entity_type: string; entity_id: string | null; gym_id: string | null;
  before: unknown; after: unknown; created_at: Date;
}) => ({
  id: String(a.id), actorUserId: a.actor_user_id, action: a.action, entityType: a.entity_type, entityId: a.entity_id,
  gymId: a.gym_id, before: a.before, after: a.after, createdAt: a.created_at,
});

/** Audit pages go newest first by id (bigserial). */
export const AuditPage = z.object({
  limit: z.coerce.number().int().min(1).max(100).default(50),
  before: z.coerce.number().int().positive().optional(),
});

export const adminRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  // ------------------------------------------------------- feature flags
  const loadFlag = async (key: string) => {
    const f = await db.selectFrom("feature_flags").selectAll().where("key", "=", key).executeTakeFirst();
    if (!f) return null;
    const rules = await db.selectFrom("feature_flag_rules").selectAll().where("flag_key", "=", key).orderBy("priority", "desc").execute();
    return {
      key: f.key,
      description: f.description,
      enabled: f.enabled,
      rules: rules.map((r) => ({
        id: r.id, priority: r.priority, country: r.country, gymId: r.gym_id, cohort: r.cohort,
        minAppVersion: r.min_app_version, maxAppVersion: r.max_app_version, percentage: r.percentage, enabled: r.enabled,
      })),
    };
  };

  app.get(
    "/admin/feature-flags",
    { schema: { tags: ["admin"], response: { 200: z.object({ items: z.array(FlagOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("feature_flags.manage");
      const keys = await db.selectFrom("feature_flags").select("key").orderBy("key").execute();
      return { items: (await Promise.all(keys.map((k) => loadFlag(k.key)))).filter((f) => f !== null) };
    },
  );

  app.put(
    "/admin/feature-flags/:key",
    {
      schema: {
        tags: ["admin"],
        summary: "Create or replace a feature flag and its rollout rules",
        params: z.object({ key: z.string().regex(/^[a-z0-9_.]{2,60}$/) }),
        body: FlagIn,
        response: { 200: FlagOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("feature_flags.manage");
      const { key } = req.params;
      const { description, enabled, rules } = req.body;
      for (const r of rules) {
        if (r.minAppVersion && r.maxAppVersion && r.minAppVersion.localeCompare(r.maxAppVersion, undefined, { numeric: true }) > 0) {
          throw badRequest("minAppVersion is after maxAppVersion");
        }
      }
      const before = await loadFlag(key);
      await db.transaction().execute(async (tx) => {
        await tx
          .insertInto("feature_flags")
          .values({ key, description, enabled })
          .onConflict((oc) => oc.column("key").doUpdateSet({ description, enabled }))
          .execute();
        await tx.deleteFrom("feature_flag_rules").where("flag_key", "=", key).execute();
        if (rules.length) {
          await tx
            .insertInto("feature_flag_rules")
            .values(rules.map((r) => ({
              flag_key: key, priority: r.priority, country: r.country, gym_id: r.gymId, cohort: r.cohort,
              min_app_version: r.minAppVersion, max_app_version: r.maxAppVersion, percentage: r.percentage, enabled: r.enabled,
            })))
            .execute();
        }
        await audit(tx, req.auditCtx, { action: "feature_flag.set", entityType: "feature_flag", entityId: key, before, after: req.body });
      });
      return (await loadFlag(key))!;
    },
  );

  // --------------------------------------------------------------- metrics
  app.get(
    "/admin/metrics",
    {
      schema: {
        tags: ["admin"], summary: "Platform numbers: people, activity, gyms, coaches and money (last 30 days)",
        response: {
          200: z.object({
            users: z.object({ total: z.number(), new7d: z.number(), new30d: z.number(), active7d: z.number(), active30d: z.number() }),
            activity30d: z.object({ workouts: z.number(), checkIns: z.number(), foodLogs: z.number(), aiRequests: z.number() }),
            gyms: z.object({ active: z.number(), verified: z.number(), pendingVerification: z.number(), linkedMembers: z.number() }),
            coaches: z.object({ published: z.number(), activeClients: z.number() }),
            money30d: z.object({ gmv: z.number(), commission: z.number(), coachSales: z.number(), gymSales: z.number(), shopSales: z.number() }),
            signupsByDay: z.array(z.object({ date: z.string(), users: z.number() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      if (!req.authz.canPlatform("platform.support")) throw forbidden();
      const one = async <T extends Record<string, unknown>>(q: ReturnType<typeof sql<T>>) => (await q.execute(db)).rows[0]!;
      const n = (v: unknown) => Number(v ?? 0);
      const u = await one(sql<Record<string, string>>`
        select count(*) filter (where status <> 'deleted') as total,
               count(*) filter (where status <> 'deleted' and created_at > now() - interval '7 days') as n7,
               count(*) filter (where status <> 'deleted' and created_at > now() - interval '30 days') as n30
        from users`);
      // Active = logged a workout, a gym visit or food.
      const active = await one(sql<Record<string, string>>`
        with a as (
          select user_id, started_at as at from workout_sessions where started_at > now() - interval '30 days'
          union all select gm.user_id, c.created_at from check_ins c join gym_members gm on gm.id = c.member_id
            where c.result = 'ok' and gm.user_id is not null and c.created_at > now() - interval '30 days'
          union all select user_id, created_at from food_logs where created_at > now() - interval '30 days'
        )
        select count(distinct user_id) filter (where at > now() - interval '7 days') as a7, count(distinct user_id) as a30 from a`);
      const act = await one(sql<Record<string, string>>`
        select (select count(*) from workout_sessions where started_at > now() - interval '30 days') as w,
               (select count(*) from check_ins where result = 'ok' and created_at > now() - interval '30 days') as c,
               (select count(*) from food_logs where created_at > now() - interval '30 days') as f,
               (select count(*) from ai_requests where status = 'ok' and created_at > now() - interval '30 days') as ai`);
      const g = await one(sql<Record<string, string>>`
        select count(*) filter (where status = 'active') as active,
               count(*) filter (where status = 'active' and verification_status = 'verified') as verified,
               count(*) filter (where status = 'active' and verification_status = 'pending') as pending,
               (select count(*) from gym_members where status = 'active' and user_id is not null) as linked
        from gyms`);
      const c = await one(sql<Record<string, string>>`
        select (select count(*) from coach_profiles where status = 'published') as published,
               (select count(*) from coach_clients where status = 'active') as clients`);
      const m = await one(sql<Record<string, string>>`
        select coalesce(sum(amount), 0) as gmv, coalesce(sum(commission_amount), 0) as commission,
               coalesce(sum(amount) filter (where kind = 'coach_package'), 0) as coach,
               coalesce(sum(amount) filter (where kind = 'gym_plan'), 0) as gym
        from orders where status = 'paid' and paid_at > now() - interval '30 days'`);
      const shop = await one(sql<Record<string, string>>`
        select coalesce(sum(items_total), 0) as shop from shop_orders where status in ('paid', 'preparing', 'shipped', 'at_gym', 'delivered') and created_at > now() - interval '30 days'`);
      const days = await sql<{ d: string; n: string }>`
        select to_char(d, 'YYYY-MM-DD') as d, (select count(*) from users u where (u.created_at at time zone 'Africa/Cairo')::date = d) as n
        from generate_series((now() at time zone 'Africa/Cairo')::date - 13, (now() at time zone 'Africa/Cairo')::date, interval '1 day') as d
        order by d`.execute(db);
      return {
        users: { total: n(u.total), new7d: n(u.n7), new30d: n(u.n30), active7d: n(active.a7), active30d: n(active.a30) },
        activity30d: { workouts: n(act.w), checkIns: n(act.c), foodLogs: n(act.f), aiRequests: n(act.ai) },
        gyms: { active: n(g.active), verified: n(g.verified), pendingVerification: n(g.pending), linkedMembers: n(g.linked) },
        coaches: { published: n(c.published), activeClients: n(c.clients) },
        money30d: { gmv: n(m.gmv), commission: n(m.commission), coachSales: n(m.coach), gymSales: n(m.gym), shopSales: n(shop.shop) },
        signupsByDay: days.rows.map((r) => ({ date: r.d, users: n(r.n) })),
      };
    },
  );

  // ----------------------------------------------------------------- users
  app.get(
    "/admin/users",
    {
      schema: {
        tags: ["admin"],
        summary: "Search accounts by email or phone",
        querystring: PageQuery.extend({ q: z.string().trim().min(2).max(100).optional() }),
        response: { 200: z.object({ items: z.array(UserOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      if (!req.authz.canPlatform("platform.support")) throw forbidden();
      const { limit, cursor, q } = req.query;
      const c = decodeCursor(cursor);
      let query = db
        .selectFrom("users as u")
        .innerJoin("profiles as p", "p.user_id", "u.id")
        .select(["u.id", "u.email", "u.phone", "u.status", "u.created_at", "p.display_name"]);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, (m) => `\\${m}`)}%`;
        query = query.where((eb) => eb.or([eb("u.email", "ilike", like), eb("u.phone", "like", like), eb("p.display_name", "ilike", like)]));
      }
      if (c) {
        query = query.where((eb) =>
          eb.or([eb("u.created_at", "<", new Date(c.createdAt)), eb.and([eb("u.created_at", "=", new Date(c.createdAt)), eb("u.id", "<", c.id)])]),
        );
      }
      const rows = await query.orderBy("u.created_at", "desc").orderBy("u.id", "desc").limit(limit + 1).execute();
      const p = page(rows, limit);
      return {
        items: p.items.map((u) => ({ id: u.id, email: u.email, phone: u.phone, status: u.status, displayName: u.display_name, createdAt: u.created_at })),
        nextCursor: p.nextCursor,
      };
    },
  );

  app.post(
    "/admin/users/:userId/status",
    {
      schema: {
        tags: ["admin"],
        summary: "Suspend or reactivate an account",
        params: z.object({ userId: Uuid }),
        body: z.object({ status: z.enum(["active", "suspended"]), reason: z.string().trim().min(3).max(300) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.users.suspend");
      if (req.params.userId === req.user.id) throw forbidden("You can't change your own status");
      await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("users").select(["id", "status"]).where("id", "=", req.params.userId).forUpdate().executeTakeFirst();
        if (!before || before.status === "deleted") throw notFound("User");
        await tx.updateTable("users").set({ status: req.body.status }).where("id", "=", before.id).execute();
        await audit(tx, req.auditCtx, {
          action: req.body.status === "suspended" ? "user.suspended" : "user.reactivated",
          entityType: "user", entityId: before.id, before: { status: before.status }, after: req.body,
        });
      });
      return reply.code(204).send(null);
    },
  );

  // ------------------------------------------------------ gym verification
  const AdminGymOut = GymOut.extend({ ownerName: z.string(), ownerContact: z.string().nullable(), branches: z.number() });
  app.get(
    "/admin/gyms",
    {
      schema: {
        tags: ["admin"],
        summary: "Gyms by verification status, oldest first",
        querystring: z.object({ status: z.enum(["pending", "verified", "rejected"]).default("pending"), limit: z.coerce.number().int().min(1).max(100).default(50) }),
        response: { 200: z.object({ items: z.array(AdminGymOut) }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.gyms.verify");
      const rows = await db
        .selectFrom("gyms as g")
        .innerJoin("users as u", "u.id", "g.owner_user_id")
        .innerJoin("profiles as p", "p.user_id", "g.owner_user_id")
        .selectAll("g")
        .select(["p.display_name as owner_name", "u.email as owner_email", "u.phone as owner_phone"])
        .select((eb) => eb.selectFrom("gym_branches as b").select(eb.fn.countAll<string>().as("n")).whereRef("b.gym_id", "=", "g.id").as("branches"))
        .where("g.verification_status", "=", req.query.status)
        .orderBy("g.created_at", "asc")
        .limit(req.query.limit)
        .execute();
      return {
        items: rows.map((g) => ({ ...toGym(g), ownerName: g.owner_name, ownerContact: g.owner_phone ?? g.owner_email, branches: Number(g.branches ?? 0) })),
      };
    },
  );

  app.post(
    "/admin/gyms/:gymId/verification",
    {
      schema: {
        tags: ["admin"],
        summary: "Verify or reject a gym (the owner is notified)",
        params: z.object({ gymId: Uuid }),
        body: z.object({ status: z.enum(["verified", "rejected"]), note: z.string().trim().max(300).optional() }),
        response: { 200: GymOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.gyms.verify");
      const { status, note } = req.body;
      if (status === "rejected" && !note) throw badRequest("Say why the gym was rejected, so the owner can fix it");
      const gym = await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("gyms").selectAll().where("id", "=", req.params.gymId).forUpdate().executeTakeFirst();
        if (!before) throw notFound("Gym");
        const after = await tx
          .updateTable("gyms")
          .set({
            verification_status: status, verification_note: note ?? null,
            verified_at: status === "verified" ? new Date() : null, verified_by: status === "verified" ? req.user.id : null,
          })
          .where("id", "=", before.id)
          .returningAll()
          .executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, {
          action: status === "verified" ? "gym.verified" : "gym.rejected", entityType: "gym", entityId: before.id, gymId: before.id,
          before: { verificationStatus: before.verification_status }, after: req.body,
        });
        await notify(tx, before.owner_user_id, status === "verified"
          ? {
              type: "gym.verified", data: { gymId: before.id },
              titleEn: `${before.name} is verified`, titleAr: `تم توثيق ${before.name}`,
              bodyEn: "Members can now find your gym in the app and buy plans online.",
              bodyAr: "الأعضاء يقدروا دلوقتي يلاقوا جيمك في التطبيق ويشتركوا أونلاين.",
            }
          : {
              type: "gym.rejected", data: { gymId: before.id },
              titleEn: `We couldn't verify ${before.name}`, titleAr: `مقدرناش نوثّق ${before.name}`,
              bodyEn: note ?? "", bodyAr: note ?? "",
            });
        return after;
      });
      return toGym(gym);
    },
  );

  // ------------------------------------------------------------ audit log
  app.get(
    "/admin/audit-logs",
    {
      schema: {
        tags: ["admin"],
        querystring: AuditPage.extend({ entityType: z.string().max(40).optional(), actorUserId: Uuid.optional() }),
        response: { 200: z.object({ items: z.array(AuditOut), nextBefore: z.number().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.audit.read");
      const { limit, before, entityType, actorUserId } = req.query;
      let q = auditQuery(db);
      if (before) q = q.where("id", "<", String(before));
      if (entityType) q = q.where("entity_type", "=", entityType);
      if (actorUserId) q = q.where("actor_user_id", "=", actorUserId);
      const rows = await q.orderBy("id", "desc").limit(limit + 1).execute();
      const items = rows.slice(0, limit);
      return { items: items.map(toAudit), nextBefore: rows.length > limit ? Number(items.at(-1)!.id) : null };
    },
  );

  app.get(
    "/gyms/:gymId/audit-logs",
    {
      schema: {
        tags: ["gyms"],
        summary: "The gym's audit log",
        params: z.object({ gymId: Uuid }),
        querystring: AuditPage,
        response: { 200: z.object({ items: z.array(AuditOut), nextBefore: z.number().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.require("gym.audit.read", req.params.gymId);
      const { limit, before } = req.query;
      let q = auditQuery(db).where("gym_id", "=", req.params.gymId);
      if (before) q = q.where("id", "<", String(before));
      const rows = await q.orderBy("id", "desc").limit(limit + 1).execute();
      const items = rows.slice(0, limit);
      return { items: items.map(toAudit), nextBefore: rows.length > limit ? Number(items.at(-1)!.id) : null };
    },
  );
};
