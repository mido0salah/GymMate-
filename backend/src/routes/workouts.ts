import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { badRequest, notFound } from "../lib/errors.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { newRecords } from "../lib/records.js";
import { Uuid, errorResponses } from "./schemas.js";
import { visibleExercises } from "./exercises.js";

const SetIn = z.object({
  exerciseId: Uuid,
  setIndex: z.number().int().min(0).max(99),
  reps: z.number().int().min(0).max(500).nullable().default(null),
  weightKg: z.number().min(0).max(1000).nullable().default(null),
  durationS: z.number().int().min(0).max(36000).nullable().default(null),
  rpe: z.number().min(1).max(10).nullable().default(null),
  isWarmup: z.boolean().default(false),
  completedAt: z.coerce.date().nullable().default(null),
  ai: z
    .object({
      reps: z.number().int().min(0).max(500),
      badReps: z.number().int().min(0).max(500),
      formScore: z.number().int().min(0).max(100).nullable(),
      confidence: z.number().min(0).max(1),
      model: z.string().max(40),
    })
    .nullable()
    .default(null),
}).refine((s) => s.reps !== null || s.durationS !== null, { message: "A set needs reps or a duration" });

const SessionIn = z
  .object({
    programId: Uuid.nullable().default(null),
    dayId: Uuid.nullable().default(null),
    gymId: Uuid.nullable().default(null),
    startedAt: z.coerce.date(),
    endedAt: z.coerce.date().nullable().default(null),
    perceivedEffort: z.number().int().min(1).max(10).nullable().default(null),
    notes: z.string().max(2000).default(""),
    sets: z.array(SetIn).max(300),
  })
  .refine((s) => !s.endedAt || s.endedAt >= s.startedAt, { message: "endedAt is before startedAt" })
  .refine((s) => new Set(s.sets.map((x) => `${x.exerciseId}|${x.setIndex}`)).size === s.sets.length, { message: "Duplicate set (exercise + setIndex)" });

const SetOut = z.object({
  exerciseId: z.string(), setIndex: z.number(), reps: z.number().nullable(), weightKg: z.number().nullable(), durationS: z.number().nullable(),
  rpe: z.number().nullable(), isWarmup: z.boolean(), completedAt: z.date().nullable(),
  ai: z.object({ reps: z.number(), badReps: z.number(), formScore: z.number().nullable(), confidence: z.number(), model: z.string() }).nullable(),
});
const SessionOut = z.object({
  id: z.string(), clientId: z.string(), programId: z.string().nullable(), dayId: z.string().nullable(), gymId: z.string().nullable(),
  startedAt: z.date(), endedAt: z.date().nullable(), perceivedEffort: z.number().nullable(), notes: z.string(), sets: z.array(SetOut),
});
const SessionSummary = SessionOut.omit({ sets: true }).extend({ setCount: z.number(), volumeKg: z.number() });
const RecordOut = z.object({ exerciseId: z.string(), kind: z.string(), value: z.number(), previous: z.number().nullable() });

const num = (v: string | null) => (v === null ? null : Number(v));

