import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { distanceM, parseBranchCode } from "../lib/qr.js";
import { localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { creditsLeft, passGate, recordPassVisit } from "../services/pass.js";
import { grantCorporateCredits } from "../services/corporate.js";
import { Uuid, errorResponses } from "./schemas.js";

// GymMate Pass: members buy monthly credits from GymMate and spend them at
// partner gyms by scanning the branch QR. Each visit pays the gym a fixed,
// agreed amount from GymMate's balance.

const PlanOut = z.object({ id: z.string(), nameEn: z.string(), nameAr: z.string(), credits: z.number(), durationDays: z.number(), price: z.number(), status: z.string() });
type PlanRow = { id: string; name_en: string; name_ar: string; credits: number; duration_days: number; price: string; status: string };
const toPlan = (p: PlanRow) => ({ id: p.id, nameEn: p.name_en, nameAr: p.name_ar, credits: p.credits, durationDays: p.duration_days, price: Number(p.price), status: p.status });

const PartnerOut = z.object({
  gymId: z.string(), gymName: z.string(), city: z.string(), status: z.string(), requestedPayout: z.number(), note: z.string(),
  creditsPerVisit: z.number().nullable(), payoutPerVisit: z.number().nullable(), reviewNote: z.string().nullable(), approvedAt: z.date().nullable(), createdAt: z.date(),
  accessFrom: z.string().nullable(), accessTo: z.string().nullable(), dailyCapacity: z.number().nullable(),
});
type PartnerRow = {
  gym_id: string; name: string; city: string; status: string; requested_payout: string; note: string; credits_per_visit: number | null; payout_per_visit: string | null;
  review_note: string | null; approved_at: Date | null; created_at: Date; access_from: string | null; access_to: string | null; daily_capacity: number | null;
};
const hhmm = (t: string | null) => (t === null ? null : t.slice(0, 5));
const toPartner = (p: PartnerRow) => ({
  gymId: p.gym_id, gymName: p.name, city: p.city, status: p.status, requestedPayout: Number(p.requested_payout), note: p.note, creditsPerVisit: p.credits_per_visit,
  payoutPerVisit: p.payout_per_visit === null ? null : Number(p.payout_per_visit), reviewNote: p.review_note, approvedAt: p.approved_at, createdAt: p.created_at,
  accessFrom: hhmm(p.access_from), accessTo: hhmm(p.access_to), dailyCapacity: p.daily_capacity,
});
const Time = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, "Use HH:MM");
const VisitOut = z.object({ id: z.string(), gymId: z.string(), gymName: z.string(), branchName: z.string(), credits: z.number(), payout: z.number(), at: z.date(), memberName: z.string().nullable() });

