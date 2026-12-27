import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, notFound } from "../lib/errors.js";
import { notify } from "../services/payments.js";
import { CoachProfileOut, toCoachProfile } from "./coach.js";
import { Uuid, errorResponses } from "./schemas.js";

// Comparing online coaches side by side, and gyms recommending coaches to
// their members. A member of the gym who buys from a recommended coach earns
// the gym a share of GymMate's commission; the coach's payout is unchanged.

const MAX_PARTNERS = 30;

const CompareOut = CoachProfileOut.extend({
  certifications: z.array(z.string()),
  packages: z.array(z.object({ id: z.string(), titleEn: z.string(), titleAr: z.string(), mode: z.string(), durationDays: z.number(), price: z.number() })),
  fromPrice: z.number().nullable().describe("Cheapest package"),
  monthlyFrom: z.number().nullable().describe("Cheapest package's price per 30 days"),
  activeClients: z.number(),
  spotsLeft: z.number(),
  transformations: z.number().describe("Published, consented client transformations"),
  recommendedBy: z.string().nullable().describe("Name of one of the caller's gyms that recommends this coach"),
});

const PartnerOut = z.object({
  coach: CoachProfileOut, note: z.string(), since: z.date(), fromPrice: z.number().nullable(),
  membersReferred: z.number().describe("Members of this gym who bought from this coach since the gym started recommending them"),
  earned: z.number().nullable().describe("The gym's share so far (needs revenue.read)"),
});

const round2 = (n: number) => Math.round(n * 100) / 100;

