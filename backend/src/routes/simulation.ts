import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { forbidden, notFound } from "../lib/errors.js";
import { localDate } from "../services/memberships.js";
import { SimulationIn, simulate, type SimulationInput } from "../services/simulation.js";
import { Uuid, errorResponses } from "./schemas.js";

// Financial simulation for GymMate's management (spec section 26). Starting
// values come from the real platform (last 30 days) and the configured rates;
// anything the platform can't know (fees, AI price, support cost) starts at 0
// for the admin to fill in. Results are what-ifs, not forecasts.

export interface SimulationRates { commissionCoach: number; commissionShop: number; pickupGymShare: number; coachGymShare: number; premiumPrice?: number | undefined }

const r4 = (n: number) => Math.round(n * 10_000) / 10_000;
const r2 = (n: number) => Math.round(n * 100) / 100;
const Result = z.object({
  totalMembers: z.number(), activeMembers: z.number(), gmv: z.number(), revenue: z.number(),
  revenueBySource: z.record(z.string(), z.number()), gmvBySource: z.record(z.string(), z.number()), costs: z.record(z.string(), z.number()),
  partners: z.record(z.string(), z.number()), grossProfit: z.number(), grossMarginPct: z.number().nullable(), contribution: z.number(),
  contributionMarginPct: z.number().nullable(), revenuePerActiveMember: z.number(), annualRevenue: z.number(),
});
const Scenario = z.object({ id: z.string(), name: z.string(), inputs: SimulationIn, createdAt: z.date() });

