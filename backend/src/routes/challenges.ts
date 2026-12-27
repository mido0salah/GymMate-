import { z } from "zod";
import { sql, type Kysely, type Transaction } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses } from "./schemas.js";

// Challenges with a leaderboard, run by a coach for their clients, by a gym
// for its members, or by a company for its employees on GymMate Pass. Scores come from what people already log, so there's
// nothing extra to fill in: workouts, training volume, minutes, gym visits.

type Tx = Kysely<DB> | Transaction<DB>;
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const METRICS = ["workouts", "volume_kg", "minutes", "check_ins", "pass_visits"] as const;
type Metric = (typeof METRICS)[number];

const ChallengeIn = z.object({
  title: z.string().trim().min(2).max(80),
  description: z.string().trim().max(500).default(""),
  metric: z.enum(METRICS),
  goal: z.number().positive().max(10_000_000).nullable().default(null),
  prize: z.string().trim().max(120).default(""),
  startsOn: DateStr,
  endsOn: DateStr,
});
const Row = z.object({ rank: z.number(), userId: z.string(), name: z.string(), score: z.number(), done: z.boolean(), me: z.boolean() });
const ChallengeOut = z.object({
  id: z.string(), ownerKind: z.string(), ownerName: z.string(), coachUserId: z.string().nullable(), gymId: z.string().nullable(), corporateId: z.string().nullable(),
  title: z.string(), description: z.string(), metric: z.string(), goal: z.number().nullable(), prize: z.string(),
  startsOn: z.string(), endsOn: z.string(), status: z.string(), phase: z.enum(["upcoming", "live", "ended", "cancelled"]),
  participants: z.number(), joined: z.boolean(), myScore: z.number().nullable(), myRank: z.number().nullable(), top: z.array(Row),
});

type Ch = {
  id: string; owner_kind: string; coach_user_id: string | null; gym_id: string | null; corporate_id: string | null; title: string; description: string; metric: Metric; goal: string | null;
  prize: string; starts_on: string; ends_on: string; status: string; owner_name: string | null;
};

/** Each participant's score, best first. Ties go to whoever joined first. */
export async function leaderboard(db: Tx, c: Pick<Ch, "id" | "metric" | "starts_on" | "ends_on" | "gym_id" | "goal">, viewerId: string | null) {
  const from = sql`(${c.starts_on}::date::timestamp at time zone 'Africa/Cairo')`;
  const to = sql`((${c.ends_on}::date + 1)::timestamp at time zone 'Africa/Cairo')`;
  const score = {
    // A workout counts when it has at least one working set.
    workouts: sql<string>`(select count(*) from workout_sessions s where s.user_id = p.user_id and s.started_at >= ${from} and s.started_at < ${to}
      and exists (select 1 from workout_sets w where w.session_id = s.id and not w.is_warmup))`,
    volume_kg: sql<string>`(select coalesce(sum(w.reps * w.weight_kg), 0) from workout_sets w join workout_sessions s on s.id = w.session_id
      where s.user_id = p.user_id and not w.is_warmup and s.started_at >= ${from} and s.started_at < ${to})`,
    // Up to 4 hours a session, so a workout left open doesn't win.
    minutes: sql<string>`(select coalesce(sum(least(extract(epoch from (s.ended_at - s.started_at)) / 60, 240)), 0) from workout_sessions s
      where s.user_id = p.user_id and s.ended_at is not null and s.started_at >= ${from} and s.started_at < ${to})`,
    check_ins: sql<string>`(select count(*) from check_ins ci join gym_members gm on gm.id = ci.member_id where gm.user_id = p.user_id and ci.result = 'ok'
      and ci.created_at >= ${from} and ci.created_at < ${to} ${c.gym_id ? sql`and ci.gym_id = ${c.gym_id}` : sql``})`,
    pass_visits: sql<string>`(select count(*) from pass_visits v where v.user_id = p.user_id and v.visited_on >= ${c.starts_on}::date and v.visited_on <= ${c.ends_on}::date)`,
  }[c.metric];
  const rows = await db.selectFrom("challenge_participants as p").leftJoin("profiles as pr", "pr.user_id", "p.user_id")
    .select(["p.user_id", "pr.display_name", "p.joined_at"]).select(score.as("score"))
    .where("p.challenge_id", "=", c.id).orderBy(sql`score`, "desc").orderBy("p.joined_at").execute();
  const goal = c.goal === null ? null : Number(c.goal);
  return rows.map((r, i) => {
    const s = Math.round(Number(r.score) * 10) / 10;
    return { rank: i + 1, userId: r.user_id, name: r.display_name || "GymMate", score: s, done: goal !== null && s >= goal, me: r.user_id === viewerId };
  });
}

