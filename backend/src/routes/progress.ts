import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { badRequest, notFound } from "../lib/errors.js";
import { Uuid, errorResponses } from "./schemas.js";
import { visibleExercises } from "./exercises.js";

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const MeasurementIn = z
  .object({
    weightKg: z.number().min(25).max(350).nullable().default(null),
    bodyFatPct: z.number().min(2).max(70).nullable().default(null),
    waistCm: z.number().min(30).max(250).nullable().default(null),
    chestCm: z.number().min(30).max(250).nullable().default(null),
    hipsCm: z.number().min(30).max(250).nullable().default(null),
    armCm: z.number().min(10).max(100).nullable().default(null),
    thighCm: z.number().min(20).max(150).nullable().default(null),
    notes: z.string().max(500).default(""),
  })
  .refine((m) => Object.entries(m).some(([k, v]) => k !== "notes" && v !== null), { message: "Give at least one measurement" });
const MeasurementOut = z.object({
  date: z.string(), weightKg: z.number().nullable(), bodyFatPct: z.number().nullable(), waistCm: z.number().nullable(), chestCm: z.number().nullable(),
  hipsCm: z.number().nullable(), armCm: z.number().nullable(), thighCm: z.number().nullable(), notes: z.string(),
});

const n = (v: string | null) => (v === null ? null : Number(v));
const toMeasurement = (m: {
  measured_on: string; weight_kg: string | null; body_fat_pct: string | null; waist_cm: string | null; chest_cm: string | null; hips_cm: string | null;
  arm_cm: string | null; thigh_cm: string | null; notes: string;
}) => ({
  date: m.measured_on, weightKg: n(m.weight_kg), bodyFatPct: n(m.body_fat_pct), waistCm: n(m.waist_cm), chestCm: n(m.chest_cm), hipsCm: n(m.hips_cm),
  armCm: n(m.arm_cm), thighCm: n(m.thigh_cm), notes: m.notes,
});

