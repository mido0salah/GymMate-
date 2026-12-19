import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Kysely, Transaction } from "kysely";
import type { Db } from "../db/database.js";
import type { DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { publish } from "../lib/events.js";
import { addDays, daysBetween, localDate } from "../services/memberships.js";
import { Uuid, errorResponses } from "./schemas.js";

// Coach nutrition: meal plans written for a client, meals the client ticks
// off each day, adherence for the coach, and a library of reusable plans.

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const ClientParams = z.object({ clientId: Uuid });
const r1 = (n: number) => Math.round(n * 10) / 10;

const ItemIn = z.object({
  foodId: z.string().trim().min(1).max(40),
  nameEn: z.string().trim().min(1).max(80),
  nameAr: z.string().trim().min(1).max(80),
  grams: z.number().min(1).max(2000),
  kcal: z.number().min(0).max(5000),
  protein: z.number().min(0).max(500),
  carbs: z.number().min(0).max(1000),
  fat: z.number().min(0).max(500),
});
const MealIn = z.object({
  name: z.string().trim().min(1).max(40),
  time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/).nullable().default(null),
  note: z.string().trim().max(300).default(""),
  items: z.array(ItemIn).min(1).max(20),
});
export const MealPlanIn = z.object({
  title: z.string().trim().min(2).max(80),
  kcal: z.number().int().min(800).max(8000),
  proteinG: z.number().int().min(0).max(600),
  carbsG: z.number().int().min(0).max(1200),
  fatG: z.number().int().min(0).max(400),
  waterL: z.number().min(0).max(10).nullable().default(null),
  notes: z.string().trim().max(2000).default(""),
  meals: z.array(MealIn).min(1).max(12),
});
type MealPlanBody = z.infer<typeof MealPlanIn>;
type Meal = z.infer<typeof MealIn>;

const Totals = z.object({ kcal: z.number(), protein: z.number(), carbs: z.number(), fat: z.number() });
const totals = (meals: Meal[]) => {
  const t = { kcal: 0, protein: 0, carbs: 0, fat: 0 };
  for (const m of meals) for (const i of m.items) {
    t.kcal += i.kcal; t.protein += i.protein; t.carbs += i.carbs; t.fat += i.fat;
  }
  return { kcal: Math.round(t.kcal), protein: r1(t.protein), carbs: r1(t.carbs), fat: r1(t.fat) };
};

const MealPlanOut = z.object({
  id: z.string(), title: z.string(), kcal: z.number(), proteinG: z.number(), carbsG: z.number(), fatG: z.number(), waterL: z.number().nullable(),
  notes: z.string(), meals: z.array(MealIn), planned: Totals, isActive: z.boolean(), version: z.number(), coachUserId: z.string(), coachName: z.string().nullable(),
  updatedAt: z.date(),
});
type PlanRow = {
  id: string; title: string; kcal: number; protein_g: number; carbs_g: number; fat_g: number; water_l: string | null; notes: string; meals: unknown;
  updated_at: Date; is_active?: boolean; version?: number; coach_user_id: string; coach_name?: string | null;
};
const toPlan = (p: PlanRow) => {
  const meals = p.meals as Meal[];
  return {
    id: p.id, title: p.title, kcal: p.kcal, proteinG: p.protein_g, carbsG: p.carbs_g, fatG: p.fat_g, waterL: p.water_l === null ? null : Number(p.water_l), notes: p.notes,
    meals, planned: totals(meals), isActive: p.is_active ?? false, version: p.version ?? 1, coachUserId: p.coach_user_id, coachName: p.coach_name ?? null, updatedAt: p.updated_at,
  };
};
const LibraryOut = MealPlanOut.extend({ timesAssigned: z.number() });
const values = (b: MealPlanBody) => ({
  title: b.title, kcal: b.kcal, protein_g: b.proteinG, carbs_g: b.carbsG, fat_g: b.fatG, water_l: b.waterL, notes: b.notes, meals: JSON.stringify(b.meals),
});

