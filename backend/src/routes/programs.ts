import { z } from "zod";
import type { Transaction } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { DB } from "../db/types.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { Uuid, errorResponses } from "./schemas.js";
import { visibleExercises } from "./exercises.js";

const ProgramExerciseIn = z
  .object({
    exerciseId: Uuid,
    sets: z.number().int().min(1).max(20),
    repsMin: z.number().int().min(1).max(100),
    repsMax: z.number().int().min(1).max(100),
    weightKg: z.number().min(0).max(1000).nullable().default(null),
    restSeconds: z.number().int().min(0).max(900).nullable().default(null),
    notes: z.string().max(300).default(""),
  })
  .refine((e) => e.repsMax >= e.repsMin, { message: "repsMax must be ≥ repsMin" });

export const ProgramIn = z.object({
  titleEn: z.string().trim().min(2).max(80),
  titleAr: z.string().trim().min(2).max(80),
  level: z.enum(["beginner", "intermediate", "advanced"]).nullable().default(null),
  goal: z.enum(["lose_fat", "build_muscle", "tone", "maintain"]).nullable().default(null),
  days: z
    .array(z.object({ titleEn: z.string().trim().min(1).max(60), titleAr: z.string().trim().min(1).max(60), exercises: z.array(ProgramExerciseIn).min(1).max(20) }))
    .min(1)
    .max(14),
});

export const ProgramOut = z.object({
  id: z.string(),
  source: z.string(),
  titleEn: z.string(),
  titleAr: z.string(),
  level: z.string().nullable(),
  goal: z.string().nullable(),
  isActive: z.boolean(),
  version: z.number(),
  createdBy: z.string().nullable(),
  updatedAt: z.date(),
  days: z.array(
    z.object({
      id: z.string(),
      index: z.number(),
      titleEn: z.string(),
      titleAr: z.string(),
      exercises: z.array(
        z.object({
          exerciseId: z.string(), slug: z.string(), nameEn: z.string(), nameAr: z.string(), trackedMovement: z.string().nullable(),
          sets: z.number(), repsMin: z.number(), repsMax: z.number(), weightKg: z.number().nullable(), restSeconds: z.number().nullable(), notes: z.string(),
        }),
      ),
    }),
  ),
});
const ProgramSummary = ProgramOut.omit({ days: true }).extend({ dayCount: z.number() });

export async function loadProgram(db: Db | Transaction<DB>, id: string) {
  const p = await db.selectFrom("workout_programs").selectAll().where("id", "=", id).executeTakeFirst();
  if (!p) return null;
  const days = await db.selectFrom("workout_days").selectAll().where("program_id", "=", id).orderBy("day_index").execute();
  const items = days.length
    ? await db
        .selectFrom("workout_exercises as we")
        .innerJoin("exercises as e", "e.id", "we.exercise_id")
        .select(["we.day_id", "we.position", "we.target_sets", "we.target_reps_min", "we.target_reps_max", "we.target_weight_kg", "we.rest_seconds", "we.notes", "e.id", "e.slug", "e.name_en", "e.name_ar", "e.tracked_movement"])
        .where("we.day_id", "in", days.map((d) => d.id))
        .orderBy("we.position")
        .execute()
    : [];
  return {
    id: p.id, source: p.source, titleEn: p.title_en, titleAr: p.title_ar, level: p.level, goal: p.goal, isActive: p.is_active,
    version: p.version, createdBy: p.created_by, updatedAt: p.updated_at, ownerUserId: p.owner_user_id,
    days: days.map((d) => ({
      id: d.id, index: d.day_index, titleEn: d.title_en, titleAr: d.title_ar,
      exercises: items.filter((i) => i.day_id === d.id).map((i) => ({
        exerciseId: i.id, slug: i.slug, nameEn: i.name_en, nameAr: i.name_ar, trackedMovement: i.tracked_movement, sets: i.target_sets,
        repsMin: i.target_reps_min, repsMax: i.target_reps_max, weightKg: i.target_weight_kg === null ? null : Number(i.target_weight_kg),
        restSeconds: i.rest_seconds, notes: i.notes,
      })),
    })),
  };
}

/** Replaces a program's days and exercises inside the caller's transaction. */
export async function writeProgramDays(tx: Transaction<DB>, db: Db, programId: string, userId: string, days: z.infer<typeof ProgramIn>["days"]) {
  const ids = [...new Set(days.flatMap((d) => d.exercises.map((e) => e.exerciseId)))];
  const found = await visibleExercises(db, userId).select("id").where("id", "in", ids).execute();
  if (found.length !== ids.length) throw badRequest("Unknown exercise in program");
  await tx.deleteFrom("workout_days").where("program_id", "=", programId).execute();
  for (const [i, d] of days.entries()) {
    const day = await tx.insertInto("workout_days").values({ program_id: programId, day_index: i, title_en: d.titleEn, title_ar: d.titleAr }).returning("id").executeTakeFirstOrThrow();
    await tx
      .insertInto("workout_exercises")
      .values(d.exercises.map((e, pos) => ({
        day_id: day.id, exercise_id: e.exerciseId, position: pos, target_sets: e.sets, target_reps_min: e.repsMin, target_reps_max: e.repsMax,
        target_weight_kg: e.weightKg, rest_seconds: e.restSeconds, notes: e.notes,
      })))
      .execute();
  }
}

export const strip = <T extends { ownerUserId?: unknown }>(p: T) => {
  const { ownerUserId: _o, ...rest } = p;
  return rest;
};

