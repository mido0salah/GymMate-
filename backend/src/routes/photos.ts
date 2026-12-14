import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { ApiError, conflict, notFound } from "../lib/errors.js";
import { BUCKETS, type ObjectStorage } from "../lib/storage.js";
import { Uuid, errorResponses } from "./schemas.js";

const EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic" };
const Visibility = z.enum(["private", "coaches", "gym_coaches", "public"]);
const PhotoOut = z.object({
  id: z.string(), pose: z.string(), takenOn: z.string(), visibility: z.string(), url: z.string().nullable(), thumbnailUrl: z.string().nullable(), createdAt: z.date(),
});
const URL_TTL = 600;

export const photoRoutes: FastifyPluginAsyncZod<{ db: Db; storage: ObjectStorage | null }> = async (app, { db, storage }) => {
  const bucket = BUCKETS.progressPhotos.id;
  const store = () => {
    if (!storage) throw new ApiError(503, "storage_unavailable", "Photo storage isn't configured on this server");
    return storage;
  };

  app.post(
    "/progress-photos",
    {
      schema: {
        tags: ["progress photos"],
        summary: "Start a progress-photo upload",
        description: "Returns a one-time URL: PUT the image bytes there, then call `/complete`. Photos are private unless you change visibility.",
        body: z.object({
          contentType: z.enum(BUCKETS.progressPhotos.mime),
          bytes: z.number().int().min(1).max(BUCKETS.progressPhotos.maxBytes),
          pose: z.enum(["front", "side", "back", "other"]).default("front"),
          takenOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
        }),
        response: { 201: z.object({ id: z.string(), uploadUrl: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const s = store();
      const pending = await db.selectFrom("progress_photos").select((eb) => eb.fn.countAll<string>().as("n")).where("user_id", "=", req.subject.userId).where("status", "=", "pending").executeTakeFirstOrThrow();
      if (Number(pending.n) >= 10) throw conflict("Finish your other uploads first");
      const id = crypto.randomUUID();
      const path = `${req.subject.userId}/${id}.${EXT[req.body.contentType]}`;
      await db
        .insertInto("progress_photos")
        .values({ id, user_id: req.subject.userId, storage_path: path, content_type: req.body.contentType, bytes: req.body.bytes, pose: req.body.pose, taken_on: req.body.takenOn })
        .execute();
      return reply.code(201).send({ id, uploadUrl: await s.createUploadUrl(bucket, path) });
    },
  );

  app.post(
    "/progress-photos/:id/complete",
    { schema: { tags: ["progress photos"], params: z.object({ id: Uuid }), response: { 200: PhotoOut, ...errorResponses } } },
    async (req) => {
      const s = store();
      const p = await db.selectFrom("progress_photos").selectAll().where("id", "=", req.params.id).where("user_id", "=", req.subject.userId).executeTakeFirst();
      if (!p) throw notFound("Photo");
      const url = await s.createDownloadUrl(bucket, p.storage_path, URL_TTL);
      if (!url) throw new ApiError(409, "upload_missing", "The file hasn't been uploaded yet");
      await db.updateTable("progress_photos").set({ status: "ready" }).where("id", "=", p.id).execute();
      return {
        id: p.id, pose: p.pose, takenOn: p.taken_on, visibility: p.visibility, url,
        thumbnailUrl: await s.createDownloadUrl(bucket, p.storage_path, URL_TTL, { width: 320, height: 427 }), createdAt: p.created_at,
      };
    },
  );

  app.get(
    "/progress-photos",
    { schema: { tags: ["progress photos"], summary: "My photos with short-lived links", response: { 200: z.object({ items: z.array(PhotoOut) }), ...errorResponses } } },
    async (req) => {
      const s = store();
      let q = db.selectFrom("progress_photos").selectAll().where("user_id", "=", req.subject.userId).where("status", "=", "ready");
      if (req.subject.viewer === "coach") {
        // Private photos are never shown; "gym_coaches" only to in-gym coaches.
        q = q.where("visibility", "in", req.subject.mode === "in_gym" ? ["coaches", "gym_coaches", "public"] : ["coaches", "public"]);
      }
      const rows = await q.orderBy("taken_on", "desc").limit(200).execute();
      return {
        items: await Promise.all(
          rows.map(async (p) => ({
            id: p.id, pose: p.pose, takenOn: p.taken_on, visibility: p.visibility, createdAt: p.created_at,
            url: await s.createDownloadUrl(bucket, p.storage_path, URL_TTL),
            thumbnailUrl: await s.createDownloadUrl(bucket, p.storage_path, URL_TTL, { width: 320, height: 427 }),
          })),
        ),
      };
    },
  );

  app.patch(
    "/progress-photos/:id",
    {
      schema: {
        tags: ["progress photos"],
        summary: "Change who can see a photo",
        params: z.object({ id: Uuid }),
        body: z.object({ visibility: Visibility }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const r = await db.updateTable("progress_photos").set({ visibility: req.body.visibility }).where("id", "=", req.params.id).where("user_id", "=", req.subject.userId).executeTakeFirst();
      if (!r.numUpdatedRows) throw notFound("Photo");
      return reply.code(204).send(null);
    },
  );

  app.delete(
    "/progress-photos/:id",
    { schema: { tags: ["progress photos"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const p = await db.selectFrom("progress_photos").select(["id", "storage_path"]).where("id", "=", req.params.id).where("user_id", "=", req.subject.userId).executeTakeFirst();
      if (!p) throw notFound("Photo");
      await store().remove(bucket, [p.storage_path]);
      await db.deleteFrom("progress_photos").where("id", "=", p.id).execute();
      return reply.code(204).send(null);
    },
  );
};
