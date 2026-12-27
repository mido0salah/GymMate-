import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { forbidden, notFound } from "../lib/errors.js";
import { rewardFlags, type RewardFlag } from "../services/reward-flags.js";
import { adjustPoints, linkReferral, pointsBalance, referralCode, rewardSettings } from "../services/rewards.js";
import { Uuid, errorResponses } from "./schemas.js";

// Rewards from the gym's side (settings, a member's points, adding a
// referrer) and the member's side (balance, history, their code to share).

const GymParams = z.object({ gymId: Uuid });
const MemberParams = GymParams.extend({ memberId: Uuid });

const SettingsBody = z.object({
  enabled: z.boolean(),
  pointsPerVisit: z.number().int().min(0).max(1000),
  referrerPoints: z.number().int().min(0).max(100_000),
  friendPoints: z.number().int().min(0).max(100_000),
  pointValue: z.number().gt(0).max(100).describe("Money one point is worth"),
  maxRedeemPct: z.number().int().min(1).max(100).describe("Most of a plan's price points can pay"),
  minRedeem: z.number().int().min(1).max(100_000),
});
const FlagOut = z.object({
  key: z.string(), gymId: z.string(), gymName: z.string().optional(),
  kind: z.enum(["same_contact", "mutual", "burst", "ghost_friend", "self_adjust", "staff_adjust", "self_referral"]), severity: z.enum(["high", "medium"]), at: z.date(),
  members: z.array(z.object({ id: z.string(), name: z.string() })), staff: z.object({ id: z.string(), name: z.string() }).nullable(),
  count: z.number().nullable(), points: z.number().nullable(),
  review: z.object({ outcome: z.enum(["ok", "fraud"]), note: z.string(), at: z.date() }).nullable(),
});
const ReviewBody = z.object({ key: z.string().min(3).max(200), outcome: z.enum(["ok", "fraud"]), note: z.string().trim().max(300).default("") });
const HistoryOut = z.array(z.object({ id: z.string(), kind: z.string(), points: z.number(), note: z.string(), createdAt: z.date() }));

