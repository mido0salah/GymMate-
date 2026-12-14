import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { FastifyRequest } from "fastify";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, forbidden, notFound } from "../lib/errors.js";
import { evaluateFlags } from "../lib/flags.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses } from "./schemas.js";

/** Reports from this many different people hide a post or comment until a moderator looks. */
export const AUTO_HIDE_REPORTS = 3;
const POSTS_PER_DAY = 20;
const COMMENTS_PER_DAY = 200;
const LINK = /(https?:\/\/|www\.)\S+/i;

const Attachment = z
  .object({
    title: z.string().trim().min(1).max(120),
    durationMin: z.number().int().min(0).max(600).optional(),
    exercises: z.number().int().min(0).max(100).optional(),
    sets: z.number().int().min(0).max(500).optional(),
    volumeKg: z.number().min(0).max(1_000_000).optional(),
    exercise: z.string().trim().max(80).optional(),
    weightKg: z.number().min(0).max(1000).optional(),
    reps: z.number().int().min(0).max(1000).optional(),
    change: z.string().trim().max(60).optional(),
  })
  .strict();

const PostIn = z.object({
  kind: z.enum(["text", "workout", "record", "progress"]).default("text"),
  body: z.string().trim().max(2000).default(""),
  attachment: Attachment.optional(),
  gymId: Uuid.nullable().default(null),
});

const Author = z.object({ id: z.string(), name: z.string(), isCoach: z.boolean() });
const PostOut = z.object({
  id: z.string(), author: Author, gymId: z.string().nullable(), gymName: z.string().nullable(), kind: z.string(), body: z.string(), attachment: z.unknown().nullable(),
  likeCount: z.number(), commentCount: z.number(), likedByMe: z.boolean(), mine: z.boolean(), status: z.string(), createdAt: z.date(),
});
const CommentOut = z.object({ id: z.string(), postId: z.string(), author: Author, body: z.string(), mine: z.boolean(), createdAt: z.date() });
const ProfileOut = z.object({
  id: z.string(), name: z.string(), isCoach: z.boolean(), followers: z.number(), following: z.number(), posts: z.number(), followedByMe: z.boolean(), blockedByMe: z.boolean(), me: z.boolean(),
});
const ReportOut = z.object({
  id: z.string(), targetType: z.string(), targetId: z.string(), reason: z.string(), note: z.string(), status: z.string(), reports: z.number(),
  reporterName: z.string(), preview: z.string(), targetStatus: z.string().nullable(), authorId: z.string().nullable(), createdAt: z.date(),
});

const noLinks = (text: string) => {
  if (LINK.test(text)) throw new ApiError(400, "links_not_allowed", "Links aren't allowed in posts and comments");
};