export const passRoutes: FastifyPluginAsyncZod<{ db: Db; holdDays: number; now?: () => Date }> = async (app, { db, holdDays, now = () => new Date() }) => {
  app.addHook("onRequest", app.authenticate);
  const partnerQuery = () => db.selectFrom("pass_partners as p").innerJoin("gyms as g", "g.id", "p.gym_id")
    .select(["p.gym_id", "g.name", "g.city", "p.status", "p.requested_payout", "p.note", "p.credits_per_visit", "p.payout_per_visit", "p.review_note", "p.approved_at", "p.created_at", "p.access_from", "p.access_to", "p.daily_capacity"]);

  // ------------------------------------------------------------- member
  app.get(
    "/pass",
    {
      schema: {
        tags: ["pass"], summary: "GymMate Pass: plans, partner gyms, my credits and visits",
        response: {
          200: z.object({
            plans: z.array(PlanOut),
            gyms: z.array(z.object({
              gymId: z.string(), name: z.string(), city: z.string(), creditsPerVisit: z.number(), branches: z.number(), photoUrl: z.string().nullable(),
              accessFrom: z.string().nullable(), accessTo: z.string().nullable(), closedToday: z.boolean(), spotsLeftToday: z.number().nullable(),
            })),
            creditsLeft: z.number(),
            passes: z.array(z.object({
              id: z.string(), nameEn: z.string(), nameAr: z.string(), creditsTotal: z.number(), creditsUsed: z.number(), startsOn: z.string(), endsOn: z.string(),
              companyName: z.string().nullable().describe("Set when the employee's company pays for this pass"),
            })),
            visits: z.array(VisitOut),
          }),
        },
      },
    },
    async (req) => {
      const today = localDate();
      await db.transaction().execute((tx) => grantCorporateCredits(tx, req.user.id, today));
      const plans = await db.selectFrom("pass_plans").selectAll().where("status", "=", "active").orderBy("price").execute();
      const gyms = await db.selectFrom("pass_partners as p").innerJoin("gyms as g", "g.id", "p.gym_id")
        .select(["g.id", "g.name", "g.city", "p.credits_per_visit", "p.access_from", "p.access_to", "p.daily_capacity",
          sql<boolean>`exists (select 1 from pass_blackouts x where x.gym_id = g.id and x.on_date = ${today}::date)`.as("closed"),
          sql<number>`(select count(*)::int from pass_visits v where v.gym_id = g.id and v.visited_on = ${today}::date)`.as("used"),
          sql<number>`(select count(*)::int from gym_branches b where b.gym_id = g.id and b.status = 'active')`.as("branches"),
          sql<string | null>`(select b.photo_urls[1] from gym_branches b where b.gym_id = g.id and b.status = 'active' and cardinality(b.photo_urls) > 0 order by b.created_at limit 1)`.as("photo")])
        .where("p.status", "=", "active").where("g.status", "=", "active").orderBy("p.credits_per_visit").orderBy("g.name").execute();
      const passes = await db.selectFrom("pass_subscriptions as s").innerJoin("pass_plans as p", "p.id", "s.plan_id")
        .leftJoin("corporate_contracts as cc", "cc.id", "s.corporate_contract_id").leftJoin("corporate_accounts as ca", "ca.id", "cc.corporate_id")
        .select(["s.id", "p.name_en", "p.name_ar", "s.credits_total", "s.credits_used", "s.starts_on", "s.ends_on", "ca.name as company"])
        .where("s.user_id", "=", req.user.id).where("s.status", "=", "active").where("s.ends_on", ">=", today).orderBy("s.ends_on").execute();
      const visits = await db.selectFrom("pass_visits as v").innerJoin("gyms as g", "g.id", "v.gym_id").innerJoin("gym_branches as b", "b.id", "v.branch_id")
        .select(["v.id", "v.gym_id", "g.name as gym_name", "b.name as branch_name", "v.credits", "v.created_at"])
        .where("v.user_id", "=", req.user.id).orderBy("v.created_at", "desc").limit(20).execute();
      return {
        plans: plans.map(toPlan),
        gyms: gyms.map((g) => ({
          gymId: g.id, name: g.name, city: g.city, creditsPerVisit: g.credits_per_visit!, branches: g.branches, photoUrl: g.photo,
          accessFrom: hhmm(g.access_from), accessTo: hhmm(g.access_to), closedToday: g.closed, spotsLeftToday: g.daily_capacity === null ? null : Math.max(0, g.daily_capacity - g.used),
        })),
        creditsLeft: await creditsLeft(db, req.user.id, today),
        passes: passes.map((p) => ({ id: p.id, nameEn: p.name_en, nameAr: p.name_ar, creditsTotal: p.credits_total, creditsUsed: p.credits_used, startsOn: p.starts_on, endsOn: p.ends_on, companyName: p.company })),
        visits: visits.map((v) => ({ id: v.id, gymId: v.gym_id, gymName: v.gym_name, branchName: v.branch_name, credits: v.credits, payout: 0, at: v.created_at, memberName: null })),
      };
    },
  );

  app.post(
    "/me/pass/check-in",
    {
      schema: {
        tags: ["pass"], summary: "Visit a partner gym with the pass by scanning its branch QR",
        description: "Same day, same gym again is free (result duplicate). If the branch has a location the phone must be within its radius.",
        body: z.object({
          code: z.string().trim().max(200),
          latitude: z.number().min(-90).max(90).optional(),
          longitude: z.number().min(-180).max(180).optional(),
          accuracyM: z.number().min(0).max(10_000).optional(),
          device: z.object({ platform: z.string().max(20).optional(), model: z.string().max(60).optional(), appVersion: z.string().max(20).optional() }).strict().default({}),
        }),
        response: {
          200: z.object({
            id: z.string().nullable(), at: z.date(), result: z.enum(["ok", "duplicate", "no_credits", "too_far", "outside_hours", "closed_today", "full"]), memberId: z.null(), memberName: z.string().nullable(),
            gymName: z.string(), membership: z.null(), credits: z.number(), creditsLeft: z.number(),
          }),
          ...errorResponses,
        },
      },
      config: { rateLimit: { max: 20, timeWindow: "1 minute" } },
    },
    async (req) => {
      const parsed = parseBranchCode(req.body.code);
      const branch = parsed
        ? await db.selectFrom("gym_branches as b").innerJoin("gyms as g", "g.id", "b.gym_id").leftJoin("pass_partners as p", "p.gym_id", "b.gym_id")
            .select(["b.id", "b.gym_id", "b.qr_secret", "b.latitude", "b.longitude", "b.checkin_radius_m", "b.status", "g.name", "g.status as gym_status",
              "p.status as pass_status", "p.credits_per_visit", "p.payout_per_visit", "p.access_from", "p.access_to", "p.daily_capacity"])
            .where("b.id", "=", parsed.branchId).executeTakeFirst()
        : undefined;
      if (!branch || branch.status !== "active" || branch.qr_secret !== parsed!.secret) throw notFound("Branch code");
      if (branch.pass_status !== "active" || branch.gym_status !== "active") throw notFound("GymMate Pass partner");
      const profile = await db.selectFrom("profiles").select("display_name").where("user_id", "=", req.user.id).executeTakeFirst();
      const base = { memberId: null, membership: null, memberName: profile?.display_name ?? null, gymName: branch.name, credits: branch.credits_per_visit! };
      const b = req.body;
      const device: Record<string, unknown> = { ...b.device };
      if (branch.latitude !== null && branch.longitude !== null) {
        const d = b.latitude === undefined || b.longitude === undefined ? null : distanceM(b.latitude, b.longitude, branch.latitude, branch.longitude);
        if (d !== null) Object.assign(device, { distanceM: Math.round(d), accuracyM: b.accuracyM ?? null });
        if (d === null || d > branch.checkin_radius_m + Math.min(b.accuracyM ?? 0, 100)) {
          return { ...base, id: null, at: new Date(), result: "too_far" as const, creditsLeft: await creditsLeft(db, req.user.id, localDate()) };
        }
      }
      const today = localDate();
      const r = await db.transaction().execute(async (tx) => {
        await grantCorporateCredits(tx, req.user.id, today);
        return recordPassVisit(tx, {
          userId: req.user.id, gymId: branch.gym_id, branchId: branch.id, creditsPerVisit: branch.credits_per_visit!, payoutPerVisit: Number(branch.payout_per_visit),
          holdDays, device, today,
          gate: () => passGate(tx, { gymId: branch.gym_id, accessFrom: branch.access_from, accessTo: branch.access_to, dailyCapacity: branch.daily_capacity }, today, now()),
        });
      });
      return { ...base, id: r.visitId, at: r.at, result: r.result, credits: r.credits, creditsLeft: r.creditsLeft };
    },
  );

  // ---------------------------------------------------------------- gym
  const G = z.object({ gymId: Uuid });
  const GymPassOut = z.object({
    partner: PartnerOut.nullable(), verified: z.boolean(),
    blackouts: z.array(z.object({ date: z.string(), reason: z.string() })),
    stats: z.object({ visits30d: z.number(), earned30d: z.number(), visitsToday: z.number() }),
    visits: z.array(VisitOut),
  });
  const gymView = async (gymId: string, withMoney: boolean) => {
    const gym = await db.selectFrom("gyms").select(["verification_status"]).where("id", "=", gymId).executeTakeFirst();
    if (!gym) throw notFound("Gym");
    const partner = await partnerQuery().where("p.gym_id", "=", gymId).executeTakeFirst();
    const today = localDate();
    const s = await db.selectFrom("pass_visits")
      .select([
        sql<number>`count(*) filter (where created_at > now() - interval '30 days')::int`.as("v30"),
        sql<string>`coalesce(sum(payout_amount) filter (where created_at > now() - interval '30 days'), 0)`.as("e30"),
        sql<number>`count(*) filter (where visited_on = ${today})::int`.as("today"),
      ])
      .where("gym_id", "=", gymId).executeTakeFirstOrThrow();
    const visits = await db.selectFrom("pass_visits as v").innerJoin("gyms as g", "g.id", "v.gym_id").innerJoin("gym_branches as b", "b.id", "v.branch_id")
      .leftJoin("profiles as pr", "pr.user_id", "v.user_id")
      .select(["v.id", "v.gym_id", "g.name as gym_name", "b.name as branch_name", "v.credits", "v.payout_amount", "v.created_at", "pr.display_name"])
      .where("v.gym_id", "=", gymId).orderBy("v.created_at", "desc").limit(30).execute();
    const blackouts = await db.selectFrom("pass_blackouts").select(["on_date", "reason"]).where("gym_id", "=", gymId).where("on_date", ">=", today).orderBy("on_date").limit(60).execute();
    return {
      partner: partner ? toPartner(partner) : null, verified: gym.verification_status === "verified",
      blackouts: blackouts.map((b) => ({ date: b.on_date, reason: b.reason })),
      stats: { visits30d: s.v30, earned30d: withMoney ? Number(s.e30) : 0, visitsToday: s.today },
      visits: visits.map((v) => ({
        id: v.id, gymId: v.gym_id, gymName: v.gym_name, branchName: v.branch_name, credits: v.credits, payout: withMoney ? Number(v.payout_amount) : 0, at: v.created_at,
        memberName: v.display_name || "GymMate member",
      })),
    };
  };

  app.get("/gyms/:gymId/pass", { schema: { tags: ["pass"], summary: "The gym's GymMate Pass partnership and visits", params: G, response: { 200: GymPassOut, ...errorResponses } } }, async (req) => {
    req.authz.require("attendance.read", req.params.gymId);
    return gymView(req.params.gymId, req.authz.can("revenue.read", req.params.gymId));
  });

  app.put(
    "/gyms/:gymId/pass",
    {
      schema: {
        tags: ["pass"], summary: "Ask to join GymMate Pass, change the ask, or pause / resume",
        description: "A new or changed ask goes back to GymMate for review. An approved gym can pause and resume without review.",
        params: G,
        body: z.union([
          z.object({ requestedPayout: z.number().min(10).max(5000).multipleOf(0.01), note: z.string().trim().max(500).default("") }),
          z.object({ paused: z.boolean() }),
          z.object({
            rules: z.object({
              accessFrom: Time.nullable().describe("Pass members may scan in from (Cairo time). Null with accessTo for any time."),
              accessTo: Time.nullable().describe("Until; earlier than accessFrom means past midnight"),
              dailyCapacity: z.number().int().min(1).max(10_000).nullable().describe("Most pass visits a day; null for no limit"),
            }).refine((x) => (x.accessFrom === null) === (x.accessTo === null) && (x.accessFrom === null || x.accessFrom !== x.accessTo), { message: "Give both hours, different from each other, or neither" }),
          }),
        ]),
        response: { 200: GymPassOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.require("gym.update", gymId);
      const gym = await db.selectFrom("gyms").select(["verification_status", "owner_user_id", "name"]).where("id", "=", gymId).executeTakeFirst();
      if (!gym) throw notFound("Gym");
      const cur = await db.selectFrom("pass_partners").selectAll().where("gym_id", "=", gymId).executeTakeFirst();
      const body = req.body;
      if ("rules" in body) {
        if (!cur || !["active", "paused"].includes(cur.status)) throw conflict("GymMate hasn't approved this gym for the pass yet");
        const x = body.rules;
        await db.updateTable("pass_partners").set({ access_from: x.accessFrom, access_to: x.accessTo, daily_capacity: x.dailyCapacity }).where("gym_id", "=", gymId).execute();
        await audit(db, req.auditCtx, { action: "pass.rules", entityType: "pass_partner", entityId: gymId, gymId,
          before: { accessFrom: hhmm(cur.access_from), accessTo: hhmm(cur.access_to), dailyCapacity: cur.daily_capacity }, after: x });
      } else if ("paused" in body) {
        if (!cur || !["active", "paused"].includes(cur.status)) throw conflict("GymMate hasn't approved this gym for the pass yet");
        const status = body.paused ? "paused" : "active";
        await db.updateTable("pass_partners").set({ status }).where("gym_id", "=", gymId).execute();
        await audit(db, req.auditCtx, { action: `pass.${status === "paused" ? "pause" : "resume"}`, entityType: "pass_partner", entityId: gymId, gymId });
      } else {
        if (gym.verification_status !== "verified") throw conflict("GymMate has to verify the gym first");
        if (cur && ["active", "paused"].includes(cur.status) && Number(cur.requested_payout) === body.requestedPayout && cur.note === body.note) return gymView(gymId, true);
        await db.insertInto("pass_partners").values({ gym_id: gymId, requested_payout: body.requestedPayout, note: body.note })
          .onConflict((oc) => oc.column("gym_id").doUpdateSet({ requested_payout: body.requestedPayout, note: body.note, status: "pending", review_note: null }))
          .execute();
        await audit(db, req.auditCtx, { action: "pass.apply", entityType: "pass_partner", entityId: gymId, gymId, before: cur ?? undefined, after: body });
      }
      return gymView(gymId, true);
    },
  );

  const BlackoutIn = z.object({ date: z.string().date(), reason: z.string().trim().max(120).default("") });
  app.post(
    "/gyms/:gymId/pass/blackouts",
    { schema: { tags: ["pass"], summary: "Close the gym to pass members on a date (holiday, event)", params: G, body: BlackoutIn, response: { 200: GymPassOut, ...errorResponses } } },
    async (req) => {
      const { gymId } = req.params;
      req.authz.require("gym.update", gymId);
      const cur = await db.selectFrom("pass_partners").select("status").where("gym_id", "=", gymId).executeTakeFirst();
      if (!cur || !["active", "paused"].includes(cur.status)) throw conflict("GymMate hasn't approved this gym for the pass yet");
      if (req.body.date < localDate()) throw badRequest("That date has passed");
      await db.insertInto("pass_blackouts").values({ gym_id: gymId, on_date: req.body.date, reason: req.body.reason, created_by: req.user.id })
        .onConflict((oc) => oc.columns(["gym_id", "on_date"]).doUpdateSet({ reason: req.body.reason })).execute();
      await audit(db, req.auditCtx, { action: "pass.blackout_add", entityType: "pass_partner", entityId: gymId, gymId, after: req.body });
      return gymView(gymId, req.authz.can("revenue.read", gymId));
    },
  );
  app.delete(
    "/gyms/:gymId/pass/blackouts/:date",
    { schema: { tags: ["pass"], summary: "Open a closed date again", params: G.extend({ date: z.string().date() }), response: { 200: GymPassOut, ...errorResponses } } },
    async (req) => {
      const { gymId, date } = req.params;
      req.authz.require("gym.update", gymId);
      const d = await db.deleteFrom("pass_blackouts").where("gym_id", "=", gymId).where("on_date", "=", date).executeTakeFirst();
      if (Number(d.numDeletedRows) === 0) throw notFound("Closed date");
      await audit(db, req.auditCtx, { action: "pass.blackout_remove", entityType: "pass_partner", entityId: gymId, gymId, before: { date } });
      return gymView(gymId, req.authz.can("revenue.read", gymId));
    },
  );

  // -------------------------------------------------------------- admin
  const adminOnly = (can: (p: string) => boolean) => {
    if (!can("platform.admin")) throw forbidden();
  };
  app.get(
    "/admin/pass",
    {
      schema: {
        tags: ["admin"], summary: "GymMate Pass: plans, partner gyms and the last 30 days",
        response: {
          200: z.object({
            plans: z.array(PlanOut), partners: z.array(PartnerOut),
            stats: z.object({ activePasses: z.number(), sales30d: z.number(), visits30d: z.number(), payouts30d: z.number() }),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      if (!req.authz.canPlatform("platform.admin") && !req.authz.canPlatform("platform.support")) throw forbidden();
      const today = localDate();
      const plans = await db.selectFrom("pass_plans").selectAll().orderBy("status").orderBy("price").execute();
      const partners = await partnerQuery().orderBy(sql`case p.status when 'pending' then 0 when 'active' then 1 when 'paused' then 2 else 3 end`).orderBy("p.created_at", "desc").execute();
      const active = await db.selectFrom("pass_subscriptions").select(sql<number>`count(distinct user_id)::int`.as("n"))
        .where("status", "=", "active").where("ends_on", ">=", today).executeTakeFirstOrThrow();
      const sales = await db.selectFrom("orders").select(sql<string>`coalesce(sum(amount), 0)`.as("s"))
        .where("kind", "=", "pass").where("status", "=", "paid").where("paid_at", ">", sql<Date>`now() - interval '30 days'`).executeTakeFirstOrThrow();
      const v = await db.selectFrom("pass_visits").select([sql<number>`count(*)::int`.as("n"), sql<string>`coalesce(sum(payout_amount), 0)`.as("p")])
        .where("created_at", ">", sql<Date>`now() - interval '30 days'`).executeTakeFirstOrThrow();
      return {
        plans: plans.map(toPlan), partners: partners.map(toPartner),
        stats: { activePasses: active.n, sales30d: Number(sales.s), visits30d: v.n, payouts30d: Number(v.p) },
      };
    },
  );

  const PlanIn = z.object({
    nameEn: z.string().trim().min(2).max(60), nameAr: z.string().trim().min(2).max(60),
    credits: z.number().int().min(1).max(500), durationDays: z.number().int().min(1).max(90).default(30), price: z.number().min(10).max(100_000).multipleOf(0.01),
  });
  app.post("/admin/pass/plans", { schema: { tags: ["admin"], summary: "Add a pass plan", body: PlanIn, response: { 201: PlanOut, ...errorResponses } } }, async (req, reply) => {
    adminOnly((p) => req.authz.canPlatform(p));
    const b = req.body;
    const p = await db.insertInto("pass_plans").values({ name_en: b.nameEn, name_ar: b.nameAr, credits: b.credits, duration_days: b.durationDays, price: b.price }).returningAll().executeTakeFirstOrThrow();
    await audit(db, req.auditCtx, { action: "pass.plan_create", entityType: "pass_plan", entityId: p.id, after: b });
    return reply.code(201).send(toPlan(p));
  });
  app.post(
    "/admin/pass/plans/:id/archive",
    { schema: { tags: ["admin"], summary: "Stop selling a pass plan (bought passes keep working)", params: z.object({ id: Uuid }), response: { 200: PlanOut, ...errorResponses } } },
    async (req) => {
      adminOnly((p) => req.authz.canPlatform(p));
      const p = await db.updateTable("pass_plans").set({ status: "archived" }).where("id", "=", req.params.id).returningAll().executeTakeFirst();
      if (!p) throw notFound("Pass plan");
      await audit(db, req.auditCtx, { action: "pass.plan_archive", entityType: "pass_plan", entityId: p.id });
      return toPlan(p);
    },
  );

  app.post(
    "/admin/pass/partners/:gymId",
    {
      schema: {
        tags: ["admin"], summary: "Approve, pause or reject a gym for the pass",
        params: G,
        body: z.discriminatedUnion("status", [
          z.object({ status: z.literal("active"), creditsPerVisit: z.number().int().min(1).max(50), payoutPerVisit: z.number().min(0).max(5000).multipleOf(0.01), note: z.string().trim().max(300).optional() }),
          z.object({ status: z.enum(["paused", "rejected"]), note: z.string().trim().min(3).max(300) }),
        ]),
        response: { 200: PartnerOut, ...errorResponses },
      },
    },
    async (req) => {
      adminOnly((p) => req.authz.canPlatform(p));
      const { gymId } = req.params;
      const b = req.body;
      const cur = await db.selectFrom("pass_partners").selectAll().where("gym_id", "=", gymId).executeTakeFirst();
      if (!cur) throw notFound("Pass request");
      if (b.status === "paused" && cur.approved_at === null) throw conflict("Only an approved gym can be paused");
      await db.transaction().execute(async (tx) => {
        await tx.updateTable("pass_partners").set(
          b.status === "active"
            ? { status: "active", credits_per_visit: b.creditsPerVisit, payout_per_visit: b.payoutPerVisit, review_note: b.note ?? null, approved_at: cur.approved_at ?? new Date(), reviewed_by: req.user.id }
            : { status: b.status, review_note: b.note, reviewed_by: req.user.id },
        ).where("gym_id", "=", gymId).execute();
        const gym = await tx.selectFrom("gyms").select(["owner_user_id"]).where("id", "=", gymId).executeTakeFirstOrThrow();
        const msg = {
          active: { en: `Approved: ${b.status === "active" ? b.creditsPerVisit : 0} credits a visit, you earn ${b.status === "active" ? b.payoutPerVisit : 0} EGP each`, ar: `اتوافق: ${b.status === "active" ? b.creditsPerVisit : 0} كريدت للزيارة، وليك ${b.status === "active" ? b.payoutPerVisit : 0} جنيه عن كل زيارة` },
          paused: { en: b.note ?? "", ar: b.note ?? "" },
          rejected: { en: b.note ?? "", ar: b.note ?? "" },
        }[b.status];
        await notify(tx, gym.owner_user_id, {
          type: `pass.partner_${b.status}`, titleEn: `GymMate Pass: ${b.status === "active" ? "you're a partner" : b.status}`,
          titleAr: b.status === "active" ? "GymMate Pass: الجيم بقى شريك" : b.status === "paused" ? "GymMate Pass: الشراكة متوقفة" : "GymMate Pass: الطلب اترفض",
          bodyEn: msg.en, bodyAr: msg.ar, data: { gymId },
        });
        await audit(tx, req.auditCtx, { action: `pass.partner_${b.status}`, entityType: "pass_partner", entityId: gymId, gymId, before: cur, after: b });
      });
      return toPartner((await partnerQuery().where("p.gym_id", "=", gymId).executeTakeFirst())!);
    },
  );
};
