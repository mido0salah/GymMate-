import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { ApiError, badRequest, forbidden, notFound } from "../lib/errors.js";
import type { EventHub } from "../lib/events.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { BUCKETS, type ObjectStorage } from "../lib/storage.js";
import { Uuid, errorResponses } from "./schemas.js";

const ConversationOut = z.object({
  id: z.string(), kind: z.string(), coachClientId: z.string().nullable(), title: z.string(), otherUserIds: z.array(z.string()),
  lastMessage: z.string().nullable(), lastMessageAt: z.date().nullable(), unread: z.number(), canWrite: z.boolean(),
});
const AttachmentOut = z.object({ kind: z.enum(["voice", "image", "video"]), contentType: z.string(), bytes: z.number(), durationS: z.number().nullable(), url: z.string().nullable() });
const MessageOut = z.object({
  id: z.string(), conversationId: z.string(), senderId: z.string().nullable(), clientId: z.string(), body: z.string(), attachment: AttachmentOut.nullable(), createdAt: z.date(),
});
type MessageRow = {
  id: string; conversation_id: string; sender_id: string | null; client_id: string; body: string; created_at: Date;
  attachment_kind: "voice" | "image" | "video" | null; attachment_path: string | null; attachment_mime: string | null; attachment_bytes: number | null; duration_s: number | null;
};
const MEDIA = BUCKETS.chatMedia;
const MEDIA_EXT: Record<string, string> = {
  "audio/mp4": "m4a", "audio/aac": "aac", "audio/mpeg": "mp3", "audio/ogg": "ogg", "audio/webm": "weba", "audio/wav": "wav",
  "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm",
};
const KIND_OF = (mime: string) => (mime.startsWith("audio/") ? "voice" : mime.startsWith("image/") ? "image" : "video") as "voice" | "image" | "video";
const MEDIA_TTL = 3600;
/** What a push or the chat list shows for a message without text. */
export const attachmentLabel = (kind: string | null) => (kind === "voice" ? "🎤 Voice note" : kind === "video" ? "🎥 Video" : kind === "image" ? "📷 Photo" : "");