export const progressRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  app.get(
    "/me/personal-records",
    {
      schema: {
        tags: ["progress"],
        summary: "My current best per exercise",
        response: {
          200: z.object({
            items: z.array(z.object({ exerciseId: z.string(), nameEn: z.string(), nameAr: z.string(), kind: z.string(), value: z.number(), achievedAt: z.date() })),
          }),
        },
      },
    },
    async (req) => {
      const rows = await db
        .selectFrom("current_personal_records as pr")
        .innerJoin("exercises as e", "e.id", "pr.exercise_id")
        .select(["pr.exercise_id", "pr.kind", "pr.value", "pr.achieved_at", "e.name_en", "e.name_ar"])
        .where("pr.user_id", "=", req.user.id)
        .orderBy("pr.achieved_at", "desc")
        .execute();
      return { items: rows.map((r) => ({ exerciseId: r.exercise_id, nameEn: r.name_en, nameAr: r.name_ar, kind: r.kind, value: Number(r.value), achievedAt: r.achieved_at })) };
    },
  );

  app.get(
    "/me/progress/exercises/:exerciseId",
    {
      schema: {
        tags: ["progress"],
        summary: "Per-workout history of one exercise (best estimated 1RM, top weight, volume)",
        params: z.object({ exerciseId: Uuid }),
        querystring: z.object({ weeks: z.coerce.number().int().min(1).max(104).default(26) }),
        response: {
          200: z.object({
            points: z.array(z.object({ date: z.date(), topWeightKg: z.number().nullable(), estimated1rm: z.number().nullable(), volumeKg: z.number(), maxReps: z.number() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const ex = await visibleExercises(db, req.user.id).select("id").where("id", "=", req.params.exerciseId).executeTakeFirst();
      if (!ex) throw notFound("Exercise");
      const rows = await sql<{ date: Date; top: string | null; e1rm: string | null; volume: string; max_reps: number }>`
        select s.started_at as date,
               max(w.weight_kg) as top,
               max(case when w.reps between 1 and 12 and w.weight_kg > 0
                        then case when w.reps = 1 then w.weight_kg else w.weight_kg * (1 + w.reps / 30.0) end end) as e1rm,
               coalesce(sum(w.reps * w.weight_kg), 0) as volume,
               coalesce(max(w.reps), 0) as max_reps
        from workout_sessions s join workout_sets w on w.session_id = s.id
        where s.user_id = ${req.user.id} and w.exercise_id = ${req.params.exerciseId} and not w.is_warmup
          and s.started_at >= now() - make_interval(weeks => ${req.query.weeks})
        group by s.id, s.started_at order by s.started_at`.execute(db);
      return {
        points: rows.rows.map((r) => ({
          date: r.date, topWeightKg: n(r.top), estimated1rm: r.e1rm === null ? null : Math.round(Number(r.e1rm) * 10) / 10,
          volumeKg: Math.round(Number(r.volume)), maxReps: Number(r.max_reps),
        })),
      };
    },
  );

  app.get(
    "/me/progress/summary",
    {
      schema: {
        tags: ["progress"],
        summary: "Weekly workouts and volume (real data only)",
        querystring: z.object({ weeks: z.coerce.number().int().min(1).max(52).default(8), tz: z.string().max(60).default("Africa/Cairo") }),
        response: {
          200: z.object({
            weeks: z.array(z.object({ weekStart: z.string(), workouts: z.number(), volumeKg: z.number(), minutes: z.number() })),
            totals: z.object({ workouts: z.number(), volumeKg: z.number(), currentStreakWeeks: z.number() }),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { weeks, tz } = req.query;
      const valid = await sql<{ ok: boolean }>`select exists(select 1 from pg_timezone_names where name = ${tz}) as ok`.execute(db);
      const zone = valid.rows[0]?.ok ? tz : "Africa/Cairo";
      const rows = await sql<{ week_start: string; workouts: string; volume: string; minutes: string }>`
        with weeks as (
          select generate_series(date_trunc('week', (now() at time zone ${zone}))::date - (${weeks - 1} * 7),
                                 date_trunc('week', (now() at time zone ${zone}))::date, interval '7 days')::date as week_start
        ), s as (
          select ws.id, date_trunc('week', ws.started_at at time zone ${zone})::date as week_start,
                 coalesce(extract(epoch from (ws.ended_at - ws.started_at)) / 60, 0) as minutes,
                 (select coalesce(sum(w.reps * w.weight_kg), 0) from workout_sets w where w.session_id = ws.id and not w.is_warmup) as volume
          from workout_sessions ws
          where ws.user_id = ${req.user.id} and ws.started_at >= now() - make_interval(weeks => ${weeks + 1})
        )
        select to_char(weeks.week_start, 'YYYY-MM-DD') as week_start, count(s.id) as workouts,
               coalesce(sum(s.volume), 0) as volume, coalesce(sum(s.minutes), 0) as minutes
        from weeks left join s on s.week_start = weeks.week_start
        group by weeks.week_start order by weeks.week_start`.execute(db);
      const list = rows.rows.map((r) => ({ weekStart: r.week_start, workouts: Number(r.workouts), volumeKg: Math.round(Number(r.volume)), minutes: Math.round(Number(r.minutes)) }));
      let streak = 0;
      for (let i = list.length - 1; i >= 0; i--) {
        if (list[i]!.workouts > 0) streak++;
        else if (i === list.length - 1) continue; // the current week may not have started yet
        else break;
      }
      return {
        weeks: list,
        totals: { workouts: list.reduce((a, w) => a + w.workouts, 0), volumeKg: list.reduce((a, w) => a + w.volumeKg, 0), currentStreakWeeks: streak },
      };
    },
  );

  // ------------------------------------------------------------ measurements
  app.get(
    "/me/measurements",
    {
      schema: {
        tags: ["progress"],
        querystring: z.object({ from: DateStr.optional(), to: DateStr.optional() }),
        response: { 200: z.object({ items: z.array(MeasurementOut) }) },
      },
    },
    async (req) => {
      let q = db.selectFrom("measurements").selectAll().where("user_id", "=", req.user.id);
      if (req.query.from) q = q.where("measured_on", ">=", req.query.from);
      if (req.query.to) q = q.where("measured_on", "<=", req.query.to);
      return { items: (await q.orderBy("measured_on", "desc").limit(1000).execute()).map(toMeasurement) };
    },
  );

  app.put(
    "/me/measurements/:date",
    {
      schema: {
        tags: ["progress"],
        summary: "Save measurements for a day (replaces that day's entry)",
        params: z.object({ date: DateStr }),
        body: MeasurementIn,
        response: { 200: MeasurementOut, ...errorResponses },
      },
    },
    async (req) => {
      const d = new Date(`${req.params.date}T00:00:00Z`);
      if (Number.isNaN(d.getTime()) || d.getTime() > Date.now() + 86_400_000) throw badRequest("Invalid or future date");
      const b = req.body;
      const values = {
        weight_kg: b.weightKg, body_fat_pct: b.bodyFatPct, waist_cm: b.waistCm, chest_cm: b.chestCm, hips_cm: b.hipsCm, arm_cm: b.armCm, thigh_cm: b.thighCm, notes: b.notes,
      };
      const row = await db
        .insertInto("measurements")
        .values({ user_id: req.user.id, measured_on: req.params.date, ...values })
        .onConflict((oc) => oc.columns(["user_id", "measured_on"]).doUpdateSet(values))
        .returningAll()
        .executeTakeFirstOrThrow();
      return toMeasurement(row);
    },
  );

  app.delete(
    "/me/measurements/:date",
    { schema: { tags: ["progress"], params: z.object({ date: DateStr }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const r = await db.deleteFrom("measurements").where("user_id", "=", req.user.id).where("measured_on", "=", req.params.date).executeTakeFirst();
      if (!r.numDeletedRows) throw notFound("Measurement");
      return reply.code(204).send(null);
    },
  );
};