export const workoutRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {

  const loadSession = async (userId: string, where: { id?: string; clientId?: string }) => {
    let q = db.selectFrom("workout_sessions").selectAll().where("user_id", "=", userId);
    if (where.id) q = q.where("id", "=", where.id);
    if (where.clientId) q = q.where("client_id", "=", where.clientId);
    const s = await q.executeTakeFirst();
    if (!s) return null;
    const sets = await db.selectFrom("workout_sets").selectAll().where("session_id", "=", s.id).orderBy("exercise_id").orderBy("set_index").execute();
    return {
      id: s.id, clientId: s.client_id, programId: s.program_id, dayId: s.day_id, gymId: s.gym_id, startedAt: s.started_at, endedAt: s.ended_at,
      perceivedEffort: s.perceived_effort, notes: s.notes,
      sets: sets.map((x) => ({
        exerciseId: x.exercise_id, setIndex: x.set_index, reps: x.reps, weightKg: num(x.weight_kg), durationS: x.duration_s, rpe: num(x.rpe),
        isWarmup: x.is_warmup, completedAt: x.completed_at,
        ai: x.ai_reps === null ? null : { reps: x.ai_reps, badReps: x.ai_bad_reps ?? 0, formScore: x.ai_form_score, confidence: Number(x.ai_confidence ?? 0), model: x.ai_model ?? "" },
      })),
    };
  };

  app.put(
    "/workouts/:clientId",
    {
      schema: {
        tags: ["workouts"],
        summary: "Save a workout (idempotent sync)",
        description:
          "The phone generates `clientId` when the workout starts and can send the whole session as often as it likes (e.g. after reconnecting). " +
          "The latest copy replaces the earlier one; it's never duplicated. Returns new personal records.",
        params: z.object({ clientId: Uuid }),
        body: SessionIn,
        response: { 200: z.object({ session: SessionOut, newRecords: z.array(RecordOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const b = req.body;
      const userId = req.subject.userId;
      const exerciseIds = [...new Set(b.sets.map((s) => s.exerciseId))];
      if (exerciseIds.length) {
        const found = await visibleExercises(db, userId).select("id").where("id", "in", exerciseIds).execute();
        if (found.length !== exerciseIds.length) throw badRequest("Unknown exercise in workout");
      }
      if (b.programId) {
        const p = await db.selectFrom("workout_programs").select("owner_user_id").where("id", "=", b.programId).executeTakeFirst();
        if (!p || p.owner_user_id !== userId) throw badRequest("Unknown program");
      }
      if (b.dayId) {
        const d = await db.selectFrom("workout_days").select("program_id").where("id", "=", b.dayId).executeTakeFirst();
        if (!d || d.program_id !== b.programId) throw badRequest("dayId must belong to programId");
      }
      // Phase 4 widens this to gyms where the user holds an active membership.
      if (b.gymId && !req.authz.gymIds().includes(b.gymId)) throw badRequest("Unknown gym");

      const records = await db.transaction().execute(async (tx) => {
        const session = await tx
          .insertInto("workout_sessions")
          .values({
            user_id: userId, client_id: req.params.clientId, program_id: b.programId, day_id: b.dayId, gym_id: b.gymId,
            started_at: b.startedAt, ended_at: b.endedAt, perceived_effort: b.perceivedEffort, notes: b.notes,
          })
          .onConflict((oc) =>
            oc.columns(["user_id", "client_id"]).doUpdateSet({
              program_id: b.programId, day_id: b.dayId, gym_id: b.gymId, started_at: b.startedAt, ended_at: b.endedAt,
              perceived_effort: b.perceivedEffort, notes: b.notes,
            }),
          )
          .returning("id")
          .executeTakeFirstOrThrow();

        // Serialise PR computation per user so two devices can't race.
        await sql`select pg_advisory_xact_lock(hashtext(${userId}))`.execute(tx);
        await tx.deleteFrom("workout_sets").where("session_id", "=", session.id).execute();
        await tx.deleteFrom("personal_records").where("session_id", "=", session.id).execute();
        if (!b.sets.length) return [];
        await tx
          .insertInto("workout_sets")
          .values(b.sets.map((s) => ({
            session_id: session.id, exercise_id: s.exerciseId, set_index: s.setIndex, reps: s.reps, weight_kg: s.weightKg, duration_s: s.durationS,
            rpe: s.rpe, is_warmup: s.isWarmup, completed_at: s.completedAt, ai_reps: s.ai?.reps ?? null, ai_bad_reps: s.ai?.badReps ?? null,
            ai_form_score: s.ai?.formScore ?? null, ai_confidence: s.ai?.confidence ?? null, ai_model: s.ai?.model ?? null,
          })))
          .execute();

        const prev = await tx
          .selectFrom("personal_records")
          .select(["exercise_id", "kind"])
          .select((eb) => eb.fn.max("value").as("best"))
          .where("user_id", "=", userId)
          .where("exercise_id", "in", exerciseIds)
          .groupBy(["exercise_id", "kind"])
          .execute();
        const previous = new Map(prev.map((p) => [`${p.exercise_id}|${p.kind}`, Number(p.best)]));
        const found = newRecords(b.sets.map((s) => ({ exerciseId: s.exerciseId, reps: s.reps, weightKg: s.weightKg, isWarmup: s.isWarmup })), previous);
        if (found.length) {
          await tx
            .insertInto("personal_records")
            .values(found.map((r) => ({ user_id: userId, exercise_id: r.exerciseId, kind: r.kind, value: r.value, session_id: session.id, achieved_at: b.endedAt ?? b.startedAt })))
            .execute();
        }
        return found;
      });

      return { session: (await loadSession(userId, { clientId: req.params.clientId }))!, newRecords: records };
    },
  );

  app.get(
    "/workouts",
    {
      schema: {
        tags: ["workouts"],
        summary: "My workout history, newest first",
        querystring: PageQuery,
        response: { 200: z.object({ items: z.array(SessionSummary), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const { limit, cursor } = req.query;
      const c = decodeCursor(cursor);
      let q = db
        .selectFrom("workout_sessions as s")
        .leftJoin("workout_sets as w", (j) => j.onRef("w.session_id", "=", "s.id").on("w.is_warmup", "=", false))
        .selectAll("s")
        .select((eb) => [eb.fn.count<string>("w.id").as("set_count"), sql<string>`coalesce(sum(w.reps * w.weight_kg), 0)`.as("volume")])
        .where("s.user_id", "=", req.subject.userId)
        .groupBy("s.id");
      // Cursor over (started_at, id) using the generic created_at/id cursor shape.
      if (c) q = q.where((eb) => eb.or([eb("s.started_at", "<", new Date(c.createdAt)), eb.and([eb("s.started_at", "=", new Date(c.createdAt)), eb("s.id", "<", c.id)])]));
      const rows = await q.orderBy("s.started_at", "desc").orderBy("s.id", "desc").limit(limit + 1).execute();
      const p = page(rows.map((r) => ({ ...r, created_at: r.started_at })), limit);
      return {
        items: p.items.map((s) => ({
          id: s.id, clientId: s.client_id, programId: s.program_id, dayId: s.day_id, gymId: s.gym_id, startedAt: s.started_at, endedAt: s.ended_at,
          perceivedEffort: s.perceived_effort, notes: s.notes, setCount: Number(s.set_count), volumeKg: Math.round(Number(s.volume)),
        })),
        nextCursor: p.nextCursor,
      };
    },
  );

  app.get(
    "/workouts/last-sets",
    {
      schema: {
        tags: ["workouts"],
        summary: "The working sets of the last workout that had each exercise (for 'last time' and the next weight)",
        querystring: z.object({ exerciseIds: z.string().transform((v) => [...new Set(v.split(",").filter(Boolean))]).pipe(z.array(Uuid).min(1).max(30)) }),
        response: {
          200: z.object({
            items: z.array(z.object({ exerciseId: z.string(), date: z.date(), sets: z.array(z.object({ reps: z.number().nullable(), weightKg: z.number().nullable() })) })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const ids = req.query.exerciseIds;
      const last = await db
        .selectFrom("workout_sets as w")
        .innerJoin("workout_sessions as s", "s.id", "w.session_id")
        .select(["w.exercise_id", "w.session_id", "s.started_at"])
        .distinctOn("w.exercise_id")
        .where("s.user_id", "=", req.subject.userId)
        .where("w.exercise_id", "in", ids)
        .where("w.is_warmup", "=", false)
        .orderBy("w.exercise_id")
        .orderBy("s.started_at", "desc")
        .execute();
      if (!last.length) return { items: [] };
      const sets = await db
        .selectFrom("workout_sets")
        .select(["exercise_id", "session_id", "reps", "weight_kg"])
        .where((eb) => eb.or(last.map((l) => eb.and([eb("exercise_id", "=", l.exercise_id), eb("session_id", "=", l.session_id)]))))
        .where("is_warmup", "=", false)
        .orderBy("set_index")
        .execute();
      return {
        items: last.map((l) => ({
          exerciseId: l.exercise_id,
          date: l.started_at,
          sets: sets.filter((x) => x.exercise_id === l.exercise_id && x.session_id === l.session_id).map((x) => ({ reps: x.reps, weightKg: x.weight_kg === null ? null : Number(x.weight_kg) })),
        })),
      };
    },
  );

  app.get(
    "/workouts/:id",
    { schema: { tags: ["workouts"], params: z.object({ id: Uuid }), response: { 200: SessionOut, ...errorResponses } } },
    async (req) => {
      const s = await loadSession(req.subject.userId, { id: req.params.id });
      if (!s) throw notFound("Workout");
      return s;
    },
  );

  app.delete(
    "/workouts/:id",
    { schema: { tags: ["workouts"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const r = await db.deleteFrom("workout_sessions").where("id", "=", req.params.id).where("user_id", "=", req.subject.userId).executeTakeFirst();
      if (!r.numDeletedRows) throw notFound("Workout");
      return reply.code(204).send(null);
    },
  );
};