export const communityRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const isOn = async (req: FastifyRequest) => {
    const [flags, rules] = await Promise.all([
      db.selectFrom("feature_flags").select(["key", "enabled"]).where("key", "=", "community").execute(),
      db.selectFrom("feature_flag_rules").selectAll().where("flag_key", "=", "community").execute(),
    ]);
    return evaluateFlags(flags, rules, { userId: req.user.id, country: req.user.country, gymIds: req.authz.gymIds(), cohorts: req.user.cohorts, appVersion: (req.headers["x-app-version"] as string | undefined) ?? null })["community"] ?? false;
  };
  const open = async (req: FastifyRequest) => {
    if (!(await isOn(req))) throw new ApiError(403, "community_closed", "The community isn't open yet");
  };

  /** Gyms whose members-only posts this user can see: staff roles plus active memberships. */
  const myGyms = async (req: FastifyRequest) => {
    const rows = await db.selectFrom("gym_members").select("gym_id").where("user_id", "=", req.user.id).where("status", "=", "active").execute();
    return [...new Set([...req.authz.gymIds(), ...rows.map((r) => r.gym_id)])];
  };
  const blockedWith = (userId: string) =>
    sql<string>`(SELECT blocked_id FROM user_blocks WHERE blocker_id = ${userId} UNION SELECT blocker_id FROM user_blocks WHERE blocked_id = ${userId})`;
  const coachIds = (ids: string[]) =>
    ids.length
      ? db.selectFrom("coach_profiles").select("user_id").where("user_id", "in", ids).where("status", "=", "published").where("verified_at", "is not", null).execute().then((r) => new Set(r.map((x) => x.user_id)))
      : Promise.resolve(new Set<string>());

  const postBase = (me: string) =>
    db.selectFrom("posts as p")
      .innerJoin("profiles as pr", "pr.user_id", "p.author_user_id")
      .leftJoin("gyms as g", "g.id", "p.gym_id")
      .select(["p.id", "p.author_user_id", "pr.display_name", "p.gym_id", "g.name as gym_name", "p.kind", "p.body", "p.attachment", "p.like_count", "p.comment_count", "p.status", "p.created_at"])
      .select((eb) => eb.exists(eb.selectFrom("post_likes as l").select("l.user_id").whereRef("l.post_id", "=", "p.id").where("l.user_id", "=", me)).as("liked"));
  type PostRow = Awaited<ReturnType<ReturnType<typeof postBase>["execute"]>>[number];
  const toPosts = async (rows: PostRow[], me: string) => {
    const coaches = await coachIds([...new Set(rows.map((r) => r.author_user_id))]);
    return rows.map((r) => ({
      id: r.id, author: { id: r.author_user_id, name: r.display_name, isCoach: coaches.has(r.author_user_id) }, gymId: r.gym_id, gymName: r.gym_name ?? null, kind: r.kind, body: r.body,
      attachment: r.attachment ?? null, likeCount: r.like_count, commentCount: r.comment_count, likedByMe: Boolean(r.liked), mine: r.author_user_id === me, status: r.status, createdAt: r.created_at,
    }));
  };

  /** A post this user may see, or 404 (hidden from others, other gyms' posts, blocked people). */
  const visiblePost = async (req: FastifyRequest, id: string) => {
    const me = req.user.id;
    const p = await postBase(me).where("p.id", "=", id).where("p.author_user_id", "not in", blockedWith(me)).executeTakeFirst();
    if (!p || p.status === "removed" || (p.status === "hidden" && p.author_user_id !== me)) throw notFound("Post");
    if (p.gym_id && p.author_user_id !== me && !(await myGyms(req)).includes(p.gym_id)) throw notFound("Post");
    return p;
  };

  // ------------------------------------------------------------------ status
  app.get("/community/status", { schema: { tags: ["community"], summary: "Is the community open for me", response: { 200: z.object({ open: z.boolean(), gyms: z.array(z.object({ id: z.string(), name: z.string() })) }) } } }, async (req) => {
    const ids = await myGyms(req);
    const gyms = ids.length ? await db.selectFrom("gyms").select(["id", "name"]).where("id", "in", ids).orderBy("name").execute() : [];
    return { open: await isOn(req), gyms };
  });

  // ------------------------------------------------------------------ feed
  app.get(
    "/community/feed",
    {
      schema: {
        tags: ["community"], summary: "Posts, newest first",
        querystring: PageQuery.extend({ scope: z.enum(["all", "following", "gym", "user"]).default("all"), gymId: Uuid.optional(), userId: Uuid.optional() }),
        response: { 200: z.object({ items: z.array(PostOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      await open(req);
      const me = req.user.id;
      const { scope, limit } = req.query;
      const cursor = decodeCursor(req.query.cursor);
      const gyms = await myGyms(req);
      let q = postBase(me)
        .where("p.author_user_id", "not in", blockedWith(me))
        .where((eb) => eb.or([eb("p.status", "=", "visible"), eb.and([eb("p.status", "=", "hidden"), eb("p.author_user_id", "=", me)])]))
        .where((eb) => (gyms.length ? eb.or([eb("p.gym_id", "is", null), eb("p.gym_id", "in", gyms), eb("p.author_user_id", "=", me)]) : eb.or([eb("p.gym_id", "is", null), eb("p.author_user_id", "=", me)])));
      if (scope === "following")
        q = q.where((eb) => eb.or([eb("p.author_user_id", "=", me), eb("p.author_user_id", "in", eb.selectFrom("follows").select("followee_id").where("follower_id", "=", me))]));
      if (scope === "gym") {
        if (!req.query.gymId) throw badRequest("gymId is required");
        if (!gyms.includes(req.query.gymId)) throw forbidden("You're not a member of this gym");
        q = q.where("p.gym_id", "=", req.query.gymId);
      }
      if (scope === "user") {
        if (!req.query.userId) throw badRequest("userId is required");
        q = q.where("p.author_user_id", "=", req.query.userId);
      }
      if (cursor) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("p.created_at", "p.id"), "<", tuple(new Date(cursor.createdAt), cursor.id)));
      const rows = await q.orderBy("p.created_at", "desc").orderBy("p.id", "desc").limit(limit + 1).execute();
      const pg = page(rows, limit);
      return { items: await toPosts(pg.items, me), nextCursor: pg.nextCursor };
    },
  );

  // ------------------------------------------------------------------ posts
  app.post("/community/posts", { schema: { tags: ["community"], summary: "Share a post", body: PostIn, response: { 201: PostOut, ...errorResponses, 429: errorResponses[400] } } }, async (req, reply) => {
    await open(req);
    const me = req.user.id;
    const b = req.body;
    if (!b.body && !b.attachment) throw badRequest("Write something or attach a workout");
    if (b.kind !== "text" && !b.attachment) throw badRequest("This kind of post needs its summary");
    noLinks(b.body);
    if (b.gymId && !(await myGyms(req)).includes(b.gymId)) throw forbidden("You're not a member of this gym");
    const today = await db.selectFrom("posts").select((eb) => eb.fn.countAll<string>().as("n")).where("author_user_id", "=", me).where("created_at", ">", sql<Date>`now() - interval '1 day'`).executeTakeFirstOrThrow();
    if (Number(today.n) >= POSTS_PER_DAY) throw new ApiError(429, "rate_limited", "That's a lot of posts today. Try again tomorrow");
    const id = await db.transaction().execute(async (tx) => {
      const row = await tx.insertInto("posts").values({ author_user_id: me, gym_id: b.gymId, kind: b.kind, body: b.body, attachment: b.attachment ? JSON.stringify(b.attachment) : null }).returning("id").executeTakeFirstOrThrow();
      await audit(tx, req.auditCtx, { action: "post.create", entityType: "post", entityId: row.id, gymId: b.gymId });
      return row.id;
    });
    const p = await postBase(me).where("p.id", "=", id).executeTakeFirstOrThrow();
    return reply.code(201).send((await toPosts([p], me))[0]!);
  });

  app.get("/community/posts/:id", { schema: { tags: ["community"], summary: "One post", params: z.object({ id: Uuid }), response: { 200: PostOut, ...errorResponses } } }, async (req) => {
    await open(req);
    return (await toPosts([await visiblePost(req, req.params.id)], req.user.id))[0]!;
  });

  app.delete("/community/posts/:id", { schema: { tags: ["community"], summary: "Delete my post (or moderate)", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } }, async (req, reply) => {
    const p = await db.selectFrom("posts").select(["id", "author_user_id", "status"]).where("id", "=", req.params.id).executeTakeFirst();
    if (!p || p.status === "removed") throw notFound("Post");
    const moderator = req.authz.canPlatform("platform.moderate");
    if (p.author_user_id !== req.user.id && !moderator) throw notFound("Post");
    await db.transaction().execute(async (tx) => {
      if (p.author_user_id === req.user.id) await tx.deleteFrom("posts").where("id", "=", p.id).execute();
      else await tx.updateTable("posts").set({ status: "removed" }).where("id", "=", p.id).execute();
      await audit(tx, req.auditCtx, { action: p.author_user_id === req.user.id ? "post.delete" : "post.remove", entityType: "post", entityId: p.id });
    });
    return reply.code(204).send(null);
  });

  // ------------------------------------------------------------------ likes
  const setLike = async (req: FastifyRequest, postId: string, on: boolean) => {
    await open(req);
    const me = req.user.id;
    const p = await visiblePost(req, postId);
    await db.transaction().execute(async (tx) => {
      if (on) {
        const ins = await tx.insertInto("post_likes").values({ post_id: p.id, user_id: me }).onConflict((oc) => oc.doNothing()).returning("post_id").executeTakeFirst();
        if (!ins) return;
        await tx.updateTable("posts").set((eb) => ({ like_count: eb("like_count", "+", 1) })).where("id", "=", p.id).execute();
        if (p.author_user_id !== me) {
          const who = await tx.selectFrom("profiles").select("display_name").where("user_id", "=", me).executeTakeFirst();
          await notify(tx, p.author_user_id, {
            type: "community.like", titleEn: `${who?.display_name ?? "Someone"} liked your post`, titleAr: `${who?.display_name ?? "حد"} عمل لايك على بوستك`,
            data: { postId: p.id }, dedupeKey: `like:${p.id}:${me}`,
          });
        }
      } else {
        const del = await tx.deleteFrom("post_likes").where("post_id", "=", p.id).where("user_id", "=", me).returning("post_id").executeTakeFirst();
        if (del) await tx.updateTable("posts").set((eb) => ({ like_count: sql<number>`greatest(${eb.ref("like_count")} - 1, 0)` })).where("id", "=", p.id).execute();
      }
    });
    return (await toPosts([await postBase(me).where("p.id", "=", p.id).executeTakeFirstOrThrow()], me))[0]!;
  };
  app.post("/community/posts/:id/like", { schema: { tags: ["community"], summary: "Like", params: z.object({ id: Uuid }), response: { 200: PostOut, ...errorResponses } } }, (req) => setLike(req, req.params.id, true));
  app.delete("/community/posts/:id/like", { schema: { tags: ["community"], summary: "Unlike", params: z.object({ id: Uuid }), response: { 200: PostOut, ...errorResponses } } }, (req) => setLike(req, req.params.id, false));

  // ------------------------------------------------------------------ comments
  app.get(
    "/community/posts/:id/comments",
    { schema: { tags: ["community"], summary: "Comments, oldest first", params: z.object({ id: Uuid }), response: { 200: z.object({ items: z.array(CommentOut) }), ...errorResponses } } },
    async (req) => {
      await open(req);
      const me = req.user.id;
      const p = await visiblePost(req, req.params.id);
      const rows = await db.selectFrom("post_comments as c").innerJoin("profiles as pr", "pr.user_id", "c.author_user_id")
        .select(["c.id", "c.post_id", "c.author_user_id", "pr.display_name", "c.body", "c.created_at", "c.status"])
        .where("c.post_id", "=", p.id).where("c.author_user_id", "not in", blockedWith(me))
        .where((eb) => eb.or([eb("c.status", "=", "visible"), eb.and([eb("c.status", "=", "hidden"), eb("c.author_user_id", "=", me)])]))
        .orderBy("c.created_at").limit(500).execute();
      const coaches = await coachIds([...new Set(rows.map((r) => r.author_user_id))]);
      return { items: rows.map((r) => ({ id: r.id, postId: r.post_id, author: { id: r.author_user_id, name: r.display_name, isCoach: coaches.has(r.author_user_id) }, body: r.body, mine: r.author_user_id === me, createdAt: r.created_at })) };
    },
  );

  app.post(
    "/community/posts/:id/comments",
    { schema: { tags: ["community"], summary: "Comment", params: z.object({ id: Uuid }), body: z.object({ body: z.string().trim().min(1).max(500) }), response: { 201: CommentOut, ...errorResponses, 429: errorResponses[400] } } },
    async (req, reply) => {
      await open(req);
      const me = req.user.id;
      noLinks(req.body.body);
      const p = await visiblePost(req, req.params.id);
      const today = await db.selectFrom("post_comments").select((eb) => eb.fn.countAll<string>().as("n")).where("author_user_id", "=", me).where("created_at", ">", sql<Date>`now() - interval '1 day'`).executeTakeFirstOrThrow();
      if (Number(today.n) >= COMMENTS_PER_DAY) throw new ApiError(429, "rate_limited", "That's a lot of comments today. Try again tomorrow");
      const c = await db.transaction().execute(async (tx) => {
        const row = await tx.insertInto("post_comments").values({ post_id: p.id, author_user_id: me, body: req.body.body }).returningAll().executeTakeFirstOrThrow();
        await tx.updateTable("posts").set((eb) => ({ comment_count: eb("comment_count", "+", 1) })).where("id", "=", p.id).execute();
        if (p.author_user_id !== me) {
          const who = await tx.selectFrom("profiles").select("display_name").where("user_id", "=", me).executeTakeFirst();
          await notify(tx, p.author_user_id, {
            type: "community.comment", titleEn: `${who?.display_name ?? "Someone"} commented on your post`, titleAr: `${who?.display_name ?? "حد"} علّق على بوستك`,
            bodyEn: req.body.body.slice(0, 120), bodyAr: req.body.body.slice(0, 120), data: { postId: p.id, commentId: row.id },
          });
        }
        return row;
      });
      const name = (await db.selectFrom("profiles").select("display_name").where("user_id", "=", me).executeTakeFirstOrThrow()).display_name;
      return reply.code(201).send({ id: c.id, postId: c.post_id, author: { id: me, name, isCoach: (await coachIds([me])).has(me) }, body: c.body, mine: true, createdAt: c.created_at });
    },
  );

  app.delete("/community/comments/:id", { schema: { tags: ["community"], summary: "Delete my comment (or one on my post)", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } }, async (req, reply) => {
    const c = await db.selectFrom("post_comments as c").innerJoin("posts as p", "p.id", "c.post_id").select(["c.id", "c.post_id", "c.author_user_id", "c.status", "p.author_user_id as post_author"]).where("c.id", "=", req.params.id).executeTakeFirst();
    if (!c || c.status === "removed") throw notFound("Comment");
    const me = req.user.id;
    if (c.author_user_id !== me && c.post_author !== me && !req.authz.canPlatform("platform.moderate")) throw notFound("Comment");
    await db.transaction().execute(async (tx) => {
      await tx.updateTable("post_comments").set({ status: "removed" }).where("id", "=", c.id).execute();
      await tx.updateTable("posts").set((eb) => ({ comment_count: sql<number>`greatest(${eb.ref("comment_count")} - 1, 0)` })).where("id", "=", c.post_id).execute();
      await audit(tx, req.auditCtx, { action: "comment.remove", entityType: "post_comment", entityId: c.id });
    });
    return reply.code(204).send(null);
  });

  // ------------------------------------------------------------------ people
  const profile = async (req: FastifyRequest, userId: string) => {
    const me = req.user.id;
    const blocked = await db.selectFrom("user_blocks").select(["blocker_id"]).where((eb) => eb.or([eb.and([eb("blocker_id", "=", me), eb("blocked_id", "=", userId)]), eb.and([eb("blocker_id", "=", userId), eb("blocked_id", "=", me)])])).execute();
    if (blocked.some((b) => b.blocker_id === userId)) throw notFound("User");
    const p = await db.selectFrom("profiles as pr").innerJoin("users as u", "u.id", "pr.user_id").select(["pr.user_id", "pr.display_name"]).where("pr.user_id", "=", userId).where("u.status", "=", "active").executeTakeFirst();
    if (!p) throw notFound("User");
    const [counts, followed] = await Promise.all([
      db.selectNoFrom((eb) => [
        eb.selectFrom("follows").select((e) => e.fn.countAll<string>().as("n")).where("followee_id", "=", userId).as("followers"),
        eb.selectFrom("follows").select((e) => e.fn.countAll<string>().as("n")).where("follower_id", "=", userId).as("following"),
        eb.selectFrom("posts").select((e) => e.fn.countAll<string>().as("n")).where("author_user_id", "=", userId).where("status", "=", "visible").as("posts"),
      ]).executeTakeFirstOrThrow(),
      db.selectFrom("follows").select("followee_id").where("follower_id", "=", me).where("followee_id", "=", userId).executeTakeFirst(),
    ]);
    return {
      id: p.user_id, name: p.display_name, isCoach: (await coachIds([userId])).has(userId), followers: Number(counts.followers), following: Number(counts.following), posts: Number(counts.posts),
      followedByMe: Boolean(followed), blockedByMe: blocked.some((b) => b.blocker_id === me), me: userId === me,
    };
  };
  app.get("/community/users/:id", { schema: { tags: ["community"], summary: "A member's public profile", params: z.object({ id: Uuid }), response: { 200: ProfileOut, ...errorResponses } } }, async (req) => {
    await open(req);
    return profile(req, req.params.id);
  });

  app.post("/community/users/:id/follow", { schema: { tags: ["community"], summary: "Follow", params: z.object({ id: Uuid }), response: { 200: ProfileOut, ...errorResponses } } }, async (req) => {
    await open(req);
    const me = req.user.id;
    if (req.params.id === me) throw badRequest("You can't follow yourself");
    const target = await profile(req, req.params.id);
    if (target.blockedByMe) throw badRequest("Unblock them first");
    await db.transaction().execute(async (tx) => {
      const ins = await tx.insertInto("follows").values({ follower_id: me, followee_id: req.params.id }).onConflict((oc) => oc.doNothing()).returning("followee_id").executeTakeFirst();
      if (!ins) return;
      const who = await tx.selectFrom("profiles").select("display_name").where("user_id", "=", me).executeTakeFirst();
      await notify(tx, req.params.id, {
        type: "community.follow", titleEn: `${who?.display_name ?? "Someone"} started following you`, titleAr: `${who?.display_name ?? "حد"} بدأ يتابعك`, data: { userId: me }, dedupeKey: `follow:${me}`,
      });
    });
    return profile(req, req.params.id);
  });
  app.delete("/community/users/:id/follow", { schema: { tags: ["community"], summary: "Unfollow", params: z.object({ id: Uuid }), response: { 200: ProfileOut, ...errorResponses } } }, async (req) => {
    await db.deleteFrom("follows").where("follower_id", "=", req.user.id).where("followee_id", "=", req.params.id).execute();
    return profile(req, req.params.id);
  });

  app.post("/community/users/:id/block", { schema: { tags: ["community"], summary: "Block: you stop seeing each other", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } }, async (req, reply) => {
    const me = req.user.id;
    if (req.params.id === me) throw badRequest("You can't block yourself");
    const exists = await db.selectFrom("users").select("id").where("id", "=", req.params.id).executeTakeFirst();
    if (!exists) throw notFound("User");
    await db.transaction().execute(async (tx) => {
      await tx.insertInto("user_blocks").values({ blocker_id: me, blocked_id: req.params.id }).onConflict((oc) => oc.doNothing()).execute();
      await tx.deleteFrom("follows").where((eb) => eb.or([eb.and([eb("follower_id", "=", me), eb("followee_id", "=", req.params.id)]), eb.and([eb("follower_id", "=", req.params.id), eb("followee_id", "=", me)])])).execute();
      await audit(tx, req.auditCtx, { action: "user.block", entityType: "user", entityId: req.params.id });
    });
    return reply.code(204).send(null);
  });
  app.delete("/community/users/:id/block", { schema: { tags: ["community"], summary: "Unblock", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } }, async (req, reply) => {
    await db.deleteFrom("user_blocks").where("blocker_id", "=", req.user.id).where("blocked_id", "=", req.params.id).execute();
    return reply.code(204).send(null);
  });
  app.get("/community/blocks", { schema: { tags: ["community"], summary: "People I blocked", response: { 200: z.object({ items: z.array(z.object({ id: z.string(), name: z.string() })) }) } } }, async (req) => {
    const rows = await db.selectFrom("user_blocks as b").innerJoin("profiles as pr", "pr.user_id", "b.blocked_id").select(["b.blocked_id", "pr.display_name"]).where("b.blocker_id", "=", req.user.id).orderBy("b.created_at", "desc").execute();
    return { items: rows.map((r) => ({ id: r.blocked_id, name: r.display_name })) };
  });

  // ------------------------------------------------------------------ reports
  app.post(
    "/community/reports",
    {
      schema: {
        tags: ["community"], summary: "Report a post, comment or person",
        body: z.object({ targetType: z.enum(["post", "comment", "user"]), targetId: Uuid, reason: z.enum(["spam", "harassment", "nudity", "hate", "dangerous_advice", "selling", "other"]), note: z.string().trim().max(500).default("") }),
        response: { 201: z.object({ id: z.string(), hidden: z.boolean() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const me = req.user.id;
      const b = req.body;
      if (b.targetType === "post") await visiblePost(req, b.targetId);
      if (b.targetType === "comment") {
        const c = await db.selectFrom("post_comments").select(["post_id", "status"]).where("id", "=", b.targetId).executeTakeFirst();
        if (!c || c.status === "removed") throw notFound("Comment");
        await visiblePost(req, c.post_id);
      }
      if (b.targetType === "user") {
        if (b.targetId === me) throw badRequest("You can't report yourself");
        if (!(await db.selectFrom("users").select("id").where("id", "=", b.targetId).executeTakeFirst())) throw notFound("User");
      }
      const out = await db.transaction().execute(async (tx) => {
        const row = await tx.insertInto("content_reports").values({ reporter_id: me, target_type: b.targetType, target_id: b.targetId, reason: b.reason, note: b.note })
          .onConflict((oc) => oc.columns(["reporter_id", "target_type", "target_id"]).doUpdateSet({ reason: b.reason, note: b.note, status: "open" })).returning("id").executeTakeFirstOrThrow();
        let hidden = false;
        if (b.targetType !== "user") {
          const n = await tx.selectFrom("content_reports").select((eb) => eb.fn.count<string>("reporter_id").distinct().as("n")).where("target_type", "=", b.targetType).where("target_id", "=", b.targetId).where("status", "=", "open").executeTakeFirstOrThrow();
          if (Number(n.n) >= AUTO_HIDE_REPORTS) {
            const table = b.targetType === "post" ? "posts" : "post_comments";
            const upd = await tx.updateTable(table).set({ status: "hidden" }).where("id", "=", b.targetId).where("status", "=", "visible").returning("id").executeTakeFirst();
            if (upd) await audit(tx, { actorUserId: null }, { action: `${b.targetType}.auto_hide`, entityType: b.targetType, entityId: b.targetId });
            hidden = true;
          }
        }
        return { id: row.id, hidden };
      });
      return reply.code(201).send(out);
    },
  );

  // ------------------------------------------------------------------ moderation
  app.get(
    "/admin/reports",
    { schema: { tags: ["admin"], summary: "Moderation queue", querystring: z.object({ status: z.enum(["open", "actioned", "dismissed"]).default("open") }), response: { 200: z.object({ items: z.array(ReportOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.moderate");
      const rows = await db.selectFrom("content_reports as r").innerJoin("profiles as pr", "pr.user_id", "r.reporter_id")
        .leftJoin("posts as p", (j) => j.onRef("p.id", "=", "r.target_id").on("r.target_type", "=", "post"))
        .leftJoin("post_comments as c", (j) => j.onRef("c.id", "=", "r.target_id").on("r.target_type", "=", "comment"))
        .leftJoin("profiles as tu", (j) => j.onRef("tu.user_id", "=", "r.target_id").on("r.target_type", "=", "user"))
        .select(["r.id", "r.target_type", "r.target_id", "r.reason", "r.note", "r.status", "r.created_at", "pr.display_name as reporter_name", "p.body as post_body", "p.status as post_status", "p.author_user_id as post_author",
          "c.body as comment_body", "c.status as comment_status", "c.author_user_id as comment_author", "tu.display_name as user_name"])
        .select((eb) => eb.selectFrom("content_reports as r2").select((e) => e.fn.countAll<string>().as("n")).whereRef("r2.target_type", "=", "r.target_type").whereRef("r2.target_id", "=", "r.target_id").where("r2.status", "=", "open").as("reports"))
        .where("r.status", "=", req.query.status).orderBy("r.created_at", "desc").limit(200).execute();
      return {
        items: rows.map((r) => ({
          id: r.id, targetType: r.target_type, targetId: r.target_id, reason: r.reason, note: r.note, status: r.status, reports: Number(r.reports ?? 0), reporterName: r.reporter_name,
          preview: (r.post_body ?? r.comment_body ?? r.user_name ?? "").slice(0, 280), targetStatus: r.post_status ?? r.comment_status ?? null, authorId: r.post_author ?? r.comment_author ?? (r.target_type === "user" ? r.target_id : null), createdAt: r.created_at,
        })),
      };
    },
  );

  app.post(
    "/admin/reports/:id/resolve",
    { schema: { tags: ["admin"], summary: "Remove, restore or dismiss", params: z.object({ id: Uuid }), body: z.object({ action: z.enum(["remove", "restore", "dismiss"]) }), response: { 200: z.object({ ok: z.literal(true), closed: z.number() }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.moderate");
      const r = await db.selectFrom("content_reports").selectAll().where("id", "=", req.params.id).executeTakeFirst();
      if (!r) throw notFound("Report");
      const { action } = req.body;
      if (r.target_type === "user" && action !== "dismiss" && action !== "remove") throw badRequest("For people: dismiss, or remove to close the reports (suspend the account from Users)");
      return db.transaction().execute(async (tx) => {
        if (r.target_type !== "user" && action !== "dismiss") {
          const table = r.target_type === "post" ? "posts" : "post_comments";
          await tx.updateTable(table).set({ status: action === "remove" ? "removed" : "visible" }).where("id", "=", r.target_id).execute();
          if (r.target_type === "comment" && action === "remove") {
            const c = await tx.selectFrom("post_comments").select("post_id").where("id", "=", r.target_id).executeTakeFirst();
            if (c) await tx.updateTable("posts").set((eb) => ({ comment_count: sql<number>`greatest(${eb.ref("comment_count")} - 1, 0)` })).where("id", "=", c.post_id).execute();
          }
        }
        const closed = await tx.updateTable("content_reports").set({ status: action === "remove" ? "actioned" : "dismissed", reviewed_by: req.user.id, reviewed_at: new Date() })
          .where("target_type", "=", r.target_type).where("target_id", "=", r.target_id).where("status", "=", "open").returning("id").execute();
        await audit(tx, req.auditCtx, { action: `report.${action}`, entityType: r.target_type, entityId: r.target_id });
        return { ok: true as const, closed: closed.length };
      });
    },
  );
};
