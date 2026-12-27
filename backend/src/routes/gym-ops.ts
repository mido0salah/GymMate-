import { randomBytes } from "node:crypto";
import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { Transaction, Updateable } from "kysely";
import type { DB, MembershipStatus, MembershipsTable } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { BUCKETS, type ObjectStorage } from "../lib/storage.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { branchCode, joinCode, verifyMemberToken } from "../lib/qr.js";
import { addDays, createMembership, daysBetween, localDate, recordCheckIn, setActor } from "../services/memberships.js";
import { linkReferral } from "../services/rewards.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";
import { crowdLevel, insideByBranch } from "../services/crowd.js";

const Money = z.number().min(0).max(1_000_000).multipleOf(0.01);
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const PayMethod = z.enum(["cash", "card", "wallet", "bank_transfer"]);
const Device = z.object({ platform: z.string().max(20).optional(), model: z.string().max(60).optional(), appVersion: z.string().max(20).optional() }).strict().default({});

export const PlanOut = z.object({
  id: z.string(), nameEn: z.string(), nameAr: z.string(), durationDays: z.number(), price: z.number(), maxFreezeDays: z.number(),
  visitLimit: z.number().nullable(), status: z.string(), sellOnline: z.boolean(),
});
export const toPlan = (p: { id: string; name_en: string; name_ar: string; duration_days: number; price: string; max_freeze_days: number; visit_limit: number | null; status: string; sell_online: boolean }) => ({
  id: p.id, nameEn: p.name_en, nameAr: p.name_ar, durationDays: p.duration_days, price: Number(p.price), maxFreezeDays: p.max_freeze_days, visitLimit: p.visit_limit, status: p.status,
  sellOnline: p.sell_online,
});

export const MembershipOut = z.object({
  id: z.string(), planId: z.string(), planNameEn: z.string(), planNameAr: z.string(), status: z.string(), startsOn: z.string(), endsOn: z.string(),
  daysLeft: z.number(), price: z.number(), amountPaid: z.number(), visitsUsed: z.number(), visitLimit: z.number().nullable(),
  maxFreezeDays: z.number(), freezeDaysUsed: z.number(), frozenOn: z.string().nullable(), freezeUntil: z.string().nullable(),
  /** Plan price at sale; `price` is that minus `discount`. */
  listPrice: z.number(), discount: z.number(),
  /** Left to pay, and when it's due (installments). */
  balance: z.number(), balanceDueOn: z.string().nullable(),
});
type MembershipRow = {
  id: string; plan_id: string; name_en: string; name_ar: string; status: string; starts_on: string; ends_on: string; price: string; amount_paid: string;
  visits_used: number; visit_limit: number | null; max_freeze_days: number; freeze_days_used: number; frozen_on: string | null; freeze_until: string | null;
  list_price: string | null; discount: string; balance_due_on: string | null;
};
export const toMembership = (m: MembershipRow, today: string) => ({
  id: m.id, planId: m.plan_id, planNameEn: m.name_en, planNameAr: m.name_ar, status: m.status, startsOn: m.starts_on, endsOn: m.ends_on,
  daysLeft: Math.max(0, daysBetween(today, m.ends_on) + 1), price: Number(m.price), amountPaid: Number(m.amount_paid), visitsUsed: m.visits_used,
  visitLimit: m.visit_limit, maxFreezeDays: m.max_freeze_days, freezeDaysUsed: m.freeze_days_used, frozenOn: m.frozen_on, freezeUntil: m.freeze_until,
  listPrice: Number(m.list_price ?? m.price), discount: Number(m.discount), balance: Math.max(0, Math.round((Number(m.price) - Number(m.amount_paid)) * 100) / 100),
  balanceDueOn: Number(m.amount_paid) < Number(m.price) ? m.balance_due_on : null,
});

const MemberOut = z.object({
  id: z.string(), fullName: z.string(), phone: z.string().nullable(), homeBranchId: z.string().nullable(), joinCode: z.string(), linked: z.boolean(),
  status: z.string(), notes: z.string(), createdAt: z.date(), current: MembershipOut.nullable(), lastCheckInAt: z.date().nullable(),
  gender: z.enum(["male", "female"]).nullable(), birthDate: z.string().nullable(), emergencyPhone: z.string().nullable(), nationalId: z.string().nullable(),
});

const Phone = z.string().regex(/^\+\d{8,15}$/);
/** Extra member details, all optional. */
const MemberDetails = z.object({
  gender: z.enum(["male", "female"]).nullable(),
  birthDate: DateStr.nullable(),
  emergencyPhone: Phone.nullable(),
  nationalId: z.string().regex(/^\d{14}$/).nullable(),
}).partial();
const detailsToRow = (b: z.infer<typeof MemberDetails>) => ({
  ...(b.gender !== undefined && { gender: b.gender }), ...(b.birthDate !== undefined && { birth_date: b.birthDate }),
  ...(b.emergencyPhone !== undefined && { emergency_phone: b.emergencyPhone }), ...(b.nationalId !== undefined && { national_id: b.nationalId }),
});

/** How a plan is sold: price changes (offer or discount) and installments. */
const SaleTerms = z.object({
  discount: Money.optional(),
  discountReason: z.string().trim().max(200).optional(),
  offerId: Uuid.optional(),
  offerCode: z.string().trim().min(3).max(20).optional(),
  dueOn: DateStr.optional(),
  redeemPoints: z.number().int().min(1).max(1_000_000).optional().describe("Reward points the member spends on this plan"),
});

const CheckInOut = z.object({
  id: z.string(), at: z.date(), result: z.string(), memberId: z.string().nullable(), memberName: z.string().nullable(),
  /** Short-lived link to the member's photo, so the desk can check the face. */
  photoUrl: z.string().nullable().optional(),
  membership: z.object({ id: z.string(), status: z.string(), endsOn: z.string(), daysLeft: z.number(), visitsLeft: z.number().nullable() }).nullable(),
});

