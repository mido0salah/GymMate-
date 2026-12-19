import { z } from "zod";
import { sql, type Kysely, type Transaction } from "kysely";
import type { FastifyPluginAsync } from "fastify";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { ApiError, conflict, forbidden, notFound } from "../lib/errors.js";
import { BUCKETS, type ObjectStorage } from "../lib/storage.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { baseUrl, esc } from "./gym-finance.js";
import { Uuid, errorResponses } from "./schemas.js";

// Coach part 5: the coach's brand. A public page with a short link
// (/c/<slug>), reviews from clients who really trained with the coach, and
// before/after transformations the client approved.

const BRAND = BUCKETS.coachBrand;
const EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
const IMG_TTL = 24 * 3600;
const REVIEW_AFTER_DAYS = 14;
const RESERVED = new Set(["admin", "api", "app", "coach", "coaches", "gymmate", "help", "login", "support", "www"]);

/** "Sara A." from "Sara Adel": enough to feel real, not enough to find them. */
export const shortName = (n: string | null | undefined) => {
  const parts = (n ?? "").trim().split(/\s+/).filter(Boolean);
  if (parts.length === 0) return "عميل";
  return parts.length > 1 ? `${parts[0]} ${parts[1]!.charAt(0)}.` : parts[0]!;
};

/** Keeps the coach's average and count in step with visible reviews. */
async function recomputeRating(db: Kysely<DB> | Transaction<DB>, coachId: string) {
  await sql`UPDATE coach_profiles p SET rating_avg = coalesce(r.avg, 0), rating_count = coalesce(r.n, 0)
             FROM (SELECT round(avg(rating)::numeric, 2) AS avg, count(*)::int AS n FROM coach_reviews WHERE coach_user_id = ${coachId} AND hidden_at IS NULL) r
            WHERE p.user_id = ${coachId}`.execute(db);
}

/** A month into coaching, ask the client once for a review. */
export async function runReviewPrompts(db: Kysely<DB>, today = localDate()) {
  const rows = await sql<{ id: string; client_user_id: string; coach_name: string }>`
    SELECT l.id, l.client_user_id, cp.display_name AS coach_name
      FROM coach_clients l JOIN coach_profiles cp ON cp.user_id = l.coach_user_id
     WHERE l.status = 'active' AND l.started_at IS NOT NULL
       AND (l.started_at AT TIME ZONE 'Africa/Cairo')::date = ${addDays(today, -30)}::date
       AND NOT EXISTS (SELECT 1 FROM coach_reviews r WHERE r.coach_user_id = l.coach_user_id AND r.client_user_id = l.client_user_id)`.execute(db);
  for (const r of rows.rows) {
    await notify(db, r.client_user_id, {
      type: "coach.review_prompt", titleEn: `How is it going with ${r.coach_name}?`, titleAr: `إيه رأيك في التدريب مع ${r.coach_name}؟`,
      bodyEn: "A quick rating helps other people find a good coach.", bodyAr: "تقييمك بياخد ثانية وبيساعد غيرك يلاقي كوتش كويس.",
      data: { linkId: r.id }, dedupeKey: `review:${r.id}`,
    });
  }
  return { prompted: rows.rows.length };
}

const ReviewOut = z.object({
  id: z.string(), rating: z.number(), body: z.string(), clientName: z.string(), coachReply: z.string().nullable(), repliedAt: z.date().nullable(),
  hidden: z.boolean(), createdAt: z.date(), updatedAt: z.date(),
});
type ReviewRow = { id: string; rating: number; body: string; client_name: string | null; coach_reply: string | null; replied_at: Date | null; hidden_at: Date | null; created_at: Date; updated_at: Date };
const toReview = (r: ReviewRow) => ({
  id: r.id, rating: r.rating, body: r.body, clientName: shortName(r.client_name), coachReply: r.coach_reply, repliedAt: r.replied_at, hidden: r.hidden_at !== null,
  createdAt: r.created_at, updatedAt: r.updated_at,
});