export const gymRewardRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const history = (memberId: string) =>
    db.selectFrom("gym_points").select(["id", "kind", "points", "note", "created_at"]).where("member_id", "=", memberId).orderBy("created_at", "desc").orderBy("id", "desc").limit(50).execute()
      .then((rows) => rows.map((r) => ({ id: r.id, kind: r.kind, points: r.points, note: r.note, createdAt: r.created_at })));

  app.get(
    "/gyms/:gymId/rewards",
    {
      schema: {
        tags: ["gym rewards"], summary: "Points and referral settings, and the last 30 days", params: GymParams,
        response: {
          200: SettingsBody.extend({ last30d: z.object({ pointsEarned: z.number(), pointsSpent: z.number(), discountGiven: z.number(), referralsJoined: z.number(), referralsWaiting: z.number() }) }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.require("rewards.manage", gymId);
      const s = await rewardSettings(db, gymId);
      const p = await db.selectFrom("gym_points").select([
        sql<string>`coalesce(sum(points) filter (where points > 0), 0)`.as("earned"), sql<string>`coalesce(-sum(points) filter (where kind = 'redeem'), 0)`.as("spent"),
      ]).where("gym_id", "=", gymId).where("created_at", ">", sql<Date>`now() - interval '30 days'`).executeTakeFirstOrThrow();
      const d = await db.selectFrom("memberships").select(sql<string>`coalesce(sum(points_discount), 0)`.as("d")).where("gym_id", "=", gymId)
        .where("created_at", ">", sql<Date>`now() - interval '30 days'`).executeTakeFirstOrThrow();
      const r = await db.selectFrom("gym_referrals").select([
        sql<string>`count(*) filter (where status = 'rewarded' and rewarded_at > now() - interval '30 days')`.as("joined"), sql<string>`count(*) filter (where status = 'pending')`.as("waiting"),
      ]).where("gym_id", "=", gymId).executeTakeFirstOrThrow();
      return {
        ...s,
        last30d: { pointsEarned: Number(p.earned), pointsSpent: Number(p.spent), discountGiven: Number(d.d), referralsJoined: Number(r.joined), referralsWaiting: Number(r.waiting) },
      };
    },
  );

  app.put(
    "/gyms/:gymId/rewards",
    { schema: { tags: ["gym rewards"], summary: "Turn rewards on or off and set their values", params: GymParams, body: SettingsBody, response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId } = req.params;
      req.authz.require("rewards.manage", gymId);
      const b = req.body;
      const row = {
        enabled: b.enabled, points_per_visit: b.pointsPerVisit, referrer_points: b.referrerPoints, friend_points: b.friendPoints, point_value: b.pointValue,
        max_redeem_pct: b.maxRedeemPct, min_redeem: b.minRedeem, updated_by: req.user.id,
      };
      await db.transaction().execute(async (tx) => {
        const before = await rewardSettings(tx, gymId);
        await tx.insertInto("gym_reward_settings").values({ gym_id: gymId, ...row }).onConflict((oc) => oc.column("gym_id").doUpdateSet(row)).execute();
        await audit(tx, req.auditCtx, { action: "rewards.updated", entityType: "gym", entityId: gymId, gymId, before, after: b });
      });
      return reply.code(204).send(null);
    },
  );

  const memberOf = async (gymId: string, memberId: string) => {
    const m = await db.selectFrom("gym_members").select(["id", "full_name"]).where("id", "=", memberId).where("gym_id", "=", gymId).where("status", "<>", "removed").executeTakeFirst();
    if (!m) throw notFound("Member");
    return m;
  };

  app.get(
    "/gyms/:gymId/members/:memberId/points",
    {
      schema: {
        tags: ["gym rewards"], summary: "A member's points: balance, what they're worth, and history", params: MemberParams,
        response: {
          200: z.object({
            enabled: z.boolean(), balance: z.number(), worth: z.number(), minRedeem: z.number(), maxRedeemPct: z.number(), pointValue: z.number(),
            referredBy: z.string().nullable(), history: HistoryOut,
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.read", gymId);
      await memberOf(gymId, memberId);
      const s = await rewardSettings(db, gymId);
      const balance = await pointsBalance(db, memberId);
      const ref = await db.selectFrom("gym_referrals as r").innerJoin("gym_members as m", "m.id", "r.referrer_member_id").select("m.full_name").where("r.friend_member_id", "=", memberId).executeTakeFirst();
      return {
        enabled: s.enabled, balance, worth: Math.round(balance * s.pointValue * 100) / 100, minRedeem: s.minRedeem, maxRedeemPct: s.maxRedeemPct, pointValue: s.pointValue,
        referredBy: ref?.full_name ?? null, history: await history(memberId),
      };
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/points/adjust",
    {
      schema: {
        tags: ["gym rewards"], summary: "Add or take away points by hand, with a reason", params: MemberParams,
        body: z.object({ points: z.number().int().min(-100_000).max(100_000).refine((n) => n !== 0, "Not zero"), note: z.string().trim().min(3).max(200) }),
        response: { 200: z.object({ balance: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.require("rewards.manage", gymId);
      await memberOf(gymId, memberId);
      await db.transaction().execute(async (tx) => {
        await adjustPoints(tx, gymId, memberId, req.body.points, req.body.note, req.user.id);
        await audit(tx, req.auditCtx, { action: "points.adjusted", entityType: "gym_member", entityId: memberId, gymId, after: req.body });
      });
      return { balance: await pointsBalance(db, memberId) };
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/referrer",
    {
      schema: {
        tags: ["gym rewards"], summary: "Record who brought a new member, by their referral code (before the new member's first payment)", params: MemberParams,
        body: z.object({ code: z.string().trim().toUpperCase().regex(/^[A-Z2-9]{6}$/) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      await memberOf(gymId, memberId);
      await db.transaction().execute(async (tx) => {
        const id = await linkReferral(tx, gymId, memberId, req.body.code, req.user.id);
        await audit(tx, req.auditCtx, { action: "referral.linked", entityType: "gym_referral", entityId: id, gymId });
      });
      return reply.code(204).send(null);
    },
  );

  // ---------------------------------------------------------------- fraud alerts
  const review = async (req: { user: { id: string }; auditCtx: Parameters<typeof audit>[1] }, gymId: string, b: z.infer<typeof ReviewBody>) => {
    const flags = await rewardFlags(db, { gymIds: [gymId] });
    if (!flags.some((f) => f.key === b.key)) throw notFound("Alert");
    await db.transaction().execute(async (tx) => {
      await tx.insertInto("reward_flag_reviews").values({ gym_id: gymId, flag_key: b.key, outcome: b.outcome, note: b.note, reviewed_by: req.user.id })
        .onConflict((oc) => oc.columns(["gym_id", "flag_key"]).doUpdateSet({ outcome: b.outcome, note: b.note, reviewed_by: req.user.id, created_at: new Date() })).execute();
      await audit(tx, req.auditCtx, { action: "reward_flag.reviewed", entityType: "reward_flag", entityId: null, gymId, after: b });
    });
  };

  app.get(
    "/gyms/:gymId/rewards/flags",
    {
      schema: {
        tags: ["gym rewards"], summary: "Patterns in referrals and points worth checking",
        description: "Nothing is blocked or taken back automatically. Reviewed alerts come last.",
        params: GymParams, querystring: z.object({ days: z.coerce.number().int().min(7).max(365).default(90) }),
        response: { 200: z.object({ items: z.array(FlagOut) }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.require("rewards.manage", req.params.gymId);
      return { items: await rewardFlags(db, { gymIds: [req.params.gymId], days: req.query.days }) };
    },
  );

  app.post(
    "/gyms/:gymId/rewards/flags/review",
    { schema: { tags: ["gym rewards"], summary: "Mark an alert as checked: fine, or fraud", params: GymParams, body: ReviewBody, response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      req.authz.require("rewards.manage", req.params.gymId);
      await review(req, req.params.gymId, req.body);
      return reply.code(204).send(null);
    },
  );

  const platformStaff = (authz: { canPlatform(p: string): boolean }) => {
    if (!authz.canPlatform("platform.admin") && !authz.canPlatform("platform.support")) throw forbidden();
  };
  app.get(
    "/admin/rewards/flags",
    {
      schema: {
        tags: ["admin"], summary: "Reward fraud alerts across all gyms",
        querystring: z.object({ days: z.coerce.number().int().min(7).max(365).default(30), unreviewed: z.enum(["true", "false"]).default("true").transform((v) => v === "true") }),
        response: { 200: z.object({ items: z.array(FlagOut) }), ...errorResponses },
      },
    },
    async (req) => {
      platformStaff(req.authz);
      let flags: RewardFlag[] = await rewardFlags(db, { days: req.query.days });
      if (req.query.unreviewed) flags = flags.filter((f) => !f.review);
      flags = flags.slice(0, 200);
      const ids = [...new Set(flags.map((f) => f.gymId))];
      const gyms = new Map(ids.length ? (await db.selectFrom("gyms").select(["id", "name"]).where("id", "in", ids).execute()).map((g) => [g.id, g.name]) : []);
      return { items: flags.map((f) => ({ ...f, gymName: gyms.get(f.gymId) ?? "" })) };
    },
  );

  app.post(
    "/admin/rewards/flags/review",
    { schema: { tags: ["admin"], summary: "Mark a gym's alert as checked", body: ReviewBody.extend({ gymId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      platformStaff(req.authz);
      await review(req, req.body.gymId, req.body);
      return reply.code(204).send(null);
    },
  );

  // ---------------------------------------------------------------- member
  app.get(
    "/me/gyms/:memberId/rewards",
    {
      schema: {
        tags: ["my gyms"], summary: "My points at this gym, my code to bring friends, and how it works", params: z.object({ memberId: Uuid }),
        response: {
          200: z.object({
            enabled: z.boolean(), gymName: z.string(), balance: z.number(), worth: z.number(), code: z.string().nullable(),
            rules: z.object({ pointsPerVisit: z.number(), referrerPoints: z.number(), friendPoints: z.number(), pointValue: z.number(), maxRedeemPct: z.number(), minRedeem: z.number() }),
            friends: z.object({ joined: z.number(), waiting: z.number() }), history: HistoryOut,
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const m = await db.selectFrom("gym_members as m").innerJoin("gyms as g", "g.id", "m.gym_id").select(["m.id", "m.gym_id", "g.name"])
        .where("m.id", "=", req.params.memberId).where("m.user_id", "=", req.user.id).where("m.status", "=", "active").executeTakeFirst();
      if (!m) throw notFound("Membership");
      const s = await rewardSettings(db, m.gym_id);
      const balance = await pointsBalance(db, m.id);
      const f = await db.selectFrom("gym_referrals").select([sql<string>`count(*) filter (where status = 'rewarded')`.as("joined"), sql<string>`count(*) filter (where status = 'pending')`.as("waiting")])
        .where("referrer_member_id", "=", m.id).executeTakeFirstOrThrow();
      return {
        enabled: s.enabled, gymName: m.name, balance, worth: Math.round(balance * s.pointValue * 100) / 100,
        code: s.enabled ? await referralCode(db, m.gym_id, m.id) : null,
        rules: { pointsPerVisit: s.pointsPerVisit, referrerPoints: s.referrerPoints, friendPoints: s.friendPoints, pointValue: s.pointValue, maxRedeemPct: s.maxRedeemPct, minRedeem: s.minRedeem },
        friends: { joined: Number(f.joined), waiting: Number(f.waiting) }, history: await history(m.id),
      };
    },
  );
};
