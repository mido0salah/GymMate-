import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { conflict, notFound } from "../lib/errors.js";
import { Uuid, errorResponses } from "./schemas.js";

const MUSCLES = ["chest", "back", "shoulders", "biceps", "triceps", "forearms", "traps", "abs", "glutes", "quads", "hamstrings", "calves", "legs", "full_body", "cardio"] as const;
const EQUIPMENT = ["barbell", "dumbbell", "machine", "cable", "bodyweight", "kettlebell", "band", "smith", "other"] as const;

export const ExerciseOut = z.object({
  id: z.string(),
  slug: z.string(),
  nameEn: z.string(),
  nameAr: z.string(),
  primaryMuscle: z.string(),
  equipment: z.string(),
  mechanic: z.string(),
  trackedMovement: z.string().nullable(),
  cameraView: z.string().nullable(),
  custom: z.boolean(),
});

export const toExercise = (e: {
  id: string; slug: string; name_en: string; name_ar: string; primary_muscle: string; equipment: string; mechanic: string;
  tracked_movement: string | null; camera_view: string | null; created_by: string | null;
}) => ({
  id: e.id, slug: e.slug, nameEn: e.name_en, nameAr: e.name_ar, primaryMuscle: e.primary_muscle, equipment: e.equipment,
  mechanic: e.mechanic, trackedMovement: e.tracked_movement, cameraView: e.camera_view, custom: e.created_by !== null,
});

/** Library exercises plus the user's own. */
export const visibleExercises = (db: Db, userId: string) =>
  db.selectFrom("exercises").selectAll().where((eb) => eb.or([eb("created_by", "is", null), eb("created_by", "=", userId)]));

export const exerciseRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  app.get(
    "/exercises",
    {
      schema: {
        tags: ["exercises"],
        summary: "Exercise library (plus your custom exercises)",
        querystring: z.object({
          q: z.string().trim().min(1).max(60).optional(),
          muscle: z.enum(MUSCLES).optional(),
          equipment: z.enum(EQUIPMENT).optional(),
          tracked: z.coerce.boolean().optional(),
        }),
        response: { 200: z.object({ items: z.array(ExerciseOut) }) },
      },
    },
    async (req) => {
      const { q, muscle, equipment, tracked } = req.query;
      let query = visibleExercises(db, req.user.id);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, (m) => `\\${m}`)}%`;
        query = query.where((eb) => eb.or([eb("name_en", "ilike", like), eb("name_ar", "ilike", like), eb("slug", "ilike", like)]));
      }
      if (muscle) query = query.where("primary_muscle", "=", muscle);
      if (equipment) query = query.where("equipment", "=", equipment);
      if (tracked) query = query.where("tracked_movement", "is not", null);
      const rows = await query.orderBy(sql`created_by is null`, "asc").orderBy("name_en").limit(500).execute();
      return { items: rows.map(toExercise) };
    },
  );

  app.get(
    "/exercises/:id",
    { schema: { tags: ["exercises"], params: z.object({ id: Uuid }), response: { 200: ExerciseOut, ...errorResponses } } },
    async (req) => {
      const e = await visibleExercises(db, req.user.id).where("id", "=", req.params.id).executeTakeFirst();
      if (!e) throw notFound("Exercise");
      return toExercise(e);
    },
  );

  app.post(
    "/exercises",
    {
      schema: {
        tags: ["exercises"],
        summary: "Add a custom exercise (visible only to you)",
        body: z.object({
          nameEn: z.string().trim().min(2).max(80),
          nameAr: z.string().trim().min(2).max(80),
          primaryMuscle: z.enum(MUSCLES),
          equipment: z.enum(EQUIPMENT),
          mechanic: z.enum(["compound", "isolation", "cardio"]).default("compound"),
        }),
        response: { 201: ExerciseOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const count = await db.selectFrom("exercises").select((eb) => eb.fn.countAll<string>().as("n")).where("created_by", "=", req.user.id).executeTakeFirstOrThrow();
      if (Number(count.n) >= 200) throw conflict("You can have up to 200 custom exercises");
      const b = req.body;
      const row = await db
        .insertInto("exercises")
        .values({
          slug: `custom_${crypto.randomUUID().replace(/-/g, "").slice(0, 16)}`,
          name_en: b.nameEn, name_ar: b.nameAr, primary_muscle: b.primaryMuscle, equipment: b.equipment, mechanic: b.mechanic,
          tracked_movement: null, camera_view: null, created_by: req.user.id,
        })
        .returningAll()
        .executeTakeFirstOrThrow();
      return reply.code(201).send(toExercise(row));
    },
  );
};