const TransformationOut = z.object({
  id: z.string(), title: z.string(), story: z.string(), weeks: z.number().nullable(), weightChangeKg: z.number().nullable(), status: z.string(), showName: z.boolean(),
  clientName: z.string().nullable(), coachName: z.string().nullable(), beforeUrl: z.string().nullable(), afterUrl: z.string().nullable(), createdAt: z.date(),
});
type TRow = {
  id: string; title: string; story: string; weeks: number | null; weight_change_kg: string | number | null; status: string; show_name: boolean;
  before_path: string; after_path: string; created_at: Date; client_name?: string | null; coach_name?: string | null;
};

/** Reviews and transformations a coach shows publicly. */
async function publicBrand(db: Db, storage: ObjectStorage | null, coachId: string) {
  const [reviews, ts] = await Promise.all([
    db.selectFrom("coach_reviews as r").leftJoin("profiles as p", "p.user_id", "r.client_user_id")
      .select(["r.id", "r.rating", "r.body", "p.display_name as client_name", "r.coach_reply", "r.replied_at", "r.hidden_at", "r.created_at", "r.updated_at"])
      .where("r.coach_user_id", "=", coachId).where("r.hidden_at", "is", null).orderBy("r.created_at", "desc").limit(50).execute(),
    db.selectFrom("coach_transformations as t").leftJoin("profiles as p", "p.user_id", "t.client_user_id")
      .select(["t.id", "t.title", "t.story", "t.weeks", "t.weight_change_kg", "t.status", "t.show_name", "t.before_path", "t.after_path", "t.created_at", "p.display_name as client_name"])
      .where("t.coach_user_id", "=", coachId).where("t.status", "=", "published").orderBy("t.created_at", "desc").limit(30).execute(),
  ]);
  return { reviews: reviews.map(toReview), transformations: await Promise.all(ts.map((t) => toTransformation(storage, t, { publicView: true }))) };
}

async function toTransformation(storage: ObjectStorage | null, t: TRow, o: { publicView: boolean }) {
  const url = (p: string) => (storage ? storage.createDownloadUrl(BRAND.id, p, IMG_TTL).catch(() => null) : Promise.resolve(null));
  const [beforeUrl, afterUrl] = await Promise.all([url(t.before_path), url(t.after_path)]);
  return {
    id: t.id, title: t.title, story: t.story, weeks: t.weeks, weightChangeKg: t.weight_change_kg === null ? null : Number(t.weight_change_kg), status: t.status,
    showName: t.show_name, clientName: o.publicView ? (t.show_name ? shortName(t.client_name) : null) : shortName(t.client_name), coachName: t.coach_name ?? null,
    beforeUrl, afterUrl, createdAt: t.created_at,
  };
}

