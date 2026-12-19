import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { addDays, localDate } from "../services/memberships.js";
import { badRequest, notFound } from "../lib/errors.js";
import { Uuid, errorResponses } from "./schemas.js";

// The member's food diary and water. Mounted under /me (read and write) and
// /coach/clients/:clientId (read only), like workouts and progress.

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const MEALS = ["breakfast", "lunch", "dinner", "snack"] as const;

const EntryIn = z.object({
  clientId: Uuid,
  date: DateStr,
  meal: z.enum(MEALS),
  name: z.string().trim().min(1).max(120),
  foodId: z.string().trim().max(40).nullable().default(null),
  grams: z.number().positive().max(5000).nullable().default(null),
  calories: z.number().min(0).max(10000),
  proteinG: z.number().min(0).max(1000).default(0),
  carbsG: z.number().min(0).max(1500).default(0),
  fatG: z.number().min(0).max(1000).default(0),
  source: z.enum(["list", "ai", "manual"]).default("manual"),
});
const EntryOut = z.object({
  id: z.string(), clientId: z.string(), date: z.string(), meal: z.string(), name: z.string(), foodId: z.string().nullable(), grams: z.number().nullable(),
  calories: z.number(), proteinG: z.number(), carbsG: z.number(), fatG: z.number(), source: z.string(), createdAt: z.date(),
});
const Totals = z.object({ calories: z.number(), proteinG: z.number(), carbsG: z.number(), fatG: z.number() });
const DayOut = z.object({ date: z.string(), entries: z.array(EntryOut), totals: Totals, waterMl: z.number() });

type Row = {
  id: string; client_id: string; logged_on: string; meal: string; name: string; food_id: string | null; grams: string | null;
  calories: string; protein_g: string; carbs_g: string; fat_g: string; source: string; created_at: Date;
};
const r1 = (n: number) => Math.round(n * 10) / 10;
const toEntry = (r: Row) => ({
  id: r.id, clientId: r.client_id, date: r.logged_on, meal: r.meal, name: r.name, foodId: r.food_id, grams: r.grams === null ? null : Number(r.grams),
  calories: Number(r.calories), proteinG: Number(r.protein_g), carbsG: Number(r.carbs_g), fatG: Number(r.fat_g), source: r.source, createdAt: r.created_at,
});
const sum = (entries: ReturnType<typeof toEntry>[]) => ({
  calories: Math.round(entries.reduce((a, e) => a + e.calories, 0)),
  proteinG: r1(entries.reduce((a, e) => a + e.proteinG, 0)),
  carbsG: r1(entries.reduce((a, e) => a + e.carbsG, 0)),
  fatG: r1(entries.reduce((a, e) => a + e.fatG, 0)),
});

export const foodLogRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  /** Only the person can write their own diary; dates up to tomorrow (time zones) and a year back. */
  const checkDate = (d: string) => {
    const t = localDate();
    if (d > addDays(t, 1) || d < addDays(t, -366)) throw badRequest("That date is out of range");
  };

  const day = async (userId: string, date: string) => {
    const rows = await db.selectFrom("food_logs").selectAll().where("user_id", "=", userId).where("logged_on", "=", date).orderBy("created_at").execute();
    const water = await db.selectFrom("water_logs").select("ml").where("user_id", "=", userId).where("logged_on", "=", date).executeTakeFirst();
    const entries = rows.map(toEntry);
    return { date, entries, totals: sum(entries), waterMl: water?.ml ?? 0 };
  };

  app.get(
    "/food-log",
    { schema: { tags: ["food log"], summary: "One day of the food diary with totals and water", querystring: z.object({ date: DateStr.optional() }), response: { 200: DayOut, ...errorResponses } } },
    async (req) => day(req.subject.userId, req.query.date ?? localDate()),
  );

  app.get(
    "/food-log/summary",
    {
      schema: {
        tags: ["food log"], summary: "Daily totals for the last days (for charts and the coach)",
        querystring: z.object({ days: z.coerce.number().int().min(1).max(60).default(14) }),
        response: { 200: z.object({ items: z.array(Totals.extend({ date: z.string(), entries: z.number(), waterMl: z.number() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const to = localDate();
      const from = addDays(to, -(req.query.days - 1));
      const rows = await db.selectFrom("food_logs").select(["logged_on"])
        .select((eb) => [
          eb.fn.countAll<string>().as("n"), sql<string>`sum(calories)`.as("cal"), sql<string>`sum(protein_g)`.as("p"), sql<string>`sum(carbs_g)`.as("c"), sql<string>`sum(fat_g)`.as("f"),
        ])
        .where("user_id", "=", req.subject.userId).where("logged_on", ">=", from).where("logged_on", "<=", to).groupBy("logged_on").execute();
      const water = await db.selectFrom("water_logs").select(["logged_on", "ml"]).where("user_id", "=", req.subject.userId).where("logged_on", ">=", from).where("logged_on", "<=", to).execute();
      const w = new Map(water.map((x) => [x.logged_on, x.ml]));
      const byDay = new Map(rows.map((x) => [x.logged_on, x]));
      const items = [];
      for (let d = from; d <= to; d = addDays(d, 1)) {
        const x = byDay.get(d);
        items.push({
          date: d, entries: Number(x?.n ?? 0), calories: Math.round(Number(x?.cal ?? 0)), proteinG: r1(Number(x?.p ?? 0)), carbsG: r1(Number(x?.c ?? 0)), fatG: r1(Number(x?.f ?? 0)),
          waterMl: w.get(d) ?? 0,
        });
      }
      return { items };
    },
  );

  app.post(
    "/food-log",
    { schema: { tags: ["food log"], summary: "Add a food (idempotent on clientId)", body: EntryIn, response: { 200: EntryOut, 201: EntryOut, ...errorResponses } } },
    async (req, reply) => {
      const b = req.body;
      checkDate(b.date);
      const row = await db.insertInto("food_logs").values({
        user_id: req.subject.userId, client_id: b.clientId, logged_on: b.date, meal: b.meal, name: b.name, food_id: b.foodId, grams: b.grams,
        calories: r1(b.calories), protein_g: r1(b.proteinG), carbs_g: r1(b.carbsG), fat_g: r1(b.fatG), source: b.source,
      }).onConflict((oc) => oc.columns(["user_id", "client_id"]).doNothing()).returningAll().executeTakeFirst();
      if (!row) {
        const existing = await db.selectFrom("food_logs").selectAll().where("user_id", "=", req.subject.userId).where("client_id", "=", b.clientId).executeTakeFirstOrThrow();
        return reply.code(200).send(toEntry(existing));
      }
      return reply.code(201).send(toEntry(row));
    },
  );

  app.delete(
    "/food-log/:id",
    { schema: { tags: ["food log"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const r = await db.deleteFrom("food_logs").where("id", "=", req.params.id).where("user_id", "=", req.subject.userId).executeTakeFirst();
      if (!r.numDeletedRows) throw notFound("Entry");
      return reply.code(204).send(null);
    },
  );

  app.put(
    "/water",
    {
      schema: {
        tags: ["food log"], summary: "Set how much water I drank on a day",
        body: z.object({ date: DateStr, ml: z.number().int().min(0).max(15000) }), response: { 200: z.object({ date: z.string(), ml: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      checkDate(req.body.date);
      await db.insertInto("water_logs").values({ user_id: req.subject.userId, logged_on: req.body.date, ml: req.body.ml })
        .onConflict((oc) => oc.columns(["user_id", "logged_on"]).doUpdateSet({ ml: req.body.ml, updated_at: new Date() })).execute();
      return { date: req.body.date, ml: req.body.ml };
    },
  );
};