const DayOut = z.object({ date: z.string(), eaten: z.number(), meals: z.number() });
const AdherenceOut = z.object({ days: z.array(DayOut), pct: z.number().nullable() });

/** Meals eaten per day for a plan, from the day it started (at most `days` back). */
async function adherence(db: Kysely<DB> | Transaction<DB>, plan: { id: string; meals: unknown; created_at: Date }, days: number) {
  const today = localDate();
  const started = localDate("Africa/Cairo", plan.created_at);
  const from = [addDays(today, -(days - 1)), started].sort().at(-1)!;
  const checks = await db.selectFrom("meal_plan_checks").select(["on_date", "meal_index"]).where("plan_id", "=", plan.id).where("on_date", ">=", from).execute();
  const n = (plan.meals as unknown[]).length;
  const out: z.infer<typeof DayOut>[] = [];
  for (let d = today; d >= from; d = addDays(d, -1)) {
    out.push({ date: d, eaten: checks.filter((c) => c.on_date === d && c.meal_index < n).length, meals: n });
  }
  // Today counts only once something is ticked, so mornings don't look bad.
  const counted = out.filter((d) => d.date !== today || d.eaten > 0);
  const total = counted.reduce((s, d) => s + d.meals, 0);
  return { days: out, pct: total ? Math.round((counted.reduce((s, d) => s + d.eaten, 0) / total) * 100) : null };
}

/** Nutrition adherence over the last 7 days for each client's active coach plan. */
export async function nutritionAdherence(db: Db, coachId: string, clientIds: string[]) {
  if (clientIds.length === 0) return new Map<string, { title: string; pct: number | null }>();
  const plans = await db
    .selectFrom("coach_meal_plans")
    .select(["id", "client_user_id", "title", "meals", "created_at"])
    .where("coach_user_id", "=", coachId)
    .where("client_user_id", "in", clientIds)
    .where("is_active", "=", true)
    .execute();
  const out = new Map<string, { title: string; pct: number | null }>();
  for (const p of plans) out.set(p.client_user_id, { title: p.title, pct: (await adherence(db, p, 7)).pct });
  return out;
}