export const simulationRoutes: FastifyPluginAsyncZod<{ db: Db; rates: SimulationRates }> = async (app, { db, rates }) => {
  app.addHook("onRequest", app.authenticate);
  const allowed = (authz: { canPlatform(p: string): boolean }) => {
    if (!authz.canPlatform("platform.admin") && !authz.canPlatform("platform.billing")) throw forbidden();
  };

  /** What the platform actually did in the last 30 days, and the inputs that follow from it. */
  async function actuals() {
    const since = sql<Date>`now() - interval '30 days'`;
    const today = localDate();
    const g = await db.selectFrom("gyms").select(sql<number>`count(*)::int`.as("n")).where("status", "=", "active").executeTakeFirstOrThrow();
    const m = await db.selectFrom("gym_members as m").innerJoin("gyms as g", "g.id", "m.gym_id")
      .select([sql<number>`count(*)::int`.as("n"), sql<number>`count(m.user_id)::int`.as("app")]).where("m.status", "=", "active").where("g.status", "=", "active").executeTakeFirstOrThrow();
    const orders = await db.selectFrom("orders").select(["kind", sql<number>`count(*)::int`.as("n"), sql<number>`count(distinct user_id)::int`.as("buyers"),
      sql<string>`coalesce(sum(amount), 0)`.as("gmv"), sql<string>`coalesce(sum(commission_amount), 0)`.as("commission"), sql<string>`coalesce(sum(partner_amount), 0)`.as("partner")])
      .where("status", "=", "paid").where("paid_at", ">=", since).groupBy("kind").execute();
    const byKind = Object.fromEntries(orders.map((o) => [o.kind, { orders: o.n, buyers: o.buyers, gmv: Number(o.gmv), commission: Number(o.commission), partner: Number(o.partner) }]));
    const pickups = await db.selectFrom("orders").select(sql<number>`count(*)::int`.as("n")).where("kind", "=", "shop").where("status", "=", "paid").where("paid_at", ">=", since)
      .where("partner_gym_id", "is not", null).executeTakeFirstOrThrow();
    const coachReferred = await db.selectFrom("orders").select(sql<string>`coalesce(sum(amount), 0)`.as("s")).where("kind", "=", "coach_package").where("status", "=", "paid")
      .where("paid_at", ">=", since).where("partner_gym_id", "is not", null).executeTakeFirstOrThrow();
    const premiumNow = await db.selectFrom("premium_periods").select(sql<number>`count(distinct user_id)::int`.as("n")).where("status", "=", "active")
      .where("starts_on", "<=", today).where("ends_on", ">=", today).executeTakeFirstOrThrow();
    const passNow = await db.selectFrom("pass_subscriptions").select(sql<number>`count(distinct user_id)::int`.as("n")).where("status", "=", "active")
      .where("starts_on", "<=", today).where("ends_on", ">=", today).executeTakeFirstOrThrow();
    const visits = await db.selectFrom("pass_visits").select([sql<number>`count(*)::int`.as("n"), sql<string>`coalesce(avg(payout_amount), 0)`.as("payout")])
      .where("created_at", ">=", since).executeTakeFirstOrThrow();
    const ai = await db.selectFrom("ai_requests").select([sql<number>`count(distinct user_id)::int`.as("users"), sql<string>`coalesce(sum(input_tokens), 0)`.as("inp"),
      sql<string>`coalesce(sum(output_tokens), 0)`.as("out")]).where("created_at", ">=", since).where("status", "=", "ok").executeTakeFirstOrThrow();
    const invoices = await db.selectFrom("gym_invoices").select([sql<number>`count(*)::int`.as("n"), sql<string>`coalesce(avg(amount), 0)`.as("avg")])
      .where("status", "<>", "void").where("month", ">=", sql<string>`date_trunc('month', current_date - 31)::date`).executeTakeFirstOrThrow();

    const active = m.app;
    const k = (kind: string) => byKind[kind] ?? { orders: 0, buyers: 0, gmv: 0, commission: 0, partner: 0 };
    const coach = k("coach_package"), shop = k("shop"), pass = k("pass");
    const per = (n: number, d: number) => (d > 0 ? n / d : 0);
    const defaults: SimulationInput = {
      gyms: g.n,
      membersPerGym: Math.round(per(m.n, g.n)),
      activationRate: r4(Math.min(1, per(m.app, m.n))),
      saasPricePerGym: r2(Number(invoices.avg)),
      premiumConversion: r4(Math.min(1, per(premiumNow.n, active))),
      premiumPrice: rates.premiumPrice ?? 0,
      coachingConversion: r4(Math.min(1, per(coach.buyers, active))),
      avgCoachingValue: r2(per(coach.gmv, coach.orders)),
      coachCommission: rates.commissionCoach,
      coachGymShare: rates.coachGymShare,
      coachReferredShare: r4(Math.min(1, per(Number(coachReferred.s), coach.gmv))),
      marketplaceBuyerRate: r4(Math.min(1, per(shop.buyers, active))),
      avgOrderValue: r2(per(shop.gmv, shop.orders)),
      shopCommission: rates.commissionShop,
      pickupShare: rates.pickupGymShare,
      pickupRate: r4(Math.min(1, per(pickups.n, shop.orders))),
      passSubscribers: passNow.n,
      passPrice: r2(per(pass.gmv, pass.orders)),
      passVisitsPerSubscriber: Math.min(31, r2(per(visits.n, passNow.n))),
      passPayoutPerVisit: r2(Number(visits.payout)),
      aiCostPerActiveMember: 0,
      paymentFeeRate: 0,
      supportCostPerGym: 0,
      infraCostMonthly: 0,
    };
    return {
      defaults,
      last30Days: {
        activeGyms: g.n, activeMembers: m.n, membersWithApp: m.app, premiumMembers: premiumNow.n, passHolders: passNow.n, passVisits: visits.n,
        orders: byKind, aiUsers: ai.users, aiInputTokens: Number(ai.inp), aiOutputTokens: Number(ai.out),
        aiTokensPerUser: ai.users > 0 ? Math.round((Number(ai.inp) + Number(ai.out)) / ai.users) : 0,
      },
    };
  }

  app.get(
    "/admin/simulation",
    {
      schema: {
        tags: ["admin"], summary: "Starting values from the last 30 days, the result for them, and saved scenarios",
        description: "Fees, AI price, support and infrastructure costs start at 0: the platform can't know them. Results are what-ifs, not forecasts.",
        response: {
          200: z.object({ defaults: SimulationIn, result: Result, last30Days: z.record(z.string(), z.unknown()), scenarios: z.array(Scenario) }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      allowed(req.authz);
      const a = await actuals();
      const scenarios = await db.selectFrom("simulation_scenarios").selectAll().orderBy("created_at", "desc").limit(50).execute();
      return {
        defaults: a.defaults, result: simulate(a.defaults), last30Days: a.last30Days,
        scenarios: scenarios.map((s) => ({ id: s.id, name: s.name, inputs: SimulationIn.parse(s.inputs), createdAt: s.created_at })),
      };
    },
  );

  app.post(
    "/admin/simulation/run",
    { schema: { tags: ["admin"], summary: "Monthly results for a set of assumptions", body: SimulationIn, response: { 200: Result, ...errorResponses } } },
    async (req) => {
      allowed(req.authz);
      return simulate(req.body);
    },
  );

  app.post(
    "/admin/simulation/scenarios",
    { schema: { tags: ["admin"], summary: "Save a scenario", body: z.object({ name: z.string().trim().min(2).max(80), inputs: SimulationIn }), response: { 201: Scenario, ...errorResponses } } },
    async (req, reply) => {
      allowed(req.authz);
      const s = await db.insertInto("simulation_scenarios").values({ name: req.body.name, inputs: JSON.stringify(req.body.inputs), created_by: req.user.id }).returningAll().executeTakeFirstOrThrow();
      await audit(db, req.auditCtx, { action: "simulation.scenario_saved", entityType: "simulation_scenario", entityId: s.id, after: { name: s.name } });
      return reply.code(201).send({ id: s.id, name: s.name, inputs: req.body.inputs, createdAt: s.created_at });
    },
  );

  app.delete(
    "/admin/simulation/scenarios/:id",
    { schema: { tags: ["admin"], summary: "Delete a saved scenario", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      allowed(req.authz);
      const r = await db.deleteFrom("simulation_scenarios").where("id", "=", req.params.id).executeTakeFirst();
      if (Number(r.numDeletedRows) === 0) throw notFound("Scenario");
      await audit(db, req.auditCtx, { action: "simulation.scenario_deleted", entityType: "simulation_scenario", entityId: req.params.id });
      return reply.code(204).send(null);
    },
  );
};