const GymParams = z.object({ gymId: Uuid });

export const gymOpsRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string; storage?: ObjectStorage | null }> = async (app, { db, qrSecret, storage = null }) => {
  const photoBucket = BUCKETS.memberPhotos.id;
  const photoUrl = async (path: string | null | undefined) => (path && storage ? storage.createDownloadUrl(photoBucket, path, 600, { width: 480, height: 480 }) : null);
  const photoOf = async (memberId: string | null) => {
    if (!memberId || !storage) return null;
    const r = await db.selectFrom("gym_members").select("photo_path").where("id", "=", memberId).executeTakeFirst();
    return photoUrl(r?.photo_path);
  };
  app.addHook("onRequest", app.authenticate);

  const gymOf = async (gymId: string) => {
    const g = await db.selectFrom("gyms").select(["id", "name", "status"]).where("id", "=", gymId).executeTakeFirst();
    if (!g) throw notFound("Gym");
    return g;
  };
  const today = () => localDate();

  /** Running membership first, else the latest, joined with its plan name. */
  const membershipQuery = () =>
    db
      .selectFrom("memberships as m")
      .innerJoin("membership_plans as p", "p.id", "m.plan_id")
      .select(["m.id", "m.plan_id", "p.name_en", "p.name_ar", "m.status", "m.starts_on", "m.ends_on", "m.price", "m.amount_paid", "m.visits_used",
        "m.visit_limit", "m.max_freeze_days", "m.freeze_days_used", "m.frozen_on", "m.freeze_until", "m.member_id", "m.list_price", "m.discount", "m.balance_due_on"]);

  const currentFor = async (memberIds: string[]) => {
    if (!memberIds.length) return new Map<string, MembershipRow>();
    const rows = await membershipQuery()
      .distinctOn("m.member_id")
      .where("m.member_id", "in", memberIds)
      .orderBy("m.member_id")
      .orderBy(sql`case m.status when 'active' then 0 when 'frozen' then 1 when 'suspended' then 2 when 'pending' then 3 else 4 end`)
      .orderBy("m.ends_on", "desc")
      .execute();
    return new Map(rows.map((r) => [r.member_id, r]));
  };

  const toMember = (
    m: {
      id: string; full_name: string; phone: string | null; home_branch_id: string | null; join_code: string; user_id: string | null; status: string; notes: string; created_at: Date; last_check_in: Date | null;
      gender: "male" | "female" | null; birth_date: string | null; emergency_phone: string | null; national_id: string | null;
    },
    cur: MembershipRow | undefined,
  ) => ({
    id: m.id, fullName: m.full_name, phone: m.phone, homeBranchId: m.home_branch_id, joinCode: m.join_code, linked: m.user_id !== null, status: m.status,
    notes: m.notes, createdAt: m.created_at, current: cur ? toMembership(cur, today()) : null, lastCheckInAt: m.last_check_in,
    gender: m.gender, birthDate: m.birth_date, emergencyPhone: m.emergency_phone, nationalId: m.national_id,
  });

  const memberBase = (gymId: string) =>
    db
      .selectFrom("gym_members as gm")
      .select(["gm.id", "gm.full_name", "gm.phone", "gm.home_branch_id", "gm.join_code", "gm.user_id", "gm.status", "gm.notes", "gm.created_at", "gm.gender", "gm.birth_date", "gm.emergency_phone", "gm.national_id"])
      .select((eb) =>
        eb.selectFrom("check_ins as c").select((e) => e.fn.max("c.created_at").as("x")).whereRef("c.member_id", "=", "gm.id").where("c.result", "=", "ok").as("last_check_in"),
      )
      .where("gm.gym_id", "=", gymId);

  const loadMember = async (gymId: string, memberId: string) => {
    const m = await memberBase(gymId).where("gm.id", "=", memberId).where("gm.status", "<>", "removed").executeTakeFirst();
    if (!m) throw notFound("Member");
    return toMember(m, (await currentFor([m.id])).get(m.id));
  };

  // ---------------------------------------------------------------- plans
  app.get(
    "/gyms/:gymId/plans",
    { schema: { tags: ["gym plans"], params: GymParams, querystring: z.object({ all: z.coerce.boolean().default(false) }), response: { 200: z.object({ items: z.array(PlanOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requireScope("member.read", req.params.gymId);
      let q = db.selectFrom("membership_plans").selectAll().where("gym_id", "=", req.params.gymId);
      if (!req.query.all) q = q.where("status", "=", "active");
      return { items: (await q.orderBy("duration_days").orderBy("price").execute()).map(toPlan) };
    },
  );

  const PlanIn = z.object({
    nameEn: z.string().trim().min(2).max(80), nameAr: z.string().trim().min(2).max(80), durationDays: z.number().int().min(1).max(731), price: Money,
    maxFreezeDays: z.number().int().min(0).max(180).default(0), visitLimit: z.number().int().min(1).max(1000).nullable().default(null),
    sellOnline: z.boolean().default(false),
  });

  app.post(
    "/gyms/:gymId/plans",
    { schema: { tags: ["gym plans"], params: GymParams, body: PlanIn, response: { 201: PlanOut, ...errorResponses } } },
    async (req, reply) => {
      req.authz.require("plan.manage", req.params.gymId);
      await gymOf(req.params.gymId);
      const b = req.body;
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("membership_plans").values({
          gym_id: req.params.gymId, name_en: b.nameEn, name_ar: b.nameAr, duration_days: b.durationDays, price: b.price, max_freeze_days: b.maxFreezeDays, visit_limit: b.visitLimit, sell_online: b.sellOnline,
        }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "plan.created", entityType: "membership_plan", entityId: r.id, gymId: req.params.gymId, after: b });
        return r;
      });
      return reply.code(201).send(toPlan(row));
    },
  );

  app.patch(
    "/gyms/:gymId/plans/:planId",
    {
      schema: {
        tags: ["gym plans"], summary: "Change a plan (existing memberships keep the price they were sold at)",
        params: z.object({ gymId: Uuid, planId: Uuid }), body: patchOf(PlanIn).extend({ status: z.enum(["active", "archived"]).optional() }).strict(),
        response: { 200: PlanOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.require("plan.manage", req.params.gymId);
      const b = req.body;
      const row = await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("membership_plans").selectAll().where("id", "=", req.params.planId).where("gym_id", "=", req.params.gymId).executeTakeFirst();
        if (!before) throw notFound("Plan");
        const r = await tx.updateTable("membership_plans").set({
          ...(b.nameEn !== undefined && { name_en: b.nameEn }), ...(b.nameAr !== undefined && { name_ar: b.nameAr }),
          ...(b.durationDays !== undefined && { duration_days: b.durationDays }), ...(b.price !== undefined && { price: b.price }),
          ...(b.maxFreezeDays !== undefined && { max_freeze_days: b.maxFreezeDays }), ...(b.visitLimit !== undefined && { visit_limit: b.visitLimit }),
          ...(b.status !== undefined && { status: b.status }), ...(b.sellOnline !== undefined && { sell_online: b.sellOnline }),
        }).where("id", "=", before.id).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "plan.updated", entityType: "membership_plan", entityId: r.id, gymId: req.params.gymId, before: toPlan(before), after: toPlan(r) });
        return r;
      });
      return toPlan(row);
    },
  );

  // -------------------------------------------------------------- members
  app.get(
    "/gyms/:gymId/members",
    {
      schema: {
        tags: ["gym members"], params: GymParams,
        querystring: PageQuery.extend({
          q: z.string().trim().min(1).max(60).optional(),
          filter: z.enum(["all", "active", "expiring", "expired", "frozen", "pending", "none"]).default("all"),
        }),
        response: { 200: z.object({ items: z.array(MemberOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requireScope("member.read", req.params.gymId);
      const { q, filter, limit } = req.query;
      const c = decodeCursor(req.query.cursor);
      const t = today();
      let query = memberBase(req.params.gymId).where("gm.status", "<>", "removed");
      if (q) {
        const like = `%${q.replace(/[%_\\]/g, "\\$&")}%`;
        query = query.where((eb) => eb.or([eb("gm.full_name", "ilike", like), eb("gm.phone", "like", like), eb("gm.join_code", "=", q.toUpperCase())]));
      }
      const has = (statuses: MembershipStatus[], endsBy?: string) =>
        sql<boolean>`exists (select 1 from memberships x where x.member_id = gm.id and x.status in (${sql.join(statuses)})${endsBy ? sql` and x.ends_on <= ${endsBy}::date` : sql``})`;
      if (filter === "active") query = query.where(has(["active"]));
      if (filter === "frozen") query = query.where(has(["frozen"]));
      if (filter === "pending") query = query.where(has(["pending"]));
      if (filter === "expiring") query = query.where(has(["active"], addDays(t, 7))).where(sql<boolean>`not ${has(["pending"])}`);
      if (filter === "expired") query = query.where(sql<boolean>`not ${has(["active", "frozen", "pending", "suspended"])}`).where(has(["expired", "cancelled"]));
      if (filter === "none") query = query.where(sql<boolean>`not exists (select 1 from memberships x where x.member_id = gm.id)`);
      if (c) query = query.where(({ eb, refTuple, tuple }) => eb(refTuple("gm.created_at", "gm.id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await query.orderBy("gm.created_at", "desc").orderBy("gm.id", "desc").limit(limit + 1).execute();
      const p = page(rows, limit);
      const cur = await currentFor(p.items.map((m) => m.id));
      return { items: p.items.map((m) => toMember(m, cur.get(m.id))), nextCursor: p.nextCursor };
    },
  );

  app.post(
    "/gyms/:gymId/members",
    {
      schema: {
        tags: ["gym members"], summary: "Add a member, optionally selling a plan in the same step",
        params: GymParams,
        body: MemberDetails.extend({
          fullName: z.string().trim().min(2).max(80),
          phone: Phone.nullable().default(null),
          homeBranchId: Uuid.nullable().default(null),
          notes: z.string().max(1000).default(""),
          referralCode: z.string().trim().toUpperCase().regex(/^[A-Z2-9]{6}$/).optional().describe("The code of the member who brought them"),
          membership: SaleTerms.extend({ planId: Uuid, startsOn: DateStr.optional(), amountPaid: Money, method: PayMethod.default("cash") }).optional(),
        }),
        response: { 201: MemberOut.extend({ paymentId: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("member.write", gymId);
      if (req.body.membership) {
        req.authz.requireScope("membership.write", gymId);
        if (req.body.membership.amountPaid > 0) req.authz.requireScope("payment.record", gymId);
        if (req.body.membership.discount) req.authz.requireScope("discount.give", gymId);
      }
      await gymOf(gymId);
      const b = req.body;
      const { id, paymentId } = await db.transaction().execute(async (tx) => {
        const m = await tx.insertInto("gym_members").values({
          gym_id: gymId, full_name: b.fullName, phone: b.phone, home_branch_id: b.homeBranchId, notes: b.notes, join_code: joinCode(randomBytes), created_by: req.user.id,
          ...detailsToRow(b),
        }).returning("id").executeTakeFirstOrThrow();
        let paymentId: string | null = null;
        if (b.referralCode) await linkReferral(tx, gymId, m.id, b.referralCode, req.user.id);
        if (b.membership) {
          const r = await createMembership(tx, { gymId, memberId: m.id, ...b.membership, branchId: b.homeBranchId, actorUserId: req.user.id, today: today() });
          paymentId = r.paymentId;
        }
        await audit(tx, req.auditCtx, { action: "member.created", entityType: "gym_member", entityId: m.id, gymId, after: { fullName: b.fullName, phone: b.phone } });
        return { id: m.id, paymentId };
      });
      return reply.code(201).send({ ...(await loadMember(gymId, id)), paymentId });
    },
  );

  app.get(
    "/gyms/:gymId/members/:memberId",
    {
      schema: {
        tags: ["gym members"], params: z.object({ gymId: Uuid, memberId: Uuid }),
        response: {
          200: MemberOut.extend({
            photoUrl: z.string().nullable(),
            memberships: z.array(MembershipOut),
            checkIns: z.array(z.object({ at: z.date(), branchId: z.string(), result: z.string() })),
            payments: z.array(z.object({ id: z.string(), receiptNo: z.number().nullable(), amount: z.number(), method: z.string(), at: z.date() })).nullable(),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.read", gymId);
      const m = await loadMember(gymId, memberId);
      const t = today();
      const memberships = (await membershipQuery().where("m.member_id", "=", memberId).orderBy("m.starts_on", "desc").limit(24).execute()).map((x) => toMembership(x, t));
      const checkIns = (await db.selectFrom("check_ins").select(["created_at", "branch_id", "result"]).where("member_id", "=", memberId).orderBy("created_at", "desc").limit(30).execute())
        .map((c) => ({ at: c.created_at, branchId: c.branch_id, result: c.result }));
      const payments = req.authz.scopeIn("revenue.read", gymId)
        ? (await db.selectFrom("gym_payments").select(["id", "receipt_no", "amount", "method", "created_at"]).where("member_id", "=", memberId).orderBy("created_at", "desc").limit(24).execute())
            .map((p) => ({ id: p.id, receiptNo: p.receipt_no, amount: Number(p.amount), method: p.method, at: p.created_at }))
        : null;
      return { ...m, photoUrl: await photoOf(memberId), memberships, checkIns, payments };
    },
  );

  // ---------------------------------------------------------------- member photo
  const photoStore = () => {
    if (!storage) throw new ApiError(503, "storage_unavailable", "Photo storage isn't configured on this server");
    return storage;
  };
  const PhotoParams = z.object({ gymId: Uuid, memberId: Uuid });
  const PHOTO_EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
  const liveMember = async (gymId: string, memberId: string) => {
    const m = await db.selectFrom("gym_members").select(["id", "photo_path"]).where("id", "=", memberId).where("gym_id", "=", gymId).where("status", "<>", "removed").executeTakeFirst();
    if (!m) throw notFound("Member");
    return m;
  };

  app.post(
    "/gyms/:gymId/members/:memberId/photo",
    {
      schema: {
        tags: ["gym members"], summary: "Start uploading the member's photo",
        description: "PUT the image bytes to `uploadUrl`, then call `/photo/complete` with the same `path`.",
        params: PhotoParams,
        body: z.object({ contentType: z.enum(BUCKETS.memberPhotos.mime), bytes: z.number().int().min(1).max(BUCKETS.memberPhotos.maxBytes) }).strict(),
        response: { 201: z.object({ uploadUrl: z.string(), path: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      const s = photoStore();
      await liveMember(gymId, memberId);
      const path = `${gymId}/${memberId}/${crypto.randomUUID()}.${PHOTO_EXT[req.body.contentType]}`;
      return reply.code(201).send({ uploadUrl: await s.createUploadUrl(photoBucket, path), path });
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/photo/complete",
    {
      schema: {
        tags: ["gym members"], summary: "Use the uploaded photo", params: PhotoParams,
        body: z.object({ path: z.string().max(200) }).strict(),
        response: { 200: z.object({ photoUrl: z.string() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      const s = photoStore();
      const m = await liveMember(gymId, memberId);
      if (!new RegExp(`^${gymId}/${memberId}/[0-9a-f-]{36}\\.(jpg|png|webp)$`).test(req.body.path)) throw badRequest("Unknown upload");
      const url = await photoUrl(req.body.path);
      if (!url) throw new ApiError(409, "upload_missing", "The file hasn't been uploaded yet");
      await db.updateTable("gym_members").set({ photo_path: req.body.path }).where("id", "=", memberId).execute();
      if (m.photo_path && m.photo_path !== req.body.path) await s.remove(photoBucket, [m.photo_path]).catch(() => undefined);
      await audit(db, req.auditCtx, { action: "member.photo_set", entityType: "gym_member", entityId: memberId, gymId });
      return { photoUrl: url };
    },
  );

  app.delete(
    "/gyms/:gymId/members/:memberId/photo",
    { schema: { tags: ["gym members"], summary: "Remove the member's photo", params: PhotoParams, response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      const m = await liveMember(gymId, memberId);
      if (m.photo_path) {
        await db.updateTable("gym_members").set({ photo_path: null }).where("id", "=", memberId).execute();
        if (storage) await storage.remove(photoBucket, [m.photo_path]).catch(() => undefined);
      }
      return reply.code(204).send(null);
    },
  );

  app.patch(
    "/gyms/:gymId/members/:memberId",
    {
      schema: {
        tags: ["gym members"], params: z.object({ gymId: Uuid, memberId: Uuid }),
        body: MemberDetails.extend({
          fullName: z.string().trim().min(2).max(80), phone: Phone.nullable(), homeBranchId: Uuid.nullable(),
          notes: z.string().max(1000), status: z.enum(["active", "banned", "removed"]),
        }).partial().strict(),
        response: { 200: MemberOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      if (req.body.status === "removed") req.authz.requireScope("member.delete", gymId);
      const b = req.body;
      await db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("gym_members").selectAll().where("id", "=", memberId).where("gym_id", "=", gymId).executeTakeFirst();
        if (!before || before.status === "removed") throw notFound("Member");
        await tx.updateTable("gym_members").set({
          ...(b.fullName !== undefined && { full_name: b.fullName }), ...(b.phone !== undefined && { phone: b.phone }),
          ...(b.homeBranchId !== undefined && { home_branch_id: b.homeBranchId }), ...(b.notes !== undefined && { notes: b.notes }),
          ...(b.status !== undefined && { status: b.status }), ...detailsToRow(b),
        }).where("id", "=", memberId).execute();
        await audit(tx, req.auditCtx, { action: b.status && b.status !== before.status ? `member.${b.status}` : "member.updated", entityType: "gym_member", entityId: memberId, gymId, before: { status: before.status, fullName: before.full_name }, after: b });
      });
      if (b.status === "removed") throw notFound("Member"); // gone from lists now
      return loadMember(gymId, memberId);
    },
  );

  // ---------------------------------------------------------- memberships
  app.post(
    "/gyms/:gymId/members/:memberId/memberships",
    {
      schema: {
        tags: ["memberships"], summary: "Sell or renew a plan. With one running, the new one starts the day after it ends.",
        params: z.object({ gymId: Uuid, memberId: Uuid }),
        body: SaleTerms.extend({ planId: Uuid, startsOn: DateStr.optional(), amountPaid: Money, method: PayMethod.default("cash"), branchId: Uuid.nullable().default(null) }),
        response: { 201: MembershipOut.extend({ paymentId: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("membership.write", gymId);
      if (req.body.amountPaid > 0) req.authz.requireScope("payment.record", gymId);
      if (req.body.discount) req.authz.requireScope("discount.give", gymId);
      const m = await loadMember(gymId, memberId);
      if (m.status !== "active") throw conflict(`This member is ${m.status}`);
      const t = today();
      if (req.body.startsOn && (req.body.startsOn < addDays(t, -7) || req.body.startsOn > addDays(t, 90))) throw badRequest("Start date must be within a week back and 90 days ahead");
      const row = await db.transaction().execute(async (tx) => {
        const r = await createMembership(tx, { gymId, memberId, ...req.body, actorUserId: req.user.id, today: t });
        await audit(tx, req.auditCtx, {
          action: "membership.sold", entityType: "membership", entityId: r.id, gymId,
          after: { planId: r.plan_id, status: r.status, amountPaid: req.body.amountPaid, discount: Number(r.discount), offerId: r.offer_id, dueOn: r.balance_due_on },
        });
        return r;
      });
      const out = await membershipQuery().where("m.id", "=", row.id).executeTakeFirstOrThrow();
      return reply.code(201).send({ ...toMembership(out, t), paymentId: row.paymentId });
    },
  );

  const MParams = z.object({ gymId: Uuid, membershipId: Uuid });

  /** Locks a membership of this gym and runs a status change on it. */
  const change = async (
    req: { params: { gymId: string; membershipId: string }; user: { id: string }; auditCtx: Parameters<typeof audit>[1] },
    action: string,
    fn: (m: { id: string; status: MembershipStatus; ends_on: string; frozen_on: string | null; max_freeze_days: number; freeze_days_used: number; member_id: string; price: string; amount_paid: string; starts_on: string }, tx: Transaction<DB>) => Promise<Updateable<MembershipsTable>>,
  ) => {
    const t = today();
    await db.transaction().execute(async (tx) => {
      const m = await tx.selectFrom("memberships").selectAll().where("id", "=", req.params.membershipId).where("gym_id", "=", req.params.gymId).forUpdate().executeTakeFirst();
      if (!m) throw notFound("Membership");
      await setActor(tx, req.user.id);
      const set = await fn(m, tx);
      await tx.updateTable("memberships").set(set).where("id", "=", m.id).execute();
      await audit(tx, req.auditCtx, { action, entityType: "membership", entityId: m.id, gymId: req.params.gymId, before: { status: m.status, endsOn: m.ends_on }, after: set });
    });
    return toMembership(await membershipQuery().where("m.id", "=", req.params.membershipId).executeTakeFirstOrThrow(), t);
  };

  app.post(
    "/gyms/:gymId/memberships/:membershipId/freeze",
    {
      schema: {
        tags: ["memberships"], summary: "Freeze for some days (the end date moves when it resumes)", params: MParams,
        body: z.object({ days: z.number().int().min(1).max(180), reason: z.string().max(200).default("") }),
        response: { 200: MembershipOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requireScope("membership.write", req.params.gymId);
      return change(req, "membership.frozen", async (m) => {
        if (m.status !== "active") throw conflict("Only an active membership can be frozen");
        const left = m.max_freeze_days - m.freeze_days_used;
        if (req.body.days > left) throw conflict(left > 0 ? `Only ${left} freeze days left on this plan` : "This plan has no freeze days left");
        const t = today();
        return { status: "frozen", frozen_on: t, freeze_until: addDays(t, req.body.days), status_reason: req.body.reason || "frozen" };
      });
    },
  );

  app.post(
    "/gyms/:gymId/memberships/:membershipId/unfreeze",
    { schema: { tags: ["memberships"], summary: "End a freeze early", params: MParams, response: { 200: MembershipOut, ...errorResponses } } },
    async (req) => {
      req.authz.requireScope("membership.write", req.params.gymId);
      return change(req, "membership.unfrozen", async (m) => {
        if (m.status !== "frozen" || !m.frozen_on) throw conflict("This membership isn't frozen");
        const used = Math.max(0, daysBetween(m.frozen_on, today()));
        return { status: "active", frozen_on: null, freeze_until: null, ends_on: addDays(m.ends_on, used), freeze_days_used: m.freeze_days_used + used, status_reason: "unfrozen" };
      });
    },
  );

  for (const [path, to, from, perm] of [
    ["cancel", "cancelled", ["pending", "active", "frozen", "suspended"], "membership.write"],
    ["suspend", "suspended", ["active", "frozen"], "membership.write"],
    ["reactivate", "active", ["suspended"], "membership.write"],
  ] as const) {
    app.post(
      `/gyms/:gymId/memberships/:membershipId/${path}`,
      {
        schema: {
          tags: ["memberships"], params: MParams, body: z.object({ reason: z.string().trim().min(path === "reactivate" ? 0 : 3).max(200) }),
          response: { 200: MembershipOut, ...errorResponses },
        },
      },
      async (req) => {
        req.authz.requireScope(perm, req.params.gymId);
        return change(req, `membership.${to}`, async (m) => {
          if (!(from as readonly string[]).includes(m.status)) throw conflict(`A ${m.status} membership can't be ${to === "active" ? "reactivated" : to}`);
          if (to === "active" && m.ends_on < today()) return { status: "expired", status_reason: "ended" };
          return { status: to, status_reason: req.body.reason || to, ...(m.status === "frozen" && { frozen_on: null, freeze_until: null }) };
        });
      },
    );
  }

  app.post(
    "/gyms/:gymId/memberships/:membershipId/payments",
    {
      schema: {
        tags: ["memberships"], summary: "Record a payment; a fully paid pending membership starts when it's due",
        params: MParams,
        body: z.object({
          amount: Money.min(0.01), method: PayMethod, note: z.string().max(300).default(""), branchId: Uuid.nullable().default(null),
          /** When something is still left after this payment: the next due date. */
          nextDueOn: DateStr.optional(),
        }),
        response: { 200: MembershipOut.extend({ paymentId: z.string() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requireScope("payment.record", req.params.gymId);
      let paymentId = "";
      const out = await change(req, "payment.recorded", async (m, tx) => {
        const paid = Number(m.amount_paid) + req.body.amount;
        if (paid > Number(m.price) + 0.001) throw conflict(`Only ${(Number(m.price) - Number(m.amount_paid)).toFixed(2)} is left to pay`);
        if (["cancelled", "expired"].includes(m.status)) throw conflict(`This membership is ${m.status}`);
        if (req.body.nextDueOn && (paid >= Number(m.price) || req.body.nextDueOn < today())) throw badRequest("The next due date must be in the future, with something left to pay");
        const p = await tx.insertInto("gym_payments").values({
          gym_id: req.params.gymId, branch_id: req.body.branchId, membership_id: m.id, member_id: m.member_id, amount: req.body.amount, method: req.body.method,
          note: req.body.note, received_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        paymentId = p.id;
        const running = await tx.selectFrom("memberships").select("id").where("member_id", "=", m.member_id).where("status", "in", ["active", "frozen"]).executeTakeFirst();
        const start = m.status === "pending" && paid >= Number(m.price) && m.starts_on <= today() && !running;
        return { amount_paid: paid, ...(req.body.nextDueOn && { balance_due_on: req.body.nextDueOn }), ...(start && { status: "active", status_reason: "paid" }) };
      });
      return { ...out, paymentId };
    },
  );

  // ------------------------------------------------------------ check-in
  app.post(
    "/gyms/:gymId/check-ins",
    {
      schema: {
        tags: ["attendance"], summary: "Desk scan of a member's QR (or their join code typed in)",
        description: "Every attempt is stored. A second scan within 2 hours returns `duplicate` and doesn't count a visit.",
        params: GymParams,
        body: z.object({
          branchId: Uuid, code: z.string().trim().min(4).max(200), device: Device,
          /** Scanned while the desk was offline (up to 24 hours ago): checked and recorded as of then. */
          offlineAt: z.coerce.date().optional(),
        }),
        response: { 200: CheckInOut, ...errorResponses },
      },
      config: { rateLimit: { max: 120, timeWindow: "1 minute" } },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.require("attendance.checkin", gymId, req.body.branchId);
      const branch = await db.selectFrom("gym_branches").select(["id", "status"]).where("id", "=", req.body.branchId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!branch || branch.status !== "active") throw notFound("Branch");
      let memberId: string | null = null;
      let method: "member_qr" | "manual" = "member_qr";
      let forced: "invalid_code" | undefined;
      const at = req.body.offlineAt;
      if (at && (at.getTime() > Date.now() + 120_000 || at.getTime() < Date.now() - 24 * 3_600_000)) throw badRequest("Offline scans can be sent up to 24 hours later");
      if (req.body.code.startsWith("GM1.")) {
        const v = verifyMemberToken(qrSecret, req.body.code, at?.getTime());
        if (v.ok) memberId = v.memberId;
        else forced = "invalid_code";
      } else {
        method = "manual";
        const m = await db.selectFrom("gym_members").select("id").where("gym_id", "=", gymId).where("join_code", "=", req.body.code.toUpperCase()).executeTakeFirst();
        if (m) memberId = m.id;
        else forced = "invalid_code";
      }
      const r = await db.transaction().execute((tx) =>
        recordCheckIn(tx, {
          gymId, branchId: branch.id, memberId, method, device: { ...req.body.device, ...(at && { offline: true }) }, staffUserId: req.user.id, ...(forced && { forced }),
          today: at ? localDate("Africa/Cairo", at) : today(), ...(at && { at }),
        }),
      );
      return { ...r, photoUrl: await photoOf(r.memberId) };
    },
  );

  app.get(
    "/gyms/:gymId/check-ins",
    {
      schema: {
        tags: ["attendance"], params: GymParams,
        querystring: PageQuery.extend({ branchId: Uuid.optional(), date: DateStr.optional(), onlyOk: z.coerce.boolean().default(false) }),
        response: { 200: z.object({ items: z.array(z.object({ id: z.string(), at: z.date(), branchId: z.string(), memberId: z.string().nullable(), memberName: z.string().nullable(), result: z.string(), method: z.string() })), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const scope = req.authz.requireScope("attendance.read", req.params.gymId);
      const { branchId, date, onlyOk, limit } = req.query;
      if (branchId && !scope.all && !scope.branchIds.includes(branchId)) throw forbidden();
      const c = decodeCursor(req.query.cursor);
      let q = db.selectFrom("check_ins as c").leftJoin("gym_members as gm", "gm.id", "c.member_id")
        .select(["c.id", "c.created_at", "c.branch_id", "c.member_id", "gm.full_name", "c.result", "c.method"]).where("c.gym_id", "=", req.params.gymId);
      if (branchId) q = q.where("c.branch_id", "=", branchId);
      else if (!scope.all) q = q.where("c.branch_id", "in", scope.branchIds);
      if (date) q = q.where(sql<boolean>`(c.created_at at time zone 'Africa/Cairo')::date = ${date}::date`);
      if (onlyOk) q = q.where("c.result", "=", "ok");
      if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("c.created_at", "c.id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await q.orderBy("c.created_at", "desc").orderBy("c.id", "desc").limit(limit + 1).execute();
      const p = page(rows, limit);
      return { items: p.items.map((r) => ({ id: r.id, at: r.created_at, branchId: r.branch_id, memberId: r.member_id, memberName: r.full_name, result: r.result, method: r.method })), nextCursor: p.nextCursor };
    },
  );

  const BParams = z.object({ gymId: Uuid, branchId: Uuid });
  app.get(
    "/gyms/:gymId/branches/:branchId/checkin-code",
    { schema: { tags: ["attendance"], summary: "The code for the branch's printed check-in QR", params: BParams, response: { 200: z.object({ code: z.string(), radiusM: z.number() }), ...errorResponses } } },
    async (req) => {
      req.authz.require("attendance.checkin", req.params.gymId, req.params.branchId);
      const b = await db.selectFrom("gym_branches").select(["id", "qr_secret", "checkin_radius_m"]).where("id", "=", req.params.branchId).where("gym_id", "=", req.params.gymId).executeTakeFirst();
      if (!b) throw notFound("Branch");
      return { code: branchCode(b.id, b.qr_secret), radiusM: b.checkin_radius_m };
    },
  );

  app.post(
    "/gyms/:gymId/branches/:branchId/checkin-code/rotate",
    { schema: { tags: ["attendance"], summary: "Replace the branch QR (old posters stop working)", params: BParams, response: { 200: z.object({ code: z.string(), radiusM: z.number() }), ...errorResponses } } },
    async (req) => {
      req.authz.require("branch.manage", req.params.gymId);
      const b = await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gym_branches").set({ qr_secret: randomBytes(16).toString("hex") }).where("id", "=", req.params.branchId).where("gym_id", "=", req.params.gymId)
          .returning(["id", "qr_secret", "checkin_radius_m"]).executeTakeFirst();
        if (!r) throw notFound("Branch");
        await audit(tx, req.auditCtx, { action: "branch.checkin_code_rotated", entityType: "gym_branch", entityId: r.id, gymId: req.params.gymId });
        return r;
      });
      return { code: branchCode(b.id, b.qr_secret), radiusM: b.checkin_radius_m };
    },
  );

  // -------------------------------------------------------------- reports
  app.get(
    "/gyms/:gymId/reports/overview",
    {
      schema: {
        tags: ["gym reports"], summary: "Dashboard numbers, peak hours and members at risk", params: GymParams,
        response: {
          200: z.object({
            today: z.string(),
            members: z.object({ active: z.number(), frozen: z.number(), expiringIn7Days: z.number(), expiredLast30Days: z.number(), newThisMonth: z.number() }),
            checkIns: z.object({ today: z.number(), last7Days: z.number() }),
            revenue: z.object({ today: z.number(), thisMonth: z.number(), byMonth: z.array(z.object({ month: z.string(), amount: z.number() })) }).nullable(),
            peakHours: z.array(z.object({ hour: z.number(), visits: z.number() })),
            /** Share of memberships that ended in the last 90 days whose member bought another one. Null with none ended. */
            renewalRate: z.number().nullable(),
            /** People inside now across all branches (check-ins in the last 90 minutes). */
            crowd: z.object({ inside: z.number(), capacity: z.number().nullable(), level: z.enum(["quiet", "moderate", "busy"]) }),
            atRisk: z.array(z.object({ memberId: z.string(), fullName: z.string(), phone: z.string().nullable(), endsOn: z.string(), daysSinceVisit: z.number().nullable(), score: z.number(), reasons: z.array(z.string()) })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("reports.read", gymId);
      const t = today();
      const monthStart = `${t.slice(0, 8)}01`;
      const counts = await db.selectFrom("memberships").where("gym_id", "=", gymId)
        .select((eb) => [
          eb.fn.countAll<string>().filterWhere("status", "=", "active").as("active"),
          eb.fn.countAll<string>().filterWhere("status", "=", "frozen").as("frozen"),
          eb.fn.countAll<string>().filterWhere((w) => w.and([w("status", "=", "active"), w("ends_on", "<=", addDays(t, 7))])).as("expiring"),
          eb.fn.countAll<string>().filterWhere((w) => w.and([w("status", "=", "expired"), w("ends_on", ">=", addDays(t, -30))])).as("expired30"),
        ]).executeTakeFirstOrThrow();
      const newMembers = await db.selectFrom("gym_members").select((eb) => eb.fn.countAll<string>().as("n")).where("gym_id", "=", gymId)
        .where(sql<boolean>`(created_at at time zone 'Africa/Cairo')::date >= ${monthStart}::date`).executeTakeFirstOrThrow();
      const visits = await db.selectFrom("check_ins").where("gym_id", "=", gymId).where("result", "=", "ok")
        .select((eb) => [
          eb.fn.countAll<string>().filterWhere(sql<boolean>`(created_at at time zone 'Africa/Cairo')::date = ${t}::date`).as("today"),
          eb.fn.countAll<string>().filterWhere(sql<boolean>`created_at > now() - interval '7 days'`).as("week"),
        ]).executeTakeFirstOrThrow();
      const peak = await sql<{ hour: number; visits: string }>`
        select extract(hour from created_at at time zone 'Africa/Cairo')::int as hour, count(*) as visits
          from check_ins where gym_id = ${gymId} and result = 'ok' and created_at > now() - interval '30 days'
         group by 1 order by 1`.execute(db);
      let revenue = null;
      if (req.authz.scopeIn("revenue.read", gymId)?.all) {
        const r = await sql<{ month: string; amount: string }>`
          select to_char(date_trunc('month', created_at at time zone 'Africa/Cairo'), 'YYYY-MM') as month, sum(amount) as amount
            from gym_payments where gym_id = ${gymId} and created_at > now() - interval '6 months' group by 1 order by 1`.execute(db);
        const day = await db.selectFrom("gym_payments").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), sql<string>`0`).as("s")).where("gym_id", "=", gymId)
          .where(sql<boolean>`(created_at at time zone 'Africa/Cairo')::date = ${t}::date`).executeTakeFirstOrThrow();
        const byMonth = r.rows.map((x) => ({ month: x.month, amount: Number(x.amount) }));
        revenue = { today: Number(day.s), thisMonth: byMonth.find((x) => x.month === t.slice(0, 7))?.amount ?? 0, byMonth };
      }
      // Churn risk: active members who stopped coming or are about to lapse
      // without renewing. A transparent score, not a black box.
      const risk = await sql<{ member_id: string; full_name: string; phone: string | null; ends_on: string; last_visit: Date | null; visits_30: string; renewed: boolean }>`
        select gm.id as member_id, gm.full_name, gm.phone, m.ends_on::text as ends_on,
               (select max(created_at) from check_ins c where c.member_id = gm.id and c.result = 'ok') as last_visit,
               (select count(*) from check_ins c where c.member_id = gm.id and c.result = 'ok' and c.created_at > now() - interval '30 days') as visits_30,
               exists (select 1 from memberships n where n.member_id = gm.id and n.status = 'pending') as renewed
          from memberships m join gym_members gm on gm.id = m.member_id
         where m.gym_id = ${gymId} and m.status = 'active' and gm.status = 'active'`.execute(db);
      const now = Date.now();
      const atRisk = risk.rows
        .map((r) => {
          const since = r.last_visit ? Math.floor((now - r.last_visit.getTime()) / 86_400_000) : null;
          const left = daysBetween(t, r.ends_on);
          const reasons: string[] = [];
          let score = 0;
          if (since === null) { score += 35; reasons.push("never_visited"); }
          else if (since >= 14) { score += 40; reasons.push("no_visit_14_days"); }
          else if (since >= 7) { score += 20; reasons.push("no_visit_7_days"); }
          if (Number(r.visits_30) <= 2) { score += 20; reasons.push("few_visits"); }
          if (left <= 7 && !r.renewed) { score += 30; reasons.push("ends_soon_not_renewed"); }
          return { memberId: r.member_id, fullName: r.full_name, phone: r.phone, endsOn: r.ends_on, daysSinceVisit: since, score: Math.min(100, score), reasons };
        })
        .filter((x) => x.score >= 40)
        .sort((a, b) => b.score - a.score)
        .slice(0, 50);
      const renew = await sql<{ ended: string; renewed: string }>`
        select count(*) as ended,
               count(*) filter (where exists (
                 select 1 from memberships n where n.member_id = m.member_id and n.id <> m.id and n.starts_on >= m.starts_on
                    and n.status <> 'cancelled')) as renewed
          from memberships m
         where m.gym_id = ${gymId} and m.status in ('active', 'expired') and m.ends_on between ${addDays(t, -90)}::date and ${t}::date`.execute(db);
      const ended = Number(renew.rows[0]?.ended ?? 0);
      const renewalRate = ended ? Math.round((Number(renew.rows[0]!.renewed) / ended) * 100) / 100 : null;
      const branches = await db.selectFrom("gym_branches").select(["id", "capacity"]).where("gym_id", "=", gymId).where("status", "=", "active").execute();
      const insideMap = await insideByBranch(db, branches.map((b) => b.id));
      const inside = [...insideMap.values()].reduce((a, b) => a + b, 0);
      const capacity = branches.every((b) => b.capacity) && branches.length ? branches.reduce((a, b) => a + b.capacity!, 0) : null;
      return {
        today: t,
        renewalRate,
        crowd: { inside, capacity, level: crowdLevel(inside, capacity) },
        members: { active: Number(counts.active), frozen: Number(counts.frozen), expiringIn7Days: Number(counts.expiring), expiredLast30Days: Number(counts.expired30), newThisMonth: Number(newMembers.n) },
        checkIns: { today: Number(visits.today), last7Days: Number(visits.week) },
        revenue,
        peakHours: peak.rows.map((p) => ({ hour: p.hour, visits: Number(p.visits) })),
        atRisk,
      };
    },
  );
};