export const programRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const mine = async (userId: string, id: string) => {
    const p = await loadProgram(db, id);
    if (!p || p.ownerUserId !== userId) throw notFound("Program");
    return p;
  };

  app.get(
    "/program-templates",
    { schema: { tags: ["programs"], summary: "Ready-made splits", response: { 200: z.object({ items: z.array(ProgramOut) }) } } },
    async () => {
      const ids = await db.selectFrom("workout_programs").select("id").where("source", "=", "template").orderBy("title_en").execute();
      return { items: (await Promise.all(ids.map((i) => loadProgram(db, i.id)))).filter((p) => p !== null).map(strip) };
    },
  );

  app.get(
    "/me/programs",
    { schema: { tags: ["programs"], response: { 200: z.object({ items: z.array(ProgramSummary) }) } } },
    async (req) => {
      const rows = await db
        .selectFrom("workout_programs as p")
        .leftJoin("workout_days as d", "d.program_id", "p.id")
        .select(["p.id", "p.source", "p.title_en", "p.title_ar", "p.level", "p.goal", "p.is_active", "p.version", "p.created_by", "p.updated_at"])
        .select((eb) => eb.fn.count<string>("d.id").as("day_count"))
        .where("p.owner_user_id", "=", req.user.id)
        .groupBy("p.id")
        .orderBy("p.is_active", "desc")
        .orderBy("p.updated_at", "desc")
        .execute();
      return {
        items: rows.map((p) => ({
          id: p.id, source: p.source, titleEn: p.title_en, titleAr: p.title_ar, level: p.level, goal: p.goal, isActive: p.is_active,
          version: p.version, createdBy: p.created_by, updatedAt: p.updated_at, dayCount: Number(p.day_count),
        })),
      };
    },
  );

  app.get(
    "/me/programs/:id",
    { schema: { tags: ["programs"], params: z.object({ id: Uuid }), response: { 200: ProgramOut, ...errorResponses } } },
    async (req) => strip(await mine(req.user.id, req.params.id)),
  );

  app.post(
    "/me/programs",
    { schema: { tags: ["programs"], summary: "Create your own program", body: ProgramIn, response: { 201: ProgramOut, ...errorResponses } } },
    async (req, reply) => {
      const b = req.body;
      const id = await db.transaction().execute(async (tx) => {
        const p = await tx
          .insertInto("workout_programs")
          .values({ owner_user_id: req.user.id, created_by: req.user.id, source: "self", title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, template_id: null })
          .returning("id")
          .executeTakeFirstOrThrow();
        await writeProgramDays(tx, db, p.id, req.user.id, b.days);
        return p.id;
      });
      return reply.code(201).send(strip((await loadProgram(db, id))!));
    },
  );

  app.post(
    "/program-templates/:id/copy",
    {
      schema: {
        tags: ["programs"],
        summary: "Start a ready-made split (copies it to your programs and makes it active)",
        params: z.object({ id: Uuid }),
        response: { 201: ProgramOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const t = await loadProgram(db, req.params.id);
      if (!t || t.source !== "template") throw notFound("Template");
      const id = await db.transaction().execute(async (tx) => {
        await tx.updateTable("workout_programs").set({ is_active: false }).where("owner_user_id", "=", req.user.id).where("is_active", "=", true).execute();
        const p = await tx
          .insertInto("workout_programs")
          .values({ owner_user_id: req.user.id, created_by: req.user.id, source: "self", template_id: t.id, title_en: t.titleEn, title_ar: t.titleAr, level: t.level as "beginner" | null, goal: null, is_active: true })
          .returning("id")
          .executeTakeFirstOrThrow();
        await writeProgramDays(tx, db, p.id, req.user.id, t.days.map((d) => ({
          titleEn: d.titleEn, titleAr: d.titleAr,
          exercises: d.exercises.map((e) => ({ exerciseId: e.exerciseId, sets: e.sets, repsMin: e.repsMin, repsMax: e.repsMax, weightKg: e.weightKg, restSeconds: e.restSeconds, notes: e.notes })),
        })));
        return p.id;
      });
      return reply.code(201).send(strip((await loadProgram(db, id))!));
    },
  );

  app.put(
    "/me/programs/:id",
    { schema: { tags: ["programs"], summary: "Replace a program (bumps its version)", params: z.object({ id: Uuid }), body: ProgramIn, response: { 200: ProgramOut, ...errorResponses } } },
    async (req) => {
      const p = await mine(req.user.id, req.params.id);
      if (p.source === "coach") throw forbidden("Your coach manages this program. Ask them to change it.");
      const b = req.body;
      await db.transaction().execute(async (tx) => {
        await tx
          .updateTable("workout_programs")
          .set((eb) => ({ title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, version: eb("version", "+", 1) }))
          .where("id", "=", req.params.id)
          .execute();
        await writeProgramDays(tx, db, req.params.id, req.user.id, b.days);
      });
      return strip((await loadProgram(db, req.params.id))!);
    },
  );

  app.post(
    "/me/programs/:id/activate",
    { schema: { tags: ["programs"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await mine(req.user.id, req.params.id);
      await db.transaction().execute(async (tx) => {
        await tx.updateTable("workout_programs").set({ is_active: false }).where("owner_user_id", "=", req.user.id).where("is_active", "=", true).execute();
        await tx.updateTable("workout_programs").set({ is_active: true }).where("id", "=", req.params.id).execute();
      });
      return reply.code(204).send(null);
    },
  );

  app.delete(
    "/me/programs/:id",
    { schema: { tags: ["programs"], summary: "Delete a program (logged workouts stay)", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const p = await mine(req.user.id, req.params.id);
      if (p.source === "coach") throw forbidden("Your coach manages this program. End the coaching to remove it.");
      await db.deleteFrom("workout_programs").where("id", "=", req.params.id).execute();
      return reply.code(204).send(null);
    },
  );
};