export const challengeRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const base = () =>
    db.selectFrom("challenges as c")
      .leftJoin("coach_profiles as cp", "cp.user_id", "c.coach_user_id")
      .leftJoin("gyms as g", "g.id", "c.gym_id")
      .leftJoin("corporate_accounts as ca", "ca.id", "c.corporate_id")
      .selectAll("c")
      .select(sql<string | null>`coalesce(cp.display_name, g.name, ca.name)`.as("owner_name"));

  const phase = (c: Ch, today: string) =>
    c.status === "cancelled" ? "cancelled" as const : today < c.starts_on ? "upcoming" as const : today > c.ends_on ? "ended" as const : "live" as const;

  const out = async (c: Ch, viewerId: string, topN = 5) => {
    const board = await leaderboard(db, c, viewerId);
    const mine = board.find((r) => r.me) ?? null;
    return {
      id: c.id, ownerKind: c.owner_kind, ownerName: c.owner_name ?? "", coachUserId: c.coach_user_id, gymId: c.gym_id, corporateId: c.corporate_id, title: c.title, description: c.description,
      metric: c.metric, goal: c.goal === null ? null : Number(c.goal), prize: c.prize, startsOn: c.starts_on, endsOn: c.ends_on, status: c.status,
      phase: phase(c, localDate()), participants: board.length, joined: mine !== null, myScore: mine?.score ?? null, myRank: mine?.rank ?? null,
      top: board.slice(0, topN),
    };
  };

  const checkDates = (b: { startsOn: string; endsOn: string }) => {
    const t = localDate();
    if (b.endsOn < b.startsOn) throw badRequest("The end date is before the start date");
    if (b.startsOn < addDays(t, -1)) throw badRequest("The start date has passed");
    if (b.startsOn > addDays(t, 60)) throw badRequest("Start within the next 60 days");
    if (b.endsOn > addDays(b.startsOn, 92)) throw badRequest("A challenge can last up to 3 months");
  };

  /** Can this person see (and join) the challenge? */
  const eligible = async (c: Pick<Ch, "owner_kind" | "coach_user_id" | "gym_id" | "corporate_id">, userId: string) => {
    if (c.owner_kind === "corporate") {
      return !!(await db.selectFrom("corporate_employees").select("id").where("corporate_id", "=", c.corporate_id!).where("user_id", "=", userId)
        .where("status", "=", "active").executeTakeFirst());
    }
    if (c.owner_kind === "coach") {
      return !!(await db.selectFrom("coach_clients").select("id").where("coach_user_id", "=", c.coach_user_id!).where("client_user_id", "=", userId)
        .where("status", "=", "active").executeTakeFirst());
    }
    return !!(await db.selectFrom("gym_members").select("id").where("gym_id", "=", c.gym_id!).where("user_id", "=", userId).where("status", "=", "active").executeTakeFirst());
  };

  /** Tell everyone who can join that a challenge started. */
  const announce = async (tx: Tx, c: { id: string; title: string; coach_user_id: string | null; gym_id: string | null; corporate_id: string | null }, ownerName: string) => {
    const ids = c.corporate_id
      ? (await tx.selectFrom("corporate_employees").select("user_id as u").where("corporate_id", "=", c.corporate_id).where("status", "=", "active").execute())
      : c.coach_user_id
      ? (await tx.selectFrom("coach_clients").select("client_user_id as u").where("coach_user_id", "=", c.coach_user_id).where("status", "=", "active").execute())
      : (await tx.selectFrom("gym_members").select("user_id as u").where("gym_id", "=", c.gym_id!).where("status", "=", "active").where("user_id", "is not", null).execute());
    for (const { u } of ids) {
      if (!u) continue;
      await notify(tx, u, {
        type: "challenge.new", titleAr: `تحدي جديد من ${ownerName}: ${c.title}`, titleEn: `New challenge from ${ownerName}: ${c.title}`,
        bodyAr: "اشترك ونافس على المركز الأول 🏆", bodyEn: "Join and go for first place 🏆", data: { challengeId: c.id }, dedupeKey: `challenge:${c.id}`,
      });
    }
    return ids.length;
  };

  type Owner = { kind: "coach"; coachUserId: string; name: string } | { kind: "gym"; gymId: string; name: string } | { kind: "corporate"; corporateId: string; name: string };
  const create = async (owner: Owner, b: z.infer<typeof ChallengeIn>, userId: string) => {
    checkDates(b);
    return db.transaction().execute(async (tx) => {
      const c = await tx.insertInto("challenges").values({
        owner_kind: owner.kind, coach_user_id: owner.kind === "coach" ? owner.coachUserId : null, gym_id: owner.kind === "gym" ? owner.gymId : null,
        corporate_id: owner.kind === "corporate" ? owner.corporateId : null, title: b.title, description: b.description, metric: b.metric, goal: b.goal, prize: b.prize, starts_on: b.startsOn, ends_on: b.endsOn, created_by: userId,
      }).returningAll().executeTakeFirstOrThrow();
      const reached = await announce(tx, c, owner.name);
      return { id: c.id, reached };
    });
  };

  const loadOwned = async (id: string, where: { coachUserId?: string; gymId?: string; corporateId?: string }) => {
    let q = base().where("c.id", "=", id);
    if (where.corporateId) q = q.where("c.corporate_id", "=", where.corporateId);
    if (where.coachUserId) q = q.where("c.coach_user_id", "=", where.coachUserId);
    if (where.gymId) q = q.where("c.gym_id", "=", where.gymId);
    const c = await q.executeTakeFirst();
    if (!c) throw notFound("Challenge");
    return c as Ch;
  };

  // ------------------------------------------------------------------ coach
  const coachName = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").select(["display_name", "status"]).where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p.display_name;
  };

  app.get(
    "/coach/challenges",
    { schema: { tags: ["challenges"], summary: "My challenges, newest first", response: { 200: z.object({ items: z.array(ChallengeOut) }), ...errorResponses } } },
    async (req) => {
      await coachName(req.user.id);
      const rows = await base().where("c.coach_user_id", "=", req.user.id).orderBy("c.ends_on", "desc").limit(30).execute();
      return { items: await Promise.all(rows.map((c) => out(c as Ch, req.user.id))) };
    },
  );

  app.post(
    "/coach/challenges",
    { schema: { tags: ["challenges"], summary: "Start a challenge for my active clients (they're notified)", body: ChallengeIn, response: { 201: ChallengeOut.extend({ reached: z.number() }), ...errorResponses } } },
    async (req, reply) => {
      const name = await coachName(req.user.id);
      if (req.body.metric === "check_ins" || req.body.metric === "pass_visits") throw badRequest("Gym visits are only for gym and company challenges");
      const { id, reached } = await create({ kind: "coach", coachUserId: req.user.id, name }, req.body, req.user.id);
      return reply.code(201).send({ ...(await out(await loadOwned(id, { coachUserId: req.user.id }), req.user.id)), reached });
    },
  );

  app.post(
    "/coach/challenges/:id/cancel",
    { schema: { tags: ["challenges"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await loadOwned(req.params.id, { coachUserId: req.user.id });
      await db.updateTable("challenges").set({ status: "cancelled" }).where("id", "=", req.params.id).execute();
      return reply.code(204).send(null);
    },
  );

  // -------------------------------------------------------------------- gym
  const GymParams = z.object({ gymId: Uuid });
  app.get(
    "/gyms/:gymId/challenges",
    { schema: { tags: ["challenges"], params: GymParams, response: { 200: z.object({ items: z.array(ChallengeOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.require("challenge.manage", req.params.gymId);
      const rows = await base().where("c.gym_id", "=", req.params.gymId).orderBy("c.ends_on", "desc").limit(30).execute();
      return { items: await Promise.all(rows.map((c) => out(c as Ch, req.user.id))) };
    },
  );

  app.post(
    "/gyms/:gymId/challenges",
    {
      schema: {
        tags: ["challenges"], summary: "Start a challenge for the gym's members (members with the app are notified)", params: GymParams, body: ChallengeIn,
        response: { 201: ChallengeOut.extend({ reached: z.number() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("challenge.manage", gymId);
      if (req.body.metric === "pass_visits") throw badRequest("Pass visits are only for company challenges");
      const g = await db.selectFrom("gyms").select("name").where("id", "=", gymId).executeTakeFirst();
      if (!g) throw notFound("Gym");
      const { id, reached } = await create({ kind: "gym", gymId, name: g.name }, req.body, req.user.id);
      await audit(db, req.auditCtx, { action: "challenge.create", entityType: "challenge", entityId: id, gymId, after: req.body });
      return reply.code(201).send({ ...(await out(await loadOwned(id, { gymId }), req.user.id)), reached });
    },
  );

  app.post(
    "/gyms/:gymId/challenges/:id/cancel",
    { schema: { tags: ["challenges"], params: GymParams.extend({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId, id } = req.params;
      req.authz.require("challenge.manage", gymId);
      await loadOwned(id, { gymId });
      await db.updateTable("challenges").set({ status: "cancelled" }).where("id", "=", id).execute();
      await audit(db, req.auditCtx, { action: "challenge.cancel", entityType: "challenge", entityId: id, gymId });
      return reply.code(204).send(null);
    },
  );

  // -------------------------------------------------------------- company
  const isManager = async (corporateId: string, userId: string) =>
    !!(await db.selectFrom("corporate_managers").select("user_id").where("corporate_id", "=", corporateId).where("user_id", "=", userId).executeTakeFirst());
  const CorpParams = z.object({ id: Uuid });
  const managerOf = async (corporateId: string, userId: string) => {
    if (!(await isManager(corporateId, userId))) throw forbidden();
    const a = await db.selectFrom("corporate_accounts").select(["name", "status"]).where("id", "=", corporateId).executeTakeFirstOrThrow();
    return a;
  };
  app.get(
    "/corporate/:id/challenges",
    { schema: { tags: ["corporate"], summary: "The company's challenges (boards show only employees who joined)", params: CorpParams, response: { 200: z.object({ items: z.array(ChallengeOut) }), ...errorResponses } } },
    async (req) => {
      await managerOf(req.params.id, req.user.id);
      const rows = await base().where("c.corporate_id", "=", req.params.id).orderBy("c.ends_on", "desc").limit(30).execute();
      return { items: await Promise.all(rows.map((c) => out(c as Ch, req.user.id))) };
    },
  );

  app.post(
    "/corporate/:id/challenges",
    {
      schema: {
        tags: ["corporate"], summary: "Sponsor a challenge for the company's active employees (they're notified; joining is their choice)", params: CorpParams, body: ChallengeIn,
        response: { 201: ChallengeOut.extend({ reached: z.number() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const corporateId = req.params.id;
      const a = await managerOf(corporateId, req.user.id);
      if (a.status !== "active") throw badRequest("This company account is not active");
      if (req.body.metric === "check_ins") throw badRequest("Use pass_visits for company challenges");
      const { id, reached } = await create({ kind: "corporate", corporateId, name: a.name }, req.body, req.user.id);
      await audit(db, req.auditCtx, { action: "challenge.create", entityType: "challenge", entityId: id, after: { ...req.body, corporateId } });
      return reply.code(201).send({ ...(await out(await loadOwned(id, { corporateId }), req.user.id)), reached });
    },
  );

  app.post(
    "/corporate/:id/challenges/:challengeId/cancel",
    { schema: { tags: ["corporate"], params: CorpParams.extend({ challengeId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await managerOf(req.params.id, req.user.id);
      await loadOwned(req.params.challengeId, { corporateId: req.params.id });
      await db.updateTable("challenges").set({ status: "cancelled" }).where("id", "=", req.params.challengeId).execute();
      await audit(db, req.auditCtx, { action: "challenge.cancel", entityType: "challenge", entityId: req.params.challengeId });
      return reply.code(204).send(null);
    },
  );

  // ----------------------------------------------------------------- member
  app.get(
    "/me/challenges",
    { schema: { tags: ["challenges"], summary: "Challenges I can join or joined (live, upcoming, and ended in the last week)", response: { 200: z.object({ items: z.array(ChallengeOut) }), ...errorResponses } } },
    async (req) => {
      const uid = req.user.id;
      const since = addDays(localDate(), -7);
      const rows = await base()
        .where("c.status", "=", "active")
        .where("c.ends_on", ">=", since)
        .where((eb) => eb.or([
          eb.exists(eb.selectFrom("challenge_participants as p").select("p.user_id").whereRef("p.challenge_id", "=", "c.id").where("p.user_id", "=", uid)),
          eb.and([eb("c.owner_kind", "=", "coach"), eb.exists(eb.selectFrom("coach_clients as cc").select("cc.id").whereRef("cc.coach_user_id", "=", "c.coach_user_id")
            .where("cc.client_user_id", "=", uid).where("cc.status", "=", "active"))]),
          eb.and([eb("c.owner_kind", "=", "gym"), eb.exists(eb.selectFrom("gym_members as gm").select("gm.id").whereRef("gm.gym_id", "=", "c.gym_id")
            .where("gm.user_id", "=", uid).where("gm.status", "=", "active"))]),
          eb.and([eb("c.owner_kind", "=", "corporate"), eb.exists(eb.selectFrom("corporate_employees as ce").select("ce.id").whereRef("ce.corporate_id", "=", "c.corporate_id")
            .where("ce.user_id", "=", uid).where("ce.status", "=", "active"))]),
        ]))
        .orderBy("c.ends_on").limit(20).execute();
      const items = await Promise.all(rows.map((c) => out(c as Ch, uid, 3)));
      const order = { live: 0, upcoming: 1, ended: 2, cancelled: 3 };
      return { items: items.sort((a, b) => order[a.phase] - order[b.phase]) };
    },
  );

  app.get(
    "/challenges/:id",
    { schema: { tags: ["challenges"], summary: "A challenge and its full leaderboard", params: z.object({ id: Uuid }), response: { 200: ChallengeOut, ...errorResponses } } },
    async (req) => {
      const c = (await base().where("c.id", "=", req.params.id).executeTakeFirst()) as Ch | undefined;
      if (!c) throw notFound("Challenge");
      const owner = c.coach_user_id === req.user.id || (c.gym_id !== null && req.authz.can("challenge.manage", c.gym_id)) ||
        (c.corporate_id !== null && (await isManager(c.corporate_id, req.user.id)));
      const joined = !!(await db.selectFrom("challenge_participants").select("user_id").where("challenge_id", "=", c.id).where("user_id", "=", req.user.id).executeTakeFirst());
      if (!owner && !joined && !(await eligible(c, req.user.id))) throw notFound("Challenge");
      return out(c, req.user.id, 100);
    },
  );

  app.post(
    "/me/challenges/:id/join",
    { schema: { tags: ["challenges"], params: z.object({ id: Uuid }), response: { 200: ChallengeOut, ...errorResponses } } },
    async (req) => {
      const c = (await base().where("c.id", "=", req.params.id).executeTakeFirst()) as Ch | undefined;
      if (!c || !(await eligible(c, req.user.id))) throw notFound("Challenge");
      const p = phase(c, localDate());
      if (p === "ended" || p === "cancelled") throw badRequest("This challenge is over");
      await db.insertInto("challenge_participants").values({ challenge_id: c.id, user_id: req.user.id }).onConflict((oc) => oc.doNothing()).execute();
      return out(c, req.user.id);
    },
  );

  app.post(
    "/me/challenges/:id/leave",
    { schema: { tags: ["challenges"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await db.deleteFrom("challenge_participants").where("challenge_id", "=", req.params.id).where("user_id", "=", req.user.id).execute();
      return reply.code(204).send(null);
    },
  );
};