export const coachBrandRoutes: FastifyPluginAsyncZod<{ db: Db; storage: ObjectStorage | null; publicApiUrl?: string | undefined }> = async (app, { db, storage, publicApiUrl }) => {
  app.addHook("onRequest", app.authenticate);

  const store = () => {
    if (!storage) throw new ApiError(503, "storage_unavailable", "File storage isn't configured on this server");
    return storage;
  };
  const coachOnly = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").selectAll().where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };
  const myLink = async (linkId: string, clientId: string) => {
    const l = await db.selectFrom("coach_clients").selectAll().where("id", "=", linkId).where("client_user_id", "=", clientId).executeTakeFirst();
    if (!l) throw notFound("Coach");
    return l;
  };

  // ------------------------------------------------------------ brand
  const BrandOut = z.object({ slug: z.string().nullable(), instagram: z.string(), whatsapp: z.string(), url: z.string().nullable(), suggestedSlug: z.string() });
  const suggest = (name: string, id: string) => {
    const base = name.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 24);
    return base.length >= 3 ? base : `coach-${id.slice(0, 6)}`;
  };
  const brandOf = (req: Parameters<typeof baseUrl>[0], p: { user_id: string; slug: string | null; instagram: string; whatsapp: string; display_name: string }) => ({
    slug: p.slug, instagram: p.instagram, whatsapp: p.whatsapp, url: p.slug ? `${baseUrl(req, publicApiUrl)}/c/${p.slug}` : null, suggestedSlug: suggest(p.display_name, p.user_id),
  });

  app.get(
    "/coach/brand",
    { schema: { tags: ["coach brand"], summary: "My public page link and social accounts", response: { 200: BrandOut, ...errorResponses } } },
    async (req) => brandOf(req, await coachOnly(req.user.id)),
  );

  app.put(
    "/coach/brand",
    {
      schema: {
        tags: ["coach brand"],
        summary: "Choose my page link (/c/<slug>) and social accounts",
        body: z.object({
          slug: z.string().trim().toLowerCase().regex(/^[a-z0-9][a-z0-9-]{2,29}$/, "3–30 English letters, numbers or dashes"),
          instagram: z.string().trim().transform((v) => v.replace(/^@/, "")).pipe(z.string().regex(/^[A-Za-z0-9._]{0,30}$/, "Letters, numbers, dots and underscores")).default(""),
          whatsapp: z.string().trim().regex(/^(\+[0-9]{8,15})?$/, "Start with + and the country code").default(""),
        }),
        response: { 200: BrandOut, ...errorResponses },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const b = req.body;
      if (RESERVED.has(b.slug)) throw conflict("That link is taken");
      const taken = await db.selectFrom("coach_profiles").select("user_id").where("slug", "=", b.slug).where("user_id", "<>", req.user.id).executeTakeFirst();
      if (taken) throw conflict("That link is taken");
      const p = await db.updateTable("coach_profiles").set({ slug: b.slug, instagram: b.instagram, whatsapp: b.whatsapp }).where("user_id", "=", req.user.id)
        .returningAll().executeTakeFirstOrThrow();
      return brandOf(req, p);
    },
  );

  // ----------------------------------------------------------- reviews
  const MyReviewOut = z.object({ canReview: z.boolean(), daysLeft: z.number(), review: ReviewOut.nullable() });
  const canReview = (l: { status: string; started_at: Date | null }) => {
    if (!l.started_at || !["active", "paused", "ended"].includes(l.status)) return { ok: false, daysLeft: REVIEW_AFTER_DAYS };
    const days = Math.floor((Date.now() - l.started_at.getTime()) / 86400_000);
    return { ok: days >= REVIEW_AFTER_DAYS, daysLeft: Math.max(0, REVIEW_AFTER_DAYS - days) };
  };
  const reviewRow = (coachId: string, clientId: string) =>
    db.selectFrom("coach_reviews as r").leftJoin("profiles as p", "p.user_id", "r.client_user_id")
      .select(["r.id", "r.rating", "r.body", "p.display_name as client_name", "r.coach_reply", "r.replied_at", "r.hidden_at", "r.created_at", "r.updated_at"])
      .where("r.coach_user_id", "=", coachId).where("r.client_user_id", "=", clientId).executeTakeFirst();

  app.get(
    "/me/coaches/:linkId/review",
    { schema: { tags: ["my coaches"], summary: "My review of this coach, and whether I can write one yet", params: z.object({ linkId: Uuid }), response: { 200: MyReviewOut, ...errorResponses } } },
    async (req) => {
      const l = await myLink(req.params.linkId, req.user.id);
      const c = canReview(l);
      const r = await reviewRow(l.coach_user_id, req.user.id);
      return { canReview: c.ok, daysLeft: c.daysLeft, review: r ? toReview(r) : null };
    },
  );

  app.put(
    "/me/coaches/:linkId/review",
    {
      schema: {
        tags: ["my coaches"],
        summary: `Rate my coach 1–5 with a few words (after ${REVIEW_AFTER_DAYS} days of coaching)`,
        params: z.object({ linkId: Uuid }),
        body: z.object({ rating: z.number().int().min(1).max(5), body: z.string().trim().max(1000).default("") }),
        response: { 200: ReviewOut, ...errorResponses },
      },
      config: { rateLimit: { max: 10, timeWindow: "1 minute" } },
    },
    async (req) => {
      const l = await myLink(req.params.linkId, req.user.id);
      const c = canReview(l);
      if (!c.ok) throw new ApiError(409, "too_early", `You can rate your coach after ${REVIEW_AFTER_DAYS} days of training together`);
      const coach = await db.selectFrom("coach_profiles").select(["display_name"]).where("user_id", "=", l.coach_user_id).executeTakeFirstOrThrow();
      const isNew = await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("coach_reviews").select("id").where("coach_user_id", "=", l.coach_user_id).where("client_user_id", "=", req.user.id).executeTakeFirst();
        await tx.insertInto("coach_reviews")
          .values({ coach_user_id: l.coach_user_id, client_user_id: req.user.id, coach_client_id: l.id, rating: req.body.rating, body: req.body.body })
          .onConflict((oc) => oc.columns(["coach_user_id", "client_user_id"]).doUpdateSet({ rating: req.body.rating, body: req.body.body, coach_client_id: l.id }))
          .execute();
        await recomputeRating(tx, l.coach_user_id);
        return !before;
      });
      if (isNew) {
        await notify(db, l.coach_user_id, {
          type: "coach.review_new", titleEn: `New ${req.body.rating}★ review`, titleAr: `تقييم جديد ${req.body.rating}★`,
          bodyEn: req.body.body.slice(0, 140) || `For ${coach.display_name}`, bodyAr: req.body.body.slice(0, 140) || "من عميل عندك", data: {},
        });
      }
      return toReview((await reviewRow(l.coach_user_id, req.user.id))!);
    },
  );

  app.delete(
    "/me/coaches/:linkId/review",
    { schema: { tags: ["my coaches"], summary: "Delete my review", params: z.object({ linkId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const l = await myLink(req.params.linkId, req.user.id);
      await db.transaction().execute(async (tx) => {
        await tx.deleteFrom("coach_reviews").where("coach_user_id", "=", l.coach_user_id).where("client_user_id", "=", req.user.id).execute();
        await recomputeRating(tx, l.coach_user_id);
      });
      return reply.code(204).send(null);
    },
  );

  app.get(
    "/coach/reviews",
    { schema: { tags: ["coach brand"], summary: "Reviews my clients wrote", response: { 200: z.object({ ratingAvg: z.number(), ratingCount: z.number(), items: z.array(ReviewOut) }), ...errorResponses } } },
    async (req) => {
      const p = await coachOnly(req.user.id);
      const rows = await db.selectFrom("coach_reviews as r").leftJoin("profiles as p", "p.user_id", "r.client_user_id")
        .select(["r.id", "r.rating", "r.body", "p.display_name as client_name", "r.coach_reply", "r.replied_at", "r.hidden_at", "r.created_at", "r.updated_at"])
        .where("r.coach_user_id", "=", req.user.id).orderBy("r.created_at", "desc").limit(200).execute();
      return { ratingAvg: Number(p.rating_avg), ratingCount: p.rating_count, items: rows.map(toReview) };
    },
  );

  app.put(
    "/coach/reviews/:id/reply",
    {
      schema: {
        tags: ["coach brand"], summary: "Answer a review publicly (empty removes the answer)", params: z.object({ id: Uuid }),
        body: z.object({ reply: z.string().trim().max(500) }), response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      const r = await db.updateTable("coach_reviews").set({ coach_reply: req.body.reply || null, replied_at: req.body.reply ? new Date() : null })
        .where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).returning(["client_user_id"]).executeTakeFirst();
      if (!r) throw notFound("Review");
      if (req.body.reply) {
        await notify(db, r.client_user_id, {
          type: "coach.review_reply", titleEn: "Your coach answered your review", titleAr: "الكوتش ردّ على تقييمك", bodyEn: req.body.reply.slice(0, 140), bodyAr: req.body.reply.slice(0, 140),
          data: {}, dedupeKey: `review-reply:${req.params.id}:${Math.floor(Date.now() / 3600_000)}`,
        });
      }
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/admin/coach-reviews/:id/hide",
    {
      schema: {
        tags: ["admin"], summary: "Hide or show a review (abuse); hidden ones don't count toward the rating", params: z.object({ id: Uuid }),
        body: z.object({ hidden: z.boolean() }), response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.coaches.verify");
      await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("coach_reviews").set({ hidden_at: req.body.hidden ? new Date() : null, hidden_by: req.body.hidden ? req.user.id : null })
          .where("id", "=", req.params.id).returning(["coach_user_id"]).executeTakeFirst();
        if (!r) throw notFound("Review");
        await recomputeRating(tx, r.coach_user_id);
        await audit(tx, req.auditCtx, { action: req.body.hidden ? "coach.review_hidden" : "coach.review_shown", entityType: "coach_review", entityId: req.params.id });
      });
      return reply.code(204).send(null);
    },
  );

  app.get(
    "/coaches/:userId/reviews",
    {
      schema: {
        tags: ["coaches"], summary: "A published coach's reviews and transformations", params: z.object({ userId: Uuid }),
        response: { 200: z.object({ reviews: z.array(ReviewOut), transformations: z.array(TransformationOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const p = await db.selectFrom("coach_profiles").select("user_id").where("user_id", "=", req.params.userId).where("status", "=", "published").executeTakeFirst();
      if (!p) throw notFound("Coach");
      return publicBrand(db, storage, p.user_id);
    },
  );

  // --------------------------------------------------- transformations
  const tCols = ["t.id", "t.title", "t.story", "t.weeks", "t.weight_change_kg", "t.status", "t.show_name", "t.before_path", "t.after_path", "t.created_at"] as const;

  app.post(
    "/coach/transformations",
    {
      schema: {
        tags: ["coach brand"],
        summary: "Start a before/after for a client",
        description: "PUT each photo to its upload URL, then call `/submit`. The client is asked to approve; it's public only after they do.",
        body: z.object({
          clientId: Uuid,
          title: z.string().trim().min(2).max(80),
          story: z.string().trim().max(600).default(""),
          weeks: z.number().int().min(1).max(260).nullable().default(null),
          weightChangeKg: z.number().min(-150).max(150).nullable().default(null),
          beforeType: z.enum(BRAND.mime), beforeBytes: z.number().int().min(1).max(BRAND.maxBytes),
          afterType: z.enum(BRAND.mime), afterBytes: z.number().int().min(1).max(BRAND.maxBytes),
        }),
        response: { 201: z.object({ id: z.string(), beforeUploadUrl: z.string(), afterUploadUrl: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const s = store();
      await coachOnly(req.user.id);
      const b = req.body;
      const link = await db.selectFrom("coach_clients").select("id").where("coach_user_id", "=", req.user.id).where("client_user_id", "=", b.clientId)
        .where("status", "in", ["active", "paused", "ended"]).executeTakeFirst();
      if (!link) throw notFound("Client");
      const drafts = await db.selectFrom("coach_transformations").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).where("status", "=", "draft").executeTakeFirstOrThrow();
      if (Number(drafts.n) >= 10) throw conflict("Finish your other transformations first");
      const id = crypto.randomUUID();
      const before = `${req.user.id}/${id}/before.${EXT[b.beforeType]}`;
      const after = `${req.user.id}/${id}/after.${EXT[b.afterType]}`;
      await db.insertInto("coach_transformations").values({
        id, coach_user_id: req.user.id, client_user_id: b.clientId, title: b.title, story: b.story, weeks: b.weeks, weight_change_kg: b.weightChangeKg, before_path: before, after_path: after,
      }).execute();
      const [beforeUploadUrl, afterUploadUrl] = await Promise.all([s.createUploadUrl(BRAND.id, before), s.createUploadUrl(BRAND.id, after)]);
      return reply.code(201).send({ id, beforeUploadUrl, afterUploadUrl });
    },
  );

  app.post(
    "/coach/transformations/:id/submit",
    { schema: { tags: ["coach brand"], summary: "Send a before/after to the client for approval", params: z.object({ id: Uuid }), response: { 200: TransformationOut, ...errorResponses } } },
    async (req) => {
      const s = store();
      const coach = await coachOnly(req.user.id);
      const t = await db.selectFrom("coach_transformations as t").leftJoin("profiles as p", "p.user_id", "t.client_user_id").select([...tCols, "t.client_user_id", "p.display_name as client_name"])
        .where("t.id", "=", req.params.id).where("t.coach_user_id", "=", req.user.id).executeTakeFirst();
      if (!t) throw notFound("Transformation");
      if (t.status !== "draft" && t.status !== "declined") throw conflict("Already sent");
      for (const p of [t.before_path, t.after_path]) {
        if (!(await s.createDownloadUrl(BRAND.id, p, 60))) throw new ApiError(409, "upload_missing", "Upload both photos first");
      }
      await db.updateTable("coach_transformations").set({ status: "pending_consent" }).where("id", "=", t.id).execute();
      await notify(db, t.client_user_id, {
        type: "coach.transformation_consent", titleEn: `${coach.display_name} wants to share your transformation`, titleAr: `${coach.display_name} عايز ينشر تحوّلك`,
        bodyEn: "It's public only if you approve. You choose whether your name shows.", bodyAr: "مش هيتنشر غير لو وافقت، وانت تختار اسمك يظهر ولا لأ.",
        data: { transformationId: t.id }, dedupeKey: `transformation:${t.id}:${Date.now()}`,
      });
      return toTransformation(storage, { ...t, status: "pending_consent" }, { publicView: false });
    },
  );

  app.get(
    "/coach/transformations",
    { schema: { tags: ["coach brand"], summary: "My before/afters and where each one stands", response: { 200: z.object({ items: z.array(TransformationOut) }), ...errorResponses } } },
    async (req) => {
      await coachOnly(req.user.id);
      const rows = await db.selectFrom("coach_transformations as t").leftJoin("profiles as p", "p.user_id", "t.client_user_id").select([...tCols, "p.display_name as client_name"])
        .where("t.coach_user_id", "=", req.user.id).where("t.status", "not in", ["removed", "draft"]).orderBy("t.created_at", "desc").limit(100).execute();
      return { items: await Promise.all(rows.map((t) => toTransformation(storage, t, { publicView: false }))) };
    },
  );

  app.post(
    "/coach/transformations/:id/remove",
    { schema: { tags: ["coach brand"], summary: "Take a before/after down and delete its photos", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const t = await db.updateTable("coach_transformations").set({ status: "removed" }).where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id)
        .returning(["before_path", "after_path"]).executeTakeFirst();
      if (!t) throw notFound("Transformation");
      if (storage) await storage.remove(BRAND.id, [t.before_path, t.after_path]).catch((e) => req.log.warn({ err: e }, "could not delete transformation photos"));
      return reply.code(204).send(null);
    },
  );

  app.get(
    "/me/transformations",
    { schema: { tags: ["my coaches"], summary: "Before/afters my coaches made of me (waiting for me, or public)", response: { 200: z.object({ items: z.array(TransformationOut) }), ...errorResponses } } },
    async (req) => {
      const rows = await db.selectFrom("coach_transformations as t").innerJoin("coach_profiles as cp", "cp.user_id", "t.coach_user_id").leftJoin("profiles as p", "p.user_id", "t.client_user_id")
        .select([...tCols, "cp.display_name as coach_name", "p.display_name as client_name"])
        .where("t.client_user_id", "=", req.user.id).where("t.status", "in", ["pending_consent", "published"]).orderBy("t.created_at", "desc").execute();
      return { items: await Promise.all(rows.map((t) => toTransformation(storage, t, { publicView: false }))) };
    },
  );

  app.post(
    "/me/transformations/:id/consent",
    {
      schema: {
        tags: ["my coaches"], summary: "Approve or decline a before/after of me (and whether my name shows)", params: z.object({ id: Uuid }),
        body: z.object({ approve: z.boolean(), showName: z.boolean().default(false) }), response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const t = await db.selectFrom("coach_transformations").select(["id", "status", "coach_user_id", "title"]).where("id", "=", req.params.id).where("client_user_id", "=", req.user.id).executeTakeFirst();
      if (!t) throw notFound("Transformation");
      if (t.status !== "pending_consent") throw conflict("Nothing to approve");
      await db.updateTable("coach_transformations")
        .set(req.body.approve ? { status: "published", show_name: req.body.showName, consented_at: new Date() } : { status: "declined" })
        .where("id", "=", t.id).execute();
      await audit(db, req.auditCtx, { action: req.body.approve ? "coach.transformation_approved" : "coach.transformation_declined", entityType: "coach_transformation", entityId: t.id });
      await notify(db, t.coach_user_id, {
        type: "coach.transformation_answer", titleEn: req.body.approve ? "Your client approved the transformation" : "Your client declined the transformation",
        titleAr: req.body.approve ? "العميل وافق على نشر التحوّل" : "العميل رفض نشر التحوّل", bodyEn: t.title, bodyAr: t.title, data: { transformationId: t.id },
      });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/me/transformations/:id/withdraw",
    { schema: { tags: ["my coaches"], summary: "Take back my approval; the before/after stops being public", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const t = await db.updateTable("coach_transformations").set({ status: "withdrawn" }).where("id", "=", req.params.id).where("client_user_id", "=", req.user.id)
        .where("status", "=", "published").returning(["id"]).executeTakeFirst();
      if (!t) throw notFound("Transformation");
      await audit(db, req.auditCtx, { action: "coach.transformation_withdrawn", entityType: "coach_transformation", entityId: t.id });
      return reply.code(204).send(null);
    },
  );

};

// ------------------------------------------------------- public page
const stars = (n: number) => "★".repeat(Math.round(n)) + "☆".repeat(5 - Math.round(n));

/** The coach's shareable page: /c/<slug>. */
export const publicBrandRoutes: FastifyPluginAsync<{ db: Db; storage: ObjectStorage | null; appDownloadUrl?: string | undefined }> = async (app, { db, storage, appDownloadUrl }) => {
  app.get<{ Params: { slug: string } }>("/c/:slug", { schema: { hide: true } }, async (req, reply) => {
    const slug = req.params.slug.toLowerCase();
    if (!/^[a-z0-9][a-z0-9-]{2,29}$/.test(slug)) return reply.code(404).type("text/plain").send("Not found");
    const p = await db.selectFrom("coach_profiles").selectAll().where("slug", "=", slug).where("status", "=", "published").executeTakeFirst();
    if (!p) return reply.code(404).type("text/plain").send("Not found");
    const [brand, packages] = await Promise.all([
      publicBrand(db, storage, p.user_id),
      db.selectFrom("coach_packages").select(["title_ar", "duration_days", "price", "description"]).where("coach_user_id", "=", p.user_id).where("status", "=", "active").orderBy("price").execute(),
    ]);
    const rating = Number(p.rating_avg);
    const desc = (p.headline || p.bio).slice(0, 160);
    const wa = p.whatsapp ? `https://wa.me/${p.whatsapp.replace(/\D/g, "")}?text=${encodeURIComponent(`أهلاً كوتش ${p.display_name}، شفت صفحتك على GymMate وعايز أعرف تفاصيل التدريب`)}` : null;
    const egp = (n: string | number) => `${Number(n).toLocaleString("ar-EG")} ج.م`;
    const html = `<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>الكوتش ${esc(p.display_name)} | GymMate</title><meta name="description" content="${esc(desc)}">
<meta property="og:title" content="الكوتش ${esc(p.display_name)}"><meta property="og:description" content="${esc(desc)}"><meta property="og:type" content="profile">
<style>
body{font-family:system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif;background:#0d1014;margin:0;color:#f1f3f5}
.w{max-width:560px;margin:auto;padding:24px 16px 40px}h1{font-size:28px;margin:0}h2{font-size:18px;margin:28px 0 10px}
.m{color:#9aa4b2;font-size:14px}.v{color:#c6f432;font-weight:700}.r{color:#ffc53d;font-size:18px}
.c{background:#171b21;border:1px solid #262c35;border-radius:16px;padding:14px;margin-bottom:10px}
.ba{display:grid;grid-template-columns:1fr 1fr;gap:6px;margin:8px 0}.ba img{width:100%;aspect-ratio:3/4;object-fit:cover;border-radius:10px;background:#262c35}
.ba span{display:block;font-size:12px;color:#9aa4b2;text-align:center;margin-top:2px}
.p{display:flex;justify-content:space-between;align-items:center}.pr{font-size:20px;font-weight:800;color:#c6f432}
.b{display:block;text-align:center;padding:14px;border-radius:14px;font-weight:800;text-decoration:none;margin-top:10px}
.b1{background:#c6f432;color:#0d1014}.b2{background:#25d366;color:#0d1014}.t{display:inline-block;background:#262c35;border-radius:99px;padding:4px 10px;margin:3px;font-size:13px}
.q{color:#9aa4b2;border-right:3px solid #c6f432;padding-right:10px;margin-top:8px;font-size:14px}.f{color:#5c6673;text-align:center;font-size:12px;margin-top:30px}
</style></head><body><div class="w">
<h1>الكوتش ${esc(p.display_name)}${p.verified_at ? ' <span class="v" title="موثّق">✔</span>' : ""}</h1>
<div class="m">${esc(p.headline)}${p.city ? ` · ${esc(p.city)}` : ""}${p.years_experience ? ` · ${p.years_experience} سنين خبرة` : ""}</div>
${p.rating_count > 0 ? `<div class="r">${stars(rating)} <span class="m">${rating.toFixed(1)} من ${p.rating_count} تقييم</span></div>` : ""}
<p>${esc(p.bio)}</p><div>${(p.specialties as string[]).map((s) => `<span class="t">${esc(s)}</span>`).join("")}</div>
${appDownloadUrl ? `<a class="b b1" href="${esc(appDownloadUrl)}">حمّل GymMate واشترك مع الكوتش</a>` : ""}
${wa ? `<a class="b b2" href="${esc(wa)}">كلّم الكوتش واتساب</a>` : ""}
${p.instagram ? `<a class="b" style="color:#f1f3f5;border:1px solid #262c35" href="https://instagram.com/${esc(p.instagram)}">@${esc(p.instagram)} على إنستجرام</a>` : ""}
${packages.length ? `<h2>الباقات</h2>${packages.map((k) => `<div class="c p"><div><b>${esc(k.title_ar)}</b><div class="m">${k.duration_days} يوم${k.description ? ` · ${esc(k.description)}` : ""}</div></div><div class="pr">${egp(k.price)}</div></div>`).join("")}` : ""}
${brand.transformations.length ? `<h2>تحوّلات العملاء</h2>${brand.transformations.map((t) => `<div class="c"><b>${esc(t.title)}</b><div class="m">${[t.clientName, t.weeks ? `${t.weeks} أسبوع` : null, t.weightChangeKg ? `${t.weightChangeKg > 0 ? "+" : ""}${t.weightChangeKg} كجم` : null].filter(Boolean).map((x) => esc(String(x))).join(" · ")}</div>
<div class="ba"><div><img loading="lazy" alt="قبل" src="${esc(t.beforeUrl ?? "")}"><span>قبل</span></div><div><img loading="lazy" alt="بعد" src="${esc(t.afterUrl ?? "")}"><span>بعد</span></div></div>${t.story ? `<div class="m">${esc(t.story)}</div>` : ""}</div>`).join("")}` : ""}
${brand.reviews.length ? `<h2>آراء العملاء</h2>${brand.reviews.map((r) => `<div class="c"><div class="r">${stars(r.rating)}</div><b>${esc(r.clientName)}</b>${r.body ? `<div>${esc(r.body)}</div>` : ""}${r.coachReply ? `<div class="q">ردّ الكوتش: ${esc(r.coachReply)}</div>` : ""}</div>`).join("")}` : ""}
<div class="f">GymMate · التقييمات من عملاء اتدربوا مع الكوتش فعلاً، والتحوّلات منشورة بموافقة أصحابها</div></div></body></html>`;
    return reply.type("text/html; charset=utf-8").header("cache-control", "public, max-age=600").send(html);
  });
};