export const coachNutritionRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const coachOnly = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").select(["user_id", "status", "display_name"]).where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };
  const activeLink = async (coachId: string, clientId: string) => {
    const l = await db.selectFrom("coach_clients").select(["id"]).where("coach_user_id", "=", coachId).where("client_user_id", "=", clientId).where("status", "=", "active").executeTakeFirst();
    if (!l) throw notFound("Client");
    return l.id;
  };

  /** Makes a new plan the client's active one, inside the caller's transaction. */
  const createPlan = async (tx: Transaction<DB>, coachId: string, linkId: string, clientId: string, b: MealPlanBody) => {
    await tx.updateTable("coach_meal_plans").set({ is_active: false }).where("client_user_id", "=", clientId).where("is_active", "=", true).execute();
    const row = await tx
      .insertInto("coach_meal_plans")
      .values({ coach_client_id: linkId, coach_user_id: coachId, client_user_id: clientId, ...values(b) })
      .returningAll()
      .executeTakeFirstOrThrow();
    await publish(tx, { type: "meal_plan.assigned", userIds: [clientId], planId: row.id });
    return row;
  };

  // --------------------------------------------------------- client basics
  app.get(
    "/coach/clients/:clientId/basics",
    {
      schema: {
        tags: ["coach nutrition"],
        summary: "What the coach needs to set targets: sex, age, height, weight, goal, activity",
        params: ClientParams,
        response: {
          200: z.object({
            sex: z.string().nullable(), age: z.number().nullable(), heightCm: z.number().nullable(), weightKg: z.number().nullable(),
            goal: z.string().nullable(), activityLevel: z.string().nullable(), experience: z.string().nullable(),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      await activeLink(req.user.id, req.params.clientId);
      const p = await db.selectFrom("profiles").selectAll().where("user_id", "=", req.params.clientId).executeTakeFirstOrThrow();
      const latest = await db.selectFrom("measurements").select("weight_kg").where("user_id", "=", req.params.clientId).where("weight_kg", "is not", null).orderBy("measured_on", "desc").limit(1).executeTakeFirst();
      const birth = p.birth_date ? String(p.birth_date as unknown as string).slice(0, 10) : null;
      return {
        sex: p.sex, age: birth ? Math.floor(daysBetween(birth, localDate()) / 365.25) : null, heightCm: p.height_cm === null ? null : Number(p.height_cm),
        weightKg: latest?.weight_kg ? Number(latest.weight_kg) : p.weight_kg === null ? null : Number(p.weight_kg), goal: p.goal, activityLevel: p.activity_level, experience: p.experience,
      };
    },
  );

  // ------------------------------------------------------ plans per client
  app.get(
    "/coach/clients/:clientId/meal-plans",
    {
      schema: {
        tags: ["coach nutrition"],
        summary: "Meal plans you wrote for this client (active first) with 14-day adherence",
        params: ClientParams,
        response: { 200: z.object({ items: z.array(MealPlanOut), adherence: AdherenceOut.nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      await activeLink(req.user.id, req.params.clientId);
      const rows = await db
        .selectFrom("coach_meal_plans")
        .selectAll()
        .where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "=", req.params.clientId)
        .orderBy("is_active", "desc")
        .orderBy("updated_at", "desc")
        .limit(10)
        .execute();
      const active = rows.find((r) => r.is_active);
      return { items: rows.map(toPlan), adherence: active ? await adherence(db, active, 14) : null };
    },
  );

  app.post(
    "/coach/clients/:clientId/meal-plans",
    {
      schema: {
        tags: ["coach nutrition"],
        summary: "Give a client a meal plan (it replaces their current one)",
        params: ClientParams,
        body: MealPlanIn,
        response: { 201: MealPlanOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      const linkId = await activeLink(req.user.id, req.params.clientId);
      const row = await db.transaction().execute(async (tx) => {
        const r = await createPlan(tx, req.user.id, linkId, req.params.clientId, req.body);
        await audit(tx, req.auditCtx, { action: "coach.meal_plan_assigned", entityType: "coach_meal_plan", entityId: r.id, after: { clientId: req.params.clientId } });
        return r;
      });
      return reply.code(201).send(toPlan(row));
    },
  );

  app.put(
    "/coach/clients/:clientId/meal-plans/:planId",
    {
      schema: {
        tags: ["coach nutrition"],
        summary: "Update a meal plan you wrote (the client gets the new version; ticks stay)",
        params: z.object({ clientId: Uuid, planId: Uuid }),
        body: MealPlanIn,
        response: { 200: MealPlanOut, ...errorResponses },
      },
    },
    async (req) => {
      await activeLink(req.user.id, req.params.clientId);
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx
          .updateTable("coach_meal_plans")
          .set((eb) => ({ ...values(req.body), version: eb("version", "+", 1) }))
          .where("id", "=", req.params.planId)
          .where("coach_user_id", "=", req.user.id)
          .where("client_user_id", "=", req.params.clientId)
          .returningAll()
          .executeTakeFirst();
        if (!r) throw notFound("Meal plan");
        // A meal that no longer exists can't stay ticked.
        await tx.deleteFrom("meal_plan_checks").where("plan_id", "=", r.id).where("meal_index", ">=", req.body.meals.length).execute();
        await publish(tx, { type: "meal_plan.updated", userIds: [req.params.clientId], planId: r.id, version: r.version });
        return r;
      });
      return toPlan(row);
    },
  );

  app.post(
    "/coach/clients/:clientId/meal-plans/:planId/save-to-library",
    {
      schema: { tags: ["coach nutrition"], summary: "Copy a client's meal plan into your library", params: z.object({ clientId: Uuid, planId: Uuid }), response: { 201: LibraryOut, ...errorResponses } },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      await activeLink(req.user.id, req.params.clientId);
      const p = await db.selectFrom("coach_meal_plans").selectAll().where("id", "=", req.params.planId).where("coach_user_id", "=", req.user.id).where("client_user_id", "=", req.params.clientId).executeTakeFirst();
      if (!p) throw notFound("Meal plan");
      const row = await db
        .insertInto("coach_library_meal_plans")
        .values({ coach_user_id: req.user.id, title: p.title, kcal: p.kcal, protein_g: p.protein_g, carbs_g: p.carbs_g, fat_g: p.fat_g, water_l: p.water_l, notes: p.notes, meals: JSON.stringify(p.meals) })
        .returningAll()
        .executeTakeFirstOrThrow();
      return reply.code(201).send({ ...toPlan(row), timesAssigned: row.times_assigned });
    },
  );

  // ---------------------------------------------------------------- library
  const myLibrary = async (userId: string, id: string) => {
    const row = await db.selectFrom("coach_library_meal_plans").selectAll().where("id", "=", id).where("coach_user_id", "=", userId).executeTakeFirst();
    if (!row) throw notFound("Library meal plan");
    return row;
  };

  app.get(
    "/coach/meal-library",
    { schema: { tags: ["coach nutrition"], summary: "My reusable meal plans", response: { 200: z.object({ items: z.array(LibraryOut) }), ...errorResponses } } },
    async (req) => {
      await coachOnly(req.user.id);
      const rows = await db.selectFrom("coach_library_meal_plans").selectAll().where("coach_user_id", "=", req.user.id).orderBy("updated_at", "desc").limit(200).execute();
      return { items: rows.map((r) => ({ ...toPlan(r), timesAssigned: r.times_assigned })) };
    },
  );

  app.post(
    "/coach/meal-library",
    { schema: { tags: ["coach nutrition"], body: MealPlanIn, response: { 201: LibraryOut, ...errorResponses } } },
    async (req, reply) => {
      await coachOnly(req.user.id);
      const n = await db.selectFrom("coach_library_meal_plans").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).executeTakeFirstOrThrow();
      if (Number(n.n) >= 200) throw conflict("Up to 200 meal plans in your library");
      const row = await db.insertInto("coach_library_meal_plans").values({ coach_user_id: req.user.id, ...values(req.body) }).returningAll().executeTakeFirstOrThrow();
      return reply.code(201).send({ ...toPlan(row), timesAssigned: row.times_assigned });
    },
  );

  app.put(
    "/coach/meal-library/:id",
    { schema: { tags: ["coach nutrition"], params: z.object({ id: Uuid }), body: MealPlanIn, response: { 200: LibraryOut, ...errorResponses } } },
    async (req) => {
      await myLibrary(req.user.id, req.params.id);
      const row = await db.updateTable("coach_library_meal_plans").set(values(req.body)).where("id", "=", req.params.id).returningAll().executeTakeFirstOrThrow();
      return { ...toPlan(row), timesAssigned: row.times_assigned };
    },
  );

  app.delete(
    "/coach/meal-library/:id",
    { schema: { tags: ["coach nutrition"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await myLibrary(req.user.id, req.params.id);
      await db.deleteFrom("coach_library_meal_plans").where("id", "=", req.params.id).execute();
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/coach/meal-library/:id/assign",
    {
      schema: {
        tags: ["coach nutrition"],
        summary: "Give a library meal plan to one or more active clients",
        params: z.object({ id: Uuid }),
        body: z.object({ clientIds: z.array(Uuid).min(1).max(100) }),
        response: { 200: z.object({ assigned: z.array(z.object({ clientUserId: z.string(), planId: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const lib = await myLibrary(req.user.id, req.params.id);
      const ids = [...new Set(req.body.clientIds)];
      const links = await db.selectFrom("coach_clients").select(["id", "client_user_id"]).where("coach_user_id", "=", req.user.id).where("client_user_id", "in", ids).where("status", "=", "active").execute();
      if (links.length !== ids.length) throw badRequest("Every client must be one of your active clients");
      const body: MealPlanBody = {
        title: lib.title, kcal: lib.kcal, proteinG: lib.protein_g, carbsG: lib.carbs_g, fatG: lib.fat_g, waterL: lib.water_l === null ? null : Number(lib.water_l), notes: lib.notes,
        meals: lib.meals as Meal[],
      };
      const assigned = await db.transaction().execute(async (tx) => {
        const out: { clientUserId: string; planId: string }[] = [];
        for (const l of links) out.push({ clientUserId: l.client_user_id, planId: (await createPlan(tx, req.user.id, l.id, l.client_user_id, body)).id });
        await tx.updateTable("coach_library_meal_plans").set((eb) => ({ times_assigned: eb("times_assigned", "+", links.length) })).where("id", "=", lib.id).execute();
        await audit(tx, req.auditCtx, { action: "coach.meal_library_assigned", entityType: "coach_library_meal_plan", entityId: lib.id, after: { clients: out.length } });
        return out;
      });
      return { assigned };
    },
  );

  // ============================================================ member side
  const myActivePlan = (userId: string) =>
    db
      .selectFrom("coach_meal_plans as p")
      .innerJoin("coach_clients as l", "l.id", "p.coach_client_id")
      .leftJoin("coach_profiles as cp", "cp.user_id", "p.coach_user_id")
      .selectAll("p")
      .select("cp.display_name as coach_name")
      .where("p.client_user_id", "=", userId)
      .where("p.is_active", "=", true)
      .where("l.status", "in", ["active", "paused"])
      .executeTakeFirst();

  app.get(
    "/me/meal-plan",
    {
      schema: {
        tags: ["my nutrition"],
        summary: "The meal plan my coach gave me, what I ticked today, and my last 7 days",
        response: { 200: z.object({ plan: MealPlanOut.nullable(), today: z.string(), eatenToday: z.array(z.number()), adherence: AdherenceOut.nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const today = localDate();
      const p = await myActivePlan(req.user.id);
      if (!p) return { plan: null, today, eatenToday: [], adherence: null };
      const checks = await db.selectFrom("meal_plan_checks").select("meal_index").where("plan_id", "=", p.id).where("on_date", "=", today).orderBy("meal_index").execute();
      return { plan: toPlan(p), today, eatenToday: checks.map((c) => c.meal_index), adherence: await adherence(db, p, 7) };
    },
  );

  app.put(
    "/me/meal-plan/checks/:date",
    {
      schema: {
        tags: ["my nutrition"],
        summary: "Tick or untick a meal for a day (today or the 6 days before)",
        params: z.object({ date: DateStr }),
        body: z.object({ mealIndex: z.number().int().min(0).max(11), eaten: z.boolean() }),
        response: { 200: z.object({ eaten: z.array(z.number()) }), ...errorResponses },
      },
    },
    async (req) => {
      const today = localDate();
      const d = req.params.date;
      if (d > today || d < addDays(today, -6)) throw badRequest("You can tick meals for today and the 6 days before");
      const p = await myActivePlan(req.user.id);
      if (!p) throw notFound("Meal plan");
      if (req.body.mealIndex >= (p.meals as unknown[]).length) throw badRequest("No such meal");
      if (req.body.eaten) {
        await db.insertInto("meal_plan_checks").values({ plan_id: p.id, on_date: d, meal_index: req.body.mealIndex }).onConflict((oc) => oc.doNothing()).execute();
      } else {
        await db.deleteFrom("meal_plan_checks").where("plan_id", "=", p.id).where("on_date", "=", d).where("meal_index", "=", req.body.mealIndex).execute();
      }
      const checks = await db.selectFrom("meal_plan_checks").select("meal_index").where("plan_id", "=", p.id).where("on_date", "=", d).orderBy("meal_index").execute();
      return { eaten: checks.map((c) => c.meal_index) };
    },
  );
};
