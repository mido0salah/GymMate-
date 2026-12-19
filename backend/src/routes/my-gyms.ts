import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { notify } from "../services/payments.js";
import { audit } from "../lib/audit.js";
import { conflict, notFound } from "../lib/errors.js";
import { distanceM, memberToken, parseBranchCode } from "../lib/qr.js";
import { localDate, recordCheckIn } from "../services/memberships.js";
import { MembershipOut, toMembership } from "./gym-ops.js";
import { Uuid, errorResponses } from "./schemas.js";

const MyGymOut = z.object({
  memberId: z.string(), gymId: z.string(), gymName: z.string(), logoUrl: z.string().nullable(), brandColor: z.string().nullable(), tagline: z.string(), fullName: z.string(), current: MembershipOut.nullable(), upcoming: MembershipOut.nullable(),
  visitsThisMonth: z.number(),
});

/** The member's side of gyms: link with a code, show the QR, scan the branch. */
export const myGymRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string }> = async (app, { db, qrSecret }) => {
  app.addHook("onRequest", app.authenticate);

  const mine = async (userId: string) => {
    const t = localDate();
    const members = await db.selectFrom("gym_members as gm").innerJoin("gyms as g", "g.id", "gm.gym_id")
      .select(["gm.id", "gm.gym_id", "g.name", "g.logo_url", "g.brand_color", "g.tagline", "gm.full_name"])
      .select((eb) => eb.selectFrom("check_ins as c").select((e) => e.fn.countAll<string>().as("n")).whereRef("c.member_id", "=", "gm.id").where("c.result", "=", "ok")
        .where(sql<boolean>`c.created_at >= date_trunc('month', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo'`).as("visits"))
      .where("gm.user_id", "=", userId).where("gm.status", "=", "active").execute();
    const out = [];
    for (const m of members) {
      const ms = await db.selectFrom("memberships as m").innerJoin("membership_plans as p", "p.id", "m.plan_id")
        .select(["m.id", "m.plan_id", "p.name_en", "p.name_ar", "m.status", "m.starts_on", "m.ends_on", "m.price", "m.amount_paid", "m.visits_used", "m.visit_limit",
          "m.max_freeze_days", "m.freeze_days_used", "m.frozen_on", "m.freeze_until", "m.list_price", "m.discount", "m.balance_due_on"])
        .where("m.member_id", "=", m.id).orderBy("m.starts_on", "desc").limit(3).execute();
      const current = ms.find((x) => ["active", "frozen", "suspended"].includes(x.status)) ?? ms.find((x) => x.status !== "pending") ?? null;
      const upcoming = ms.find((x) => x.status === "pending") ?? null;
      out.push({
        memberId: m.id, gymId: m.gym_id, gymName: m.name, logoUrl: m.logo_url, brandColor: m.brand_color, tagline: m.tagline, fullName: m.full_name,
        current: current ? toMembership(current, t) : null, upcoming: upcoming ? toMembership(upcoming, t) : null, visitsThisMonth: Number(m.visits ?? 0),
      });
    }
    return out;
  };

  app.get("/me/gyms", { schema: { tags: ["my gyms"], summary: "My gym memberships", response: { 200: z.object({ items: z.array(MyGymOut) }) } } }, async (req) => ({ items: await mine(req.user.id) }));

  app.post(
    "/me/gyms/join",
    {
      schema: {
        tags: ["my gyms"], summary: "Link my account to my gym membership with the code from the desk",
        body: z.object({ code: z.string().trim().toUpperCase().regex(/^[A-Z2-9]{8}$/) }),
        response: { 200: MyGymOut, ...errorResponses },
      },
      config: { rateLimit: { max: 10, timeWindow: "10 minutes" } },
    },
    async (req) => {
      const linked = await db.transaction().execute(async (tx) => {
        const m = await tx.selectFrom("gym_members").select(["id", "user_id", "gym_id", "status"]).where("join_code", "=", req.body.code).forUpdate().executeTakeFirst();
        if (!m || m.status === "removed") throw notFound("Code");
        if (m.user_id && m.user_id !== req.user.id) throw conflict("This code is already linked to another account. Ask the gym for help.");
        const other = await tx.selectFrom("gym_members").select("id").where("gym_id", "=", m.gym_id).where("user_id", "=", req.user.id).where("id", "<>", m.id).executeTakeFirst();
        if (other) throw conflict("Your account is already linked to another member at this gym");
        await tx.updateTable("gym_members").set({ user_id: req.user.id }).where("id", "=", m.id).execute();
        const gym = await tx.selectFrom("gyms").select("name").where("id", "=", m.gym_id).executeTakeFirstOrThrow();
        await notify(tx, req.user.id, {
          type: "gym.welcome", titleEn: `Welcome to ${gym.name} 💪`, titleAr: `أهلاً بيك في ${gym.name} 💪`,
          bodyEn: "Your membership is now in the app: check in with your QR and track your visits.",
          bodyAr: "اشتراكك بقى في الأبلكيشن: ادخل بالكود بتاعك وتابع زياراتك.",
          data: { gymId: m.gym_id }, dedupeKey: `gym.welcome:${m.id}`,
        });
        await audit(tx, req.auditCtx, { action: "member.linked_account", entityType: "gym_member", entityId: m.id, gymId: m.gym_id });
        return m.id;
      });
      const found = (await mine(req.user.id)).find((x) => x.memberId === linked);
      if (!found) throw notFound("Membership");
      return found;
    },
  );

  app.get(
    "/me/gyms/:memberId/qr",
    {
      schema: {
        tags: ["my gyms"], summary: "My check-in QR (changes every 30 seconds; refresh before expiresAt)",
        params: z.object({ memberId: Uuid }), response: { 200: z.object({ token: z.string(), expiresAt: z.date() }), ...errorResponses },
      },
    },
    async (req) => {
      const m = await db.selectFrom("gym_members").select("id").where("id", "=", req.params.memberId).where("user_id", "=", req.user.id).where("status", "=", "active").executeTakeFirst();
      if (!m) throw notFound("Membership");
      return memberToken(qrSecret, m.id);
    },
  );

  app.post(
    "/me/check-in",
    {
      schema: {
        tags: ["my gyms"], summary: "Check in by scanning the branch's QR",
        description: "If the branch has a location, the phone must send its position and be within the branch radius.",
        body: z.object({
          code: z.string().trim().max(200),
          latitude: z.number().min(-90).max(90).optional(),
          longitude: z.number().min(-180).max(180).optional(),
          accuracyM: z.number().min(0).max(10_000).optional(),
          device: z.object({ platform: z.string().max(20).optional(), model: z.string().max(60).optional(), appVersion: z.string().max(20).optional() }).strict().default({}),
        }),
        response: {
          200: z.object({
            id: z.string(), at: z.date(), result: z.string(), memberId: z.string().nullable(), memberName: z.string().nullable(), gymName: z.string().nullable(),
            membership: z.object({ id: z.string(), status: z.string(), endsOn: z.string(), daysLeft: z.number(), visitsLeft: z.number().nullable() }).nullable(),
          }),
          ...errorResponses,
        },
      },
      config: { rateLimit: { max: 20, timeWindow: "1 minute" } },
    },
    async (req) => {
      const parsed = parseBranchCode(req.body.code);
      const branch = parsed
        ? await db.selectFrom("gym_branches as b").innerJoin("gyms as g", "g.id", "b.gym_id")
            .select(["b.id", "b.gym_id", "b.qr_secret", "b.latitude", "b.longitude", "b.checkin_radius_m", "b.status", "g.name"])
            .where("b.id", "=", parsed.branchId).executeTakeFirst()
        : undefined;
      if (!branch || branch.status !== "active" || branch.qr_secret !== parsed!.secret) throw notFound("Branch code");
      const member = await db.selectFrom("gym_members").select("id").where("gym_id", "=", branch.gym_id).where("user_id", "=", req.user.id).where("status", "<>", "removed").executeTakeFirst();
      if (!member) throw notFound("Membership at this gym");
      const b = req.body;
      let forced: "too_far" | undefined;
      const device: Record<string, unknown> = { ...b.device };
      if (branch.latitude !== null && branch.longitude !== null) {
        if (b.latitude === undefined || b.longitude === undefined) forced = "too_far";
        else {
          const d = distanceM(b.latitude, b.longitude, branch.latitude, branch.longitude);
          device.distanceM = Math.round(d);
          device.accuracyM = b.accuracyM ?? null;
          // Allow for GPS error, capped so a vague fix can't stretch the radius.
          if (d > branch.checkin_radius_m + Math.min(b.accuracyM ?? 0, 100)) forced = "too_far";
        }
      }
      const r = await db.transaction().execute((tx) =>
        recordCheckIn(tx, { gymId: branch.gym_id, branchId: branch.id, memberId: member.id, method: "branch_qr", device, staffUserId: null, ...(forced && { forced }), today: localDate() }),
      );
      return { ...r, gymName: branch.name };
    },
  );

  // -------------------------------------------------------- notifications
  const NotificationOut = z.object({ id: z.string(), type: z.string(), title: z.string(), body: z.string(), data: z.unknown(), read: z.boolean(), createdAt: z.date() });
  app.get(
    "/me/notifications",
    { schema: { tags: ["notifications"], querystring: z.object({ lang: z.enum(["ar", "en"]).default("ar") }), response: { 200: z.object({ items: z.array(NotificationOut), unread: z.number() }) } } },
    async (req) => {
      // Chat pushes live in the chat, not in this list.
      const rows = await db.selectFrom("notifications").selectAll().where("user_id", "=", req.user.id).where("type", "<>", "chat.message").orderBy("created_at", "desc").limit(50).execute();
      const ar = req.query.lang === "ar";
      return {
        items: rows.map((n) => ({ id: n.id, type: n.type, title: ar ? n.title_ar : n.title_en, body: ar ? n.body_ar : n.body_en, data: n.data, read: n.read_at !== null, createdAt: n.created_at })),
        unread: rows.filter((n) => n.read_at === null).length,
      };
    },
  );
  app.post(
    "/me/notifications/read",
    { schema: { tags: ["notifications"], summary: "Mark all as read", response: { 204: z.null() } } },
    async (req, reply) => {
      await db.updateTable("notifications").set({ read_at: new Date() }).where("user_id", "=", req.user.id).where("read_at", "is", null).execute();
      return reply.code(204).send(null);
    },
  );
};