export const chatRoutes: FastifyPluginAsyncZod<{ db: Db; events: EventHub | null; storage: ObjectStorage | null }> = async (app, { db, events, storage }) => {
  app.addHook("onRequest", app.authenticate);

  const toMessage = async (m: MessageRow) => ({
    id: m.id, conversationId: m.conversation_id, senderId: m.sender_id, clientId: m.client_id, body: m.body, createdAt: m.created_at,
    attachment: m.attachment_kind && m.attachment_path
      ? {
          kind: m.attachment_kind, contentType: m.attachment_mime ?? "", bytes: m.attachment_bytes ?? 0, durationS: m.duration_s,
          url: storage ? await storage.createDownloadUrl(MEDIA.id, m.attachment_path, MEDIA_TTL).catch(() => null) : null,
        }
      : null,
  });
  // Open event streams are closed on shutdown so the server can stop cleanly.
  const streams = new Set<import("node:http").ServerResponse>();
  app.addHook("preClose", async () => {
    for (const s of streams) s.end();
  });

  const membership = async (conversationId: string, userId: string) => {
    const m = await db.selectFrom("conversation_members").selectAll().where("conversation_id", "=", conversationId).where("user_id", "=", userId).executeTakeFirst();
    if (!m) throw notFound("Conversation");
    return m;
  };

  /**
   * A push to the other people in the conversation: at most one per
   * conversation every 10 minutes, so a burst of messages buzzes once. It's
   * saved as already read, because the chat has its own unread count.
   */
  const pushToOthers = async (conversationId: string, senderId: string, body: string) => {
    const [sender, others] = await Promise.all([
      db.selectFrom("profiles").select("display_name").where("user_id", "=", senderId).executeTakeFirst(),
      db.selectFrom("conversation_members").select("user_id").where("conversation_id", "=", conversationId).where("user_id", "<>", senderId).execute(),
    ]);
    if (others.length === 0) return;
    const name = sender?.display_name || "GymMate";
    const text = body.length > 140 ? `${body.slice(0, 139)}…` : body;
    const window = Math.floor(Date.now() / 600_000);
    await db
      .insertInto("notifications")
      .values(others.map((o) => ({
        user_id: o.user_id, type: "chat.message", title_en: name, title_ar: name, body_en: text, body_ar: text,
        data: JSON.stringify({ conversationId }), dedupe_key: `chat:${conversationId}:${window}`, read_at: new Date(),
      })))
      .onConflict((oc) => oc.columns(["user_id", "dedupe_key"]).where("dedupe_key", "is not", null).doNothing())
      .execute();
  };

  app.get(
    "/conversations",
    { schema: { tags: ["chat"], summary: "My conversations, newest first, with unread counts", response: { 200: z.object({ items: z.array(ConversationOut) }), ...errorResponses } } },
    async (req) => {
      const uid = req.user.id;
      const rows = await db
        .selectFrom("conversation_members as me")
        .innerJoin("conversations as c", "c.id", "me.conversation_id")
        .select(["c.id", "c.kind", "c.coach_client_id", "c.last_message_at", "me.can_write", "me.last_read_at"])
        .select((eb) => [
          eb.selectFrom("messages as m").select(eb.fn.countAll<string>().as("n")).whereRef("m.conversation_id", "=", "c.id")
            .whereRef("m.created_at", ">", "me.last_read_at").where("m.sender_id", "is distinct from", uid).as("unread"),
          eb.selectFrom("messages as m").select(sql<string>`case when m.body = '' then coalesce(m.attachment_kind, '') else m.body end`.as("b"))
            .whereRef("m.conversation_id", "=", "c.id").orderBy("m.created_at", "desc").limit(1).as("last_body"),
          eb.selectFrom("conversation_members as o").innerJoin("profiles as p", "p.user_id", "o.user_id")
            .select(sql<string>`string_agg(p.display_name, ', ')`.as("t")).whereRef("o.conversation_id", "=", "c.id").where("o.user_id", "<>", uid).as("title"),
          eb.selectFrom("conversation_members as o").select(sql<string[]>`array_agg(o.user_id)`.as("ids")).whereRef("o.conversation_id", "=", "c.id").where("o.user_id", "<>", uid).as("others"),
        ])
        .where("me.user_id", "=", uid)
        .orderBy(sql`c.last_message_at desc nulls last`)
        .limit(200)
        .execute();
      return {
        items: rows.map((r) => ({
          id: r.id, kind: r.kind, coachClientId: r.coach_client_id, title: r.title ?? "", otherUserIds: r.others ?? [], lastMessage: r.last_body === "voice" || r.last_body === "video" || r.last_body === "image" ? attachmentLabel(r.last_body) : r.last_body,
          lastMessageAt: r.last_message_at, unread: Number(r.unread ?? 0), canWrite: r.can_write,
        })),
      };
    },
  );

  app.get(
    "/conversations/:id/messages",
    {
      schema: {
        tags: ["chat"], summary: "Messages, newest first (cursor pagination)", params: z.object({ id: Uuid }), querystring: PageQuery,
        response: { 200: z.object({ items: z.array(MessageOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      await membership(req.params.id, req.user.id);
      const c = decodeCursor(req.query.cursor);
      let q = db.selectFrom("messages").selectAll().where("conversation_id", "=", req.params.id);
      if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("created_at", "id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await q.orderBy("created_at", "desc").orderBy("id", "desc").limit(req.query.limit + 1).execute();
      const p = page(rows, req.query.limit);
      return { items: await Promise.all(p.items.map(toMessage)), nextCursor: p.nextCursor };
    },
  );

  app.post(
    "/conversations/:id/attachments",
    {
      schema: {
        tags: ["chat"],
        summary: "Start uploading a voice note, photo or video",
        description: "PUT the file bytes to `uploadUrl`, then send a message with `attachment.path`. Files are private; messages carry a link that works for an hour.",
        params: z.object({ id: Uuid }),
        body: z.object({ contentType: z.enum(MEDIA.mime), bytes: z.number().int().min(1).max(MEDIA.maxBytes) }),
        response: { 201: z.object({ path: z.string(), uploadUrl: z.string() }), ...errorResponses },
      },
      config: { rateLimit: { max: 30, timeWindow: "1 minute" } },
    },
    async (req, reply) => {
      if (!storage) throw new ApiError(503, "storage_unavailable", "File storage isn't configured on this server");
      const m = await membership(req.params.id, req.user.id);
      if (!m.can_write) throw forbidden("This conversation is closed");
      const path = `${req.params.id}/${req.user.id}/${crypto.randomUUID()}.${MEDIA_EXT[req.body.contentType]}`;
      return reply.code(201).send({ path, uploadUrl: await storage.createUploadUrl(MEDIA.id, path) });
    },
  );

  app.post(
    "/conversations/:id/messages",
    {
      schema: {
        tags: ["chat"], summary: "Send a message (idempotent on clientId)", params: z.object({ id: Uuid }),
        body: z.object({
          clientId: Uuid,
          body: z.string().trim().max(4000).default(""),
          attachment: z.object({
            path: z.string().max(200),
            contentType: z.enum(MEDIA.mime),
            bytes: z.number().int().min(1).max(MEDIA.maxBytes),
            durationS: z.number().int().min(0).max(600).nullable().default(null),
          }).optional(),
        }),
        response: { 201: MessageOut, 200: MessageOut, ...errorResponses },
      },
      config: { rateLimit: { max: 60, timeWindow: "1 minute" } },
    },
    async (req, reply) => {
      const m = await membership(req.params.id, req.user.id);
      if (!m.can_write) throw forbidden("This conversation is closed");
      const a = req.body.attachment;
      if (!a && !req.body.body) throw badRequest("Write a message or attach a file");
      if (a) {
        if (!storage) throw new ApiError(503, "storage_unavailable", "File storage isn't configured on this server");
        if (!a.path.startsWith(`${req.params.id}/${req.user.id}/`) || a.path.includes("..")) throw badRequest("That file doesn't belong to this chat");
        if (!(await storage.createDownloadUrl(MEDIA.id, a.path, 60))) throw new ApiError(409, "upload_missing", "The file hasn't been uploaded yet");
      }
      const inserted = await db
        .insertInto("messages")
        .values({
          conversation_id: req.params.id, sender_id: req.user.id, client_id: req.body.clientId, body: req.body.body,
          ...(a && { attachment_kind: KIND_OF(a.contentType), attachment_path: a.path, attachment_mime: a.contentType, attachment_bytes: a.bytes, duration_s: a.durationS }),
        })
        .onConflict((oc) => oc.columns(["conversation_id", "sender_id", "client_id"]).doNothing())
        .returningAll()
        .executeTakeFirst();
      if (inserted) {
        await db.updateTable("conversation_members").set({ last_read_at: inserted.created_at }).where("conversation_id", "=", req.params.id).where("user_id", "=", req.user.id).execute();
        await pushToOthers(req.params.id, req.user.id, inserted.body || attachmentLabel(inserted.attachment_kind));
        return reply.code(201).send(await toMessage(inserted));
      }
      const existing = await db.selectFrom("messages").selectAll().where("conversation_id", "=", req.params.id).where("sender_id", "=", req.user.id)
        .where("client_id", "=", req.body.clientId).executeTakeFirstOrThrow();
      return reply.code(200).send(await toMessage(existing));
    },
  );

  app.post(
    "/conversations/:id/read",
    { schema: { tags: ["chat"], summary: "Mark everything up to now as read", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await membership(req.params.id, req.user.id);
      await db.updateTable("conversation_members").set({ last_read_at: sql`now()` }).where("conversation_id", "=", req.params.id).where("user_id", "=", req.user.id).execute();
      return reply.code(204).send(null);
    },
  );

  app.get(
    "/events",
    {
      schema: {
        tags: ["chat"],
        summary: "Server-sent events stream for the signed-in user",
        description: "Events: `ready`, `message.created`, `program.updated`, `checkin.replied`, `coach.link_updated`, and a `ping` comment every 25s.",
      },
    },
    async (req, reply) => {
      if (!events) return reply.code(503).send({ error: { code: "realtime_unavailable", message: "Real-time updates aren't enabled" } });
      reply.hijack();
      const res = reply.raw;
      res.writeHead(200, {
        "content-type": "text/event-stream",
        "cache-control": "no-cache, no-transform",
        connection: "keep-alive",
        "x-accel-buffering": "no",
        "x-request-id": String(req.id),
      });
      const send = (type: string, data: unknown) => res.write(`event: ${type}\ndata: ${JSON.stringify(data)}\n\n`);
      streams.add(res);
      send("ready", { userId: req.user.id });
      const unsub = events.subscribe(req.user.id, (e) => {
        const { userIds: _omit, ...rest } = e;
        send(e.type, rest);
      });
      const ping = setInterval(() => res.write(": ping\n\n"), 25_000);
      req.raw.on("close", () => {
        clearInterval(ping);
        unsub();
        streams.delete(res);
      });
    },
  );
};