export const coachPartnerRoutes: FastifyPluginAsyncZod<{ db: Db; coachGymShare: number; commissionCoach: number }> = async (app, { db, coachGymShare, commissionCoach }) => {
  app.addHook("onRequest", app.authenticate);
  const sharePercent = round2(Math.min(coachGymShare, commissionCoach) * 100);

  const cheapest = async (coachIds: string[]) => {
    if (!coachIds.length) return new Map<string, { id: string; coach_user_id: string; title_en: string; title_ar: string; mode: string; duration_days: number; price: string }[]>();
    const rows = await db.selectFrom("coach_packages").select(["id", "coach_user_id", "title_en", "title_ar", "mode", "duration_days", "price"])
      .where("coach_user_id", "in", coachIds).where("status", "=", "active").orderBy("price").execute();
    const m = new Map<string, typeof rows>();
    for (const r of rows) m.set(r.coach_user_id, [...(m.get(r.coach_user_id) ?? []), r]);
    return m;
  };

  /** The caller's gyms (active member) that recommend each coach. */
  const myGymsRecommending = async (userId: string, coachIds: string[]) => {
    if (!coachIds.length) return new Map<string, { gym_id: string; name: string; note: string }>();
    const rows = await db.selectFrom("gym_coach_partners as cp").innerJoin("gym_members as m", "m.gym_id", "cp.gym_id").innerJoin("gyms as g", "g.id", "cp.gym_id")
      .select(["cp.coach_user_id", "cp.gym_id", "g.name", "cp.note"]).where("cp.coach_user_id", "in", coachIds).where("cp.status", "=", "active")
      .where("m.user_id", "=", userId).where("m.status", "=", "active").where("g.status", "=", "active").where("g.verification_status", "=", "verified")
      .orderBy("cp.created_at").orderBy("cp.gym_id").execute();
    const m = new Map<string, { gym_id: string; name: string; note: string }>();
    for (const r of rows) if (!m.has(r.coach_user_id)) m.set(r.coach_user_id, { gym_id: r.gym_id, name: r.name, note: r.note });
    return m;
  };

  // ------------------------------------------------------------- compare
  app.get(
    "/coaches/compare",
    {
      schema: {
        tags: ["coaches"], summary: "Compare 2 to 4 published coaches side by side",
        querystring: z.object({ ids: z.string().transform((s) => [...new Set(s.split(",").map((x) => x.trim()).filter(Boolean))]).pipe(z.array(Uuid).min(2).max(4)) }),
        response: { 200: z.object({ items: z.array(CompareOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const ids = req.query.ids;
      const profiles = await db.selectFrom("coach_profiles").selectAll().where("user_id", "in", ids).where("status", "=", "published").execute();
      if (profiles.length < 2) throw notFound("Coaches");
      const found = profiles.map((p) => p.user_id);
      const [pkgs, certs, clients, transformations, recommended] = await Promise.all([
        cheapest(found),
        db.selectFrom("coach_certifications").select(["coach_user_id", "title"]).where("coach_user_id", "in", found).where("status", "=", "approved").execute(),
        db.selectFrom("coach_clients").select(["coach_user_id", (eb) => eb.fn.countAll<string>().as("n")]).where("coach_user_id", "in", found).where("status", "in", ["active", "paused"])
          .groupBy("coach_user_id").execute(),
        db.selectFrom("coach_transformations").select(["coach_user_id", (eb) => eb.fn.countAll<string>().as("n")]).where("coach_user_id", "in", found).where("status", "=", "published")
          .groupBy("coach_user_id").execute(),
        myGymsRecommending(req.user.id, found),
      ]);
      // Keep the order the member picked.
      const items = ids.flatMap((id) => {
        const p = profiles.find((x) => x.user_id === id);
        if (!p) return [];
        const list = pkgs.get(id) ?? [];
        const active = Number(clients.find((c) => c.coach_user_id === id)?.n ?? 0);
        const monthly = list.length ? Math.min(...list.map((k) => (Number(k.price) * 30) / k.duration_days)) : null;
        return [{
          ...toCoachProfile(p),
          certifications: certs.filter((c) => c.coach_user_id === id).map((c) => c.title),
          packages: list.map((k) => ({ id: k.id, titleEn: k.title_en, titleAr: k.title_ar, mode: k.mode, durationDays: k.duration_days, price: Number(k.price) })),
          fromPrice: list.length ? Number(list[0]!.price) : null,
          monthlyFrom: monthly === null ? null : Math.round(monthly),
          activeClients: active,
          spotsLeft: Math.max(0, p.max_clients - active),
          transformations: Number(transformations.find((t) => t.coach_user_id === id)?.n ?? 0),
          recommendedBy: recommended.get(id)?.name ?? null,
        }];
      });
      return { items };
    },
  );

  app.get(
    "/me/recommended-coaches",
    {
      schema: {
        tags: ["coaches"], summary: "Online coaches my gyms recommend",
        response: {
          200: z.object({ items: z.array(z.object({ gymId: z.string(), gymName: z.string(), note: z.string(), fromPrice: z.number().nullable(), coach: CoachProfileOut })) }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const rows = await db.selectFrom("gym_coach_partners as cp").innerJoin("gym_members as m", "m.gym_id", "cp.gym_id").innerJoin("gyms as g", "g.id", "cp.gym_id")
        .innerJoin("coach_profiles as c", "c.user_id", "cp.coach_user_id")
        .selectAll("c").select(["cp.gym_id", "g.name as gym_name", "cp.note"])
        .where("cp.status", "=", "active").where("c.status", "=", "published").where("m.user_id", "=", req.user.id).where("m.status", "=", "active")
        .where("g.status", "=", "active").where("g.verification_status", "=", "verified").where("c.user_id", "<>", req.user.id)
        .orderBy("cp.created_at").limit(60).execute();
      const prices = await cheapest([...new Set(rows.map((r) => r.user_id))]);
      const seen = new Set<string>();
      const items = [];
      for (const r of rows) {
        if (seen.has(r.user_id)) continue;
        seen.add(r.user_id);
        const p = prices.get(r.user_id);
        items.push({ gymId: r.gym_id, gymName: r.gym_name, note: r.note, fromPrice: p?.length ? Number(p[0]!.price) : null, coach: toCoachProfile(r) });
      }
      return { items };
    },
  );

  // ----------------------------------------------------------------- gym
  const GymParams = z.object({ gymId: Uuid });

  app.get(
    "/gyms/:gymId/coach-partners",
    {
      schema: {
        tags: ["gym coach partners"], summary: "Online coaches this gym recommends, members they took on, and the gym's share",
        params: GymParams,
        response: { 200: z.object({ sharePercent: z.number(), verified: z.boolean(), items: z.array(PartnerOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.require("offer.manage", gymId);
      const gym = await db.selectFrom("gyms").select("verification_status").where("id", "=", gymId).executeTakeFirst();
      if (!gym) throw notFound("Gym");
      const rows = await db.selectFrom("gym_coach_partners as cp").innerJoin("coach_profiles as c", "c.user_id", "cp.coach_user_id")
        .selectAll("c").select(["cp.note", "cp.created_at as since"]).where("cp.gym_id", "=", gymId).where("cp.status", "=", "active").orderBy("cp.created_at").execute();
      const coachIds = rows.map((r) => r.user_id);
      const [prices, sales] = await Promise.all([
        cheapest(coachIds),
        coachIds.length
          ? db.selectFrom("orders").select(["payee_id", sql<string>`count(distinct user_id)`.as("buyers"), sql<string>`coalesce(sum(partner_amount), 0)`.as("earned")])
            .where("partner_gym_id", "=", gymId).where("kind", "=", "coach_package").where("status", "=", "paid").where("payee_id", "in", coachIds).groupBy("payee_id").execute()
          : Promise.resolve([]),
      ]);
      const money = req.authz.can("revenue.read", gymId);
      return {
        sharePercent, verified: gym.verification_status === "verified",
        items: rows.map((r) => {
          const s = sales.find((x) => x.payee_id === r.user_id);
          const p = prices.get(r.user_id);
          return {
            coach: toCoachProfile(r), note: r.note, since: r.since, fromPrice: p?.length ? Number(p[0]!.price) : null,
            membersReferred: Number(s?.buyers ?? 0), earned: money ? Number(s?.earned ?? 0) : null,
          };
        }),
      };
    },
  );

  app.put(
    "/gyms/:gymId/coach-partners/:coachUserId",
    {
      schema: {
        tags: ["gym coach partners"], summary: "Recommend an online coach to this gym's members (or change the note)",
        params: GymParams.extend({ coachUserId: Uuid }),
        body: z.object({ note: z.string().trim().max(200).default("") }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, coachUserId } = req.params;
      req.authz.require("offer.manage", gymId);
      const coach = await db.selectFrom("coach_profiles").select(["user_id", "status", "modes"]).where("user_id", "=", coachUserId).executeTakeFirst();
      if (!coach || coach.status !== "published") throw notFound("Coach");
      if (!coach.modes.includes("online")) throw badRequest("This coach doesn't coach online");
      await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("gym_coach_partners").selectAll().where("gym_id", "=", gymId).where("coach_user_id", "=", coachUserId).forUpdate().executeTakeFirst();
        if (before?.ended_by === "coach" && before.status === "ended") throw conflict("This coach asked not to be recommended by your gym");
        if (!before || before.status !== "active") {
          const n = await tx.selectFrom("gym_coach_partners").select((eb) => eb.fn.countAll<string>().as("n")).where("gym_id", "=", gymId).where("status", "=", "active").executeTakeFirstOrThrow();
          if (Number(n.n) >= MAX_PARTNERS) throw conflict(`A gym can recommend up to ${MAX_PARTNERS} coaches`);
        }
        await tx.insertInto("gym_coach_partners").values({ gym_id: gymId, coach_user_id: coachUserId, note: req.body.note, created_by: req.user.id })
          .onConflict((oc) => oc.columns(["gym_id", "coach_user_id"]).doUpdateSet({
            note: req.body.note, status: "active", ended_by: null,
            // A fresh recommendation starts counting again.
            ...(before?.status === "ended" && { created_at: new Date(), created_by: req.user.id }),
          }))
          .execute();
        if (!before || before.status !== "active") {
          const g = await tx.selectFrom("gyms").select("name").where("id", "=", gymId).executeTakeFirstOrThrow();
          await notify(tx, coachUserId, {
            type: "coach.gym_partner", titleEn: `${g.name} recommends you`, titleAr: `${g.name} بيرشّحك لأعضائه`,
            bodyEn: "Their members now see you as a recommended coach. You can opt out from your coach settings.",
            bodyAr: "أعضاء الجيم هيشوفوك ككوتش مرشّح. تقدر تلغي ده من إعداداتك.",
            data: { gymId }, dedupeKey: `coach.gym_partner:${gymId}:${coachUserId}:${Date.now()}`,
          });
        }
        await audit(tx, req.auditCtx, { action: before?.status === "active" ? "coach_partner.updated" : "coach_partner.added", entityType: "gym_coach_partner", entityId: coachUserId, gymId, after: { note: req.body.note } });
      });
      return reply.code(204).send(null);
    },
  );

  app.delete(
    "/gyms/:gymId/coach-partners/:coachUserId",
    {
      schema: {
        tags: ["gym coach partners"], summary: "Stop recommending a coach",
        params: GymParams.extend({ coachUserId: Uuid }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, coachUserId } = req.params;
      req.authz.require("offer.manage", gymId);
      await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gym_coach_partners").set({ status: "ended", ended_by: "gym" }).where("gym_id", "=", gymId).where("coach_user_id", "=", coachUserId)
          .where("status", "=", "active").returning("coach_user_id").executeTakeFirst();
        if (!r) throw notFound("Recommended coach");
        await audit(tx, req.auditCtx, { action: "coach_partner.ended", entityType: "gym_coach_partner", entityId: coachUserId, gymId });
      });
      return reply.code(204).send(null);
    },
  );

  // --------------------------------------------------------------- coach
  app.get(
    "/coach/gym-partners",
    {
      schema: {
        tags: ["coach"], summary: "Gyms that recommend me, and the members they sent",
        response: {
          200: z.object({ items: z.array(z.object({ gymId: z.string(), gymName: z.string(), city: z.string(), note: z.string(), since: z.date(), clients: z.number() })) }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const rows = await db.selectFrom("gym_coach_partners as cp").innerJoin("gyms as g", "g.id", "cp.gym_id")
        .select(["cp.gym_id", "g.name", "g.city", "cp.note", "cp.created_at"])
        .select((eb) => eb.selectFrom("orders as o").select(sql<string>`count(distinct o.user_id)`.as("n")).whereRef("o.partner_gym_id", "=", "cp.gym_id")
          .where("o.payee_id", "=", req.user.id).where("o.kind", "=", "coach_package").where("o.status", "=", "paid").as("clients"))
        .where("cp.coach_user_id", "=", req.user.id).where("cp.status", "=", "active").orderBy("cp.created_at").execute();
      return { items: rows.map((r) => ({ gymId: r.gym_id, gymName: r.name, city: r.city ?? "", note: r.note, since: r.created_at, clients: Number(r.clients ?? 0) })) };
    },
  );

  app.post(
    "/coach/gym-partners/:gymId/leave",
    {
      schema: { tags: ["coach"], summary: "Ask a gym to stop recommending me", params: GymParams, response: { 204: z.null(), ...errorResponses } },
    },
    async (req, reply) => {
      const r = await db.updateTable("gym_coach_partners").set({ status: "ended", ended_by: "coach" }).where("gym_id", "=", req.params.gymId)
        .where("coach_user_id", "=", req.user.id).where("status", "=", "active").returning("gym_id").executeTakeFirst();
      if (!r) throw notFound("Gym");
      await audit(db, req.auditCtx, { action: "coach_partner.left", entityType: "gym_coach_partner", entityId: req.user.id, gymId: req.params.gymId });
      return reply.code(204).send(null);
    },
  );

};
