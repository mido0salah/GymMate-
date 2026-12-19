import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { addDays, localDate } from "../services/memberships.js";
import { errorResponses } from "./schemas.js";

// A progress report for a period: training, records, body weight and food.
// Mounted under /me and /coach/clients/:clientId, so a coach can send it to a
// client (and the client sees the same numbers).

const r1 = (n: number) => Math.round(n * 10) / 10;

export const ReportOut = z.object({
  from: z.string(), to: z.string(), days: z.number(),
  workouts: z.number(), minutes: z.number(), volumeKg: z.number(), workoutsPerWeek: z.number(),
  records: z.array(z.object({ exerciseId: z.string(), nameEn: z.string(), nameAr: z.string(), kind: z.string(), value: z.number() })),
  weight: z.object({ start: z.number().nullable(), end: z.number().nullable(), change: z.number().nullable() }),
  food: z.object({ loggedDays: z.number(), avgCalories: z.number().nullable(), avgProteinG: z.number().nullable(), avgWaterMl: z.number().nullable() }),
});

export const reportRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.get(
    "/report",
    {
      schema: {
        tags: ["progress"], summary: "Progress report for the last N days (training, records, weight, food)",
        querystring: z.object({ days: z.coerce.number().int().min(7).max(180).default(30) }), response: { 200: ReportOut, ...errorResponses },
      },
    },
    async (req) => {
      const uid = req.subject.userId;
      const days = req.query.days;
      const to = localDate();
      const from = addDays(to, -(days - 1));
      const start = sql`(${from}::date::timestamp at time zone 'Africa/Cairo')`;
      const end = sql`((${to}::date + 1)::timestamp at time zone 'Africa/Cairo')`;

      const t = await sql<{ n: string; minutes: string | null; volume: string | null }>`
        select count(*) as n,
               sum(least(extract(epoch from (s.ended_at - s.started_at)) / 60, 240)) as minutes,
               (select sum(w.reps * w.weight_kg) from workout_sets w join workout_sessions s2 on s2.id = w.session_id
                 where s2.user_id = ${uid} and not w.is_warmup and s2.started_at >= ${start} and s2.started_at < ${end}) as volume
        from workout_sessions s where s.user_id = ${uid} and s.started_at >= ${start} and s.started_at < ${end}`.execute(db);
      const tr = t.rows[0]!;

      // Best new record per exercise and kind in the period.
      const records = await sql<{ exercise_id: string; name_en: string; name_ar: string; kind: string; value: string }>`
        select distinct on (pr.exercise_id, pr.kind) pr.exercise_id, e.name_en, e.name_ar, pr.kind, pr.value
        from personal_records pr join exercises e on e.id = pr.exercise_id
        where pr.user_id = ${uid} and pr.achieved_at >= ${start} and pr.achieved_at < ${end} and pr.kind in ('max_weight', 'estimated_1rm')
        order by pr.exercise_id, pr.kind, pr.value desc`.execute(db);

      const weights = await db.selectFrom("measurements").select(["measured_on", "weight_kg"]).where("user_id", "=", uid).where("weight_kg", "is not", null)
        .where("measured_on", ">=", from).where("measured_on", "<=", to).orderBy("measured_on").execute();
      const ws = weights.at(0)?.weight_kg ?? null;
      const we = weights.at(-1)?.weight_kg ?? null;

      const food = await sql<{ d: string; kcal: string; p: string }>`
        select logged_on as d, sum(calories) as kcal, sum(protein_g) as p from food_logs
        where user_id = ${uid} and logged_on >= ${from} and logged_on <= ${to} group by logged_on`.execute(db);
      const water = await db.selectFrom("water_logs").select("ml").where("user_id", "=", uid).where("logged_on", ">=", from).where("logged_on", "<=", to).where("ml", ">", 0).execute();
      const fd = food.rows;
      const workouts = Number(tr.n);

      return {
        from, to, days, workouts, minutes: Math.round(Number(tr.minutes ?? 0)), volumeKg: Math.round(Number(tr.volume ?? 0)), workoutsPerWeek: r1((workouts * 7) / days),
        records: records.rows
          .filter((r) => r.kind === "max_weight")
          .sort((a, b) => Number(b.value) - Number(a.value))
          .slice(0, 8)
          .map((r) => ({ exerciseId: r.exercise_id, nameEn: r.name_en, nameAr: r.name_ar, kind: r.kind, value: Number(r.value) })),
        weight: { start: ws === null ? null : Number(ws), end: we === null ? null : Number(we), change: ws === null || we === null ? null : r1(Number(we) - Number(ws)) },
        food: {
          loggedDays: fd.length,
          avgCalories: fd.length ? Math.round(fd.reduce((a, x) => a + Number(x.kcal), 0) / fd.length) : null,
          avgProteinG: fd.length ? r1(fd.reduce((a, x) => a + Number(x.p), 0) / fd.length) : null,
          avgWaterMl: water.length ? Math.round(water.reduce((a, x) => a + x.ml, 0) / water.length) : null,
        },
      };
    },
  );

  app.get(
    "/muscles",
    {
      schema: {
        tags: ["progress"], summary: "Working sets per muscle in the last N days and when each was last trained (for the muscle map)",
        querystring: z.object({ days: z.coerce.number().int().min(1).max(30).default(7) }),
        response: { 200: z.object({ items: z.array(z.object({ muscle: z.string(), sets: z.number(), lastTrainedAt: z.date() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const rows = await sql<{ muscle: string; sets: string; last: Date }>`
        select e.primary_muscle as muscle, count(*) as sets, max(coalesce(w.completed_at, s.started_at)) as last
        from workout_sets w join workout_sessions s on s.id = w.session_id join exercises e on e.id = w.exercise_id
        where s.user_id = ${req.subject.userId} and not w.is_warmup and s.started_at > now() - make_interval(days => ${req.query.days})
        group by e.primary_muscle order by 2 desc`.execute(db);
      return { items: rows.rows.map((r) => ({ muscle: r.muscle, sets: Number(r.sets), lastTrainedAt: new Date(r.last) })) };
    },
  );
};
