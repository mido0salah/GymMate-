import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { scoreCoach, type MatchMember } from "../services/coach-match.js";
import { CoachProfileOut, toCoachProfile } from "./coach.js";
import { Uuid, errorResponses } from "./schemas.js";

// Coach matching and sponsored coach listings (spec sections 10 and 22).
// Matches are ranked only by fit; sponsored coaches come back in their own
// list, and the app always labels them as ads.

const ReasonOut = z.object({
  code: z.enum(["goal", "beginners", "advanced", "women", "language", "city", "verified", "rating", "experience", "budget"]),
  specialty: z.string().optional(), language: z.string().optional(), city: z.string().optional(),
  value: z.number().optional(), count: z.number().optional(), years: z.number().optional(), price: z.number().optional(),
});
const FeaturedOut = z.object({
  id: z.string(), coachUserId: z.string(), coachName: z.string(), startsOn: z.string(), endsOn: z.string(), amount: z.number(), note: z.string(),
  status: z.enum(["active", "ended"]), live: z.boolean(), createdAt: z.string(),
});
const Day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

export const coachMatchRoutes: FastifyPluginAsyncZod<{ db: Db; now?: () => Date }> = async (app, { db, now = () => new Date() }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate("Africa/Cairo", now());

  const published = (exclude: string) => db.selectFrom("coach_profiles as c").selectAll("c").where("c.status", "=", "published").where("c.user_id", "<>", exclude);
  const prices = async (ids: string[]) => {
    if (!ids.length) return new Map<string, number>();
    const rows = await db.selectFrom("coach_packages").select(["coach_user_id", (eb) => eb.fn.min("price").as("p")]).where("coach_user_id", "in", ids).where("status", "=", "active").groupBy("coach_user_id").execute();
    return new Map(rows.map((r) => [r.coach_user_id, Number(r.p)]));
  };

  app.get(
    "/coaches/match",
    {
      schema: {
        tags: ["coaches"],
        summary: "Coaches that fit my goal, with the reasons",
        description: "Ranked by fit only. Sponsored coaches are returned apart in `sponsored`, never mixed into `items`.",
        querystring: z.object({
          mode: z.enum(["online", "in_gym"]).optional(),
          maxPrice: z.coerce.number().min(0).max(1_000_000).optional(),
          city: z.string().trim().max(60).optional(),
          limit: z.coerce.number().int().min(1).max(20).default(5),
        }),
        response: {
          200: z.object({
            basedOn: z.object({ goal: z.string().nullable(), experience: z.string().nullable(), language: z.string(), city: z.string().nullable() }),
            missing: z.array(z.enum(["goal", "experience"])),
            items: z.array(z.object({ coach: CoachProfileOut, score: z.number(), reasons: z.array(ReasonOut), fromPrice: z.number().nullable() })),
            sponsored: z.array(z.object({ coach: CoachProfileOut, fromPrice: z.number().nullable() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const f = req.query;
      const p = await db.selectFrom("profiles").select(["goal", "experience", "sex", "language"]).where("user_id", "=", req.user.id).executeTakeFirst();
      const gymCity = f.city ? null : await db.selectFrom("gym_members as m").innerJoin("gyms as g", "g.id", "m.gym_id").select("g.city")
        .where("m.user_id", "=", req.user.id).where("m.status", "=", "active").where("g.city", "<>", "").orderBy("m.created_at", "desc").executeTakeFirst();
      const member: MatchMember = { goal: p?.goal ?? null, experience: p?.experience ?? null, sex: p?.sex ?? null, language: p?.language ?? "ar", city: f.city || gymCity?.city || null };

      let q = published(req.user.id)
        .select((eb) => eb.selectFrom("coach_clients as l").select((e) => e.fn.countAll<string>().as("n")).whereRef("l.coach_user_id", "=", "c.user_id").where("l.status", "in", ["active", "paused"]).as("taken"))
        .where((eb) => eb.not(eb.exists(eb.selectFrom("coach_clients as l").select("l.id").whereRef("l.coach_user_id", "=", "c.user_id").where("l.client_user_id", "=", req.user.id).where("l.status", "in", ["pending", "active", "paused"]))));
      if (f.mode) q = q.where(sql<boolean>`${f.mode} = any(c.modes)`);
      const rows = (await q.limit(500).execute()).filter((r) => Number(r.taken ?? 0) < r.max_clients);
      const price = await prices(rows.map((r) => r.user_id));

      const scored = rows
        .map((r) => {
          const fromPrice = price.get(r.user_id) ?? null;
          const c = toCoachProfile(r);
          return { coach: c, fromPrice, ...scoreCoach(member, { ...c, fromPrice }, { mode: f.mode, maxPrice: f.maxPrice }) };
        })
        .filter((x) => f.maxPrice === undefined || (x.fromPrice !== null && x.fromPrice <= f.maxPrice))
        .filter((x) => !f.mode || f.mode !== "in_gym" || !member.city || x.coach.city.trim().toLowerCase() === member.city.trim().toLowerCase())
        .sort((a, b) => b.score - a.score || b.coach.ratingAvg - a.coach.ratingAvg || a.coach.userId.localeCompare(b.coach.userId))
        .slice(0, f.limit);

      const d = today();
      const sp = await published(req.user.id).innerJoin("featured_coaches as fc", "fc.coach_user_id", "c.user_id")
        .where("fc.status", "=", "active").where("fc.starts_on", "<=", d).where("fc.ends_on", ">=", d)
        .orderBy(sql`random()`).limit(3).execute();
      const seen = new Set<string>();
      const spPrice = await prices(sp.map((r) => r.user_id));
      const sponsored = sp.filter((r) => !seen.has(r.user_id) && seen.add(r.user_id)).map((r) => ({ coach: toCoachProfile(r), fromPrice: spPrice.get(r.user_id) ?? null }));

      const missing: ("goal" | "experience")[] = [];
      if (!member.goal) missing.push("goal");
      if (!member.experience) missing.push("experience");
      return { basedOn: { goal: member.goal, experience: member.experience, language: member.language, city: member.city }, missing, items: scored, sponsored };
    },
  );

  // ---------------------------------------------------------------- admin
  const allowed = (authz: { canPlatform(p: string): boolean }) => {
    if (!authz.canPlatform("platform.admin") && !authz.canPlatform("platform.billing")) throw forbidden();
  };
  const toFeatured = (r: { id: string; coach_user_id: string; display_name: string; starts_on: string; ends_on: string; amount: string; note: string; status: "active" | "ended"; created_at: Date }) => {
    const d = today();
    return {
      id: r.id, coachUserId: r.coach_user_id, coachName: r.display_name, startsOn: r.starts_on, endsOn: r.ends_on, amount: Number(r.amount), note: r.note,
      status: r.status, live: r.status === "active" && r.starts_on <= d && r.ends_on >= d, createdAt: r.created_at.toISOString(),
    };
  };
  const featured = () => db.selectFrom("featured_coaches as f").innerJoin("coach_profiles as c", "c.user_id", "f.coach_user_id")
    .select(["f.id", "f.coach_user_id", "c.display_name", sql<string>`f.starts_on::text`.as("starts_on"), sql<string>`f.ends_on::text`.as("ends_on"), "f.amount", "f.note", "f.status", "f.created_at"]);

  app.get(
    "/admin/featured-coaches",
    { schema: { tags: ["admin"], summary: "Sponsored coach listings", response: { 200: z.object({ items: z.array(FeaturedOut) }), ...errorResponses } } },
    async (req) => {
      allowed(req.authz);
      return { items: (await featured().orderBy("f.created_at", "desc").limit(200).execute()).map(toFeatured) };
    },
  );

  app.post(
    "/admin/featured-coaches",
    {
      schema: {
        tags: ["admin"], summary: "Sell a sponsored listing to a coach",
        body: z.object({ coachUserId: Uuid, startsOn: Day, endsOn: Day, amount: z.number().min(0).max(1_000_000), note: z.string().trim().max(300).default("") }),
        response: { 201: FeaturedOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      allowed(req.authz);
      const b = req.body;
      if (b.endsOn < b.startsOn) throw badRequest("The end date is before the start date");
      if (b.endsOn > addDays(b.startsOn, 366)) throw badRequest("A listing can run for a year at most");
      if (b.endsOn < today()) throw badRequest("This listing would already be over");
      const c = await db.selectFrom("coach_profiles").select("status").where("user_id", "=", b.coachUserId).executeTakeFirst();
      if (!c) throw notFound("Coach");
      if (c.status !== "published") throw badRequest("Only a published coach can be sponsored");
      const row = await db.insertInto("featured_coaches")
        .values({ coach_user_id: b.coachUserId, starts_on: b.startsOn, ends_on: b.endsOn, amount: b.amount, note: b.note, created_by: req.user.id })
        .returning("id").executeTakeFirstOrThrow();
      await audit(db, req.auditCtx, { action: "featured_coach.created", entityType: "featured_coach", entityId: row.id, after: { ...b } });
      return reply.code(201).send(toFeatured(await featured().where("f.id", "=", row.id).executeTakeFirstOrThrow()));
    },
  );

  app.post(
    "/admin/featured-coaches/:id/end",
    { schema: { tags: ["admin"], summary: "End a sponsored listing now", params: z.object({ id: Uuid }), response: { 200: FeaturedOut, ...errorResponses } } },
    async (req) => {
      allowed(req.authz);
      const r = await db.updateTable("featured_coaches").set({ status: "ended" }).where("id", "=", req.params.id).returning("id").executeTakeFirst();
      if (!r) throw notFound("Listing");
      await audit(db, req.auditCtx, { action: "featured_coach.ended", entityType: "featured_coach", entityId: r.id });
      return toFeatured(await featured().where("f.id", "=", r.id).executeTakeFirstOrThrow());
    },
  );
};
