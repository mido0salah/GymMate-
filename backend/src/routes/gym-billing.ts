import { sql } from "kysely";
import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses } from "./schemas.js";

/**
 * GymMate subscription for gyms: a monthly price picked by how many active members the gym has.
 * Admins set the tiers and record payments; nothing here charges a card.
 */

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Month = z.string().regex(/^\d{4}-\d{2}$/);
const GRACE_DAYS = 10;

const TierOut = z.object({
  id: z.string(), nameEn: z.string(), nameAr: z.string(), maxActiveMembers: z.number().nullable(), monthlyPrice: z.number(), status: z.string(),
});
type TierRow = { id: string; name_en: string; name_ar: string; max_active_members: number | null; monthly_price: string; status: string };
const toTier = (t: TierRow) => ({
  id: t.id, nameEn: t.name_en, nameAr: t.name_ar, maxActiveMembers: t.max_active_members, monthlyPrice: Number(t.monthly_price), status: t.status,
});

const InvoiceOut = z.object({
  id: z.string(), gymId: z.string(), month: z.string(), activeMembers: z.number(), tierNameEn: z.string(), tierNameAr: z.string(), amount: z.number(),
  dueOn: z.string(), status: z.string(), overdue: z.boolean(), paidAt: z.date().nullable(), method: z.string().nullable(), reference: z.string().nullable(),
});
type InvoiceRow = {
  id: string; gym_id: string; month: string; active_members: number; tier_name_en: string; tier_name_ar: string; amount: string; due_on: string;
  status: string; paid_at: Date | null; method: string | null; reference: string | null;
};
const toInvoice = (i: InvoiceRow, today: string) => ({
  id: i.id, gymId: i.gym_id, month: i.month.slice(0, 7), activeMembers: i.active_members, tierNameEn: i.tier_name_en, tierNameAr: i.tier_name_ar,
  amount: Number(i.amount), dueOn: i.due_on, status: i.status, overdue: i.status === "due" && i.due_on < today, paidAt: i.paid_at, method: i.method,
  reference: i.reference,
});

/** Members with a running (or frozen) membership right now. */
export async function activeMembers(db: Db, gymIds: string[]): Promise<Map<string, number>> {
  const out = new Map(gymIds.map((g) => [g, 0]));
  if (!gymIds.length) return out;
  const rows = await db.selectFrom("memberships").select(["gym_id", sql<string>`count(distinct member_id)`.as("n")])
    .where("gym_id", "in", gymIds).where("status", "in", ["active", "frozen"]).groupBy("gym_id").execute();
  for (const r of rows) out.set(r.gym_id, Number(r.n));
  return out;
}

const activeTiers = (db: Db) =>
  db.selectFrom("billing_tiers").selectAll().where("status", "=", "active").orderBy(sql`coalesce(max_active_members, 2147483647)`).execute();

/** The smallest tier that covers `n` members. */
export const tierFor = <T extends { max_active_members: number | null }>(tiers: T[], n: number) =>
  tiers.find((t) => t.max_active_members === null || t.max_active_members >= n) ?? tiers.at(-1) ?? null;

/** Gives every gym its trial row (30 days from when it joined). */
async function ensureBilling(db: Db, gymId?: string) {
  await sql`
    INSERT INTO gym_billing (gym_id, trial_ends_on)
    SELECT id, (created_at AT TIME ZONE 'Africa/Cairo')::date + 30 FROM gyms ${gymId ? sql`WHERE id = ${gymId}` : sql``}
    ON CONFLICT (gym_id) DO NOTHING`.execute(db);
}

/**
 * Issues this month's invoices to gyms whose trial ended before the month began. Free tiers get none.
 * Safe to run again: a gym gets one invoice a month.
 */
export async function issueInvoices(db: Db, month: string, today = localDate()) {
  const first = `${month}-01`;
  await ensureBilling(db);
  const gyms = await db.selectFrom("gyms as g").innerJoin("gym_billing as b", "b.gym_id", "g.id")
    .leftJoin("gym_invoices as i", (j) => j.onRef("i.gym_id", "=", "g.id").on("i.month", "=", first))
    .select(["g.id", "g.name", "g.owner_user_id"])
    .where("g.status", "=", "active").where("b.trial_ends_on", "<", first).where("i.id", "is", null).execute();
  const tiers = await activeTiers(db);
  const counts = await activeMembers(db, gyms.map((g) => g.id));
  let issued = 0;
  for (const g of gyms) {
    const n = counts.get(g.id) ?? 0;
    const tier = tierFor(tiers, n);
    if (!tier || Number(tier.monthly_price) <= 0) continue;
    const dueOn = addDays(first < today ? today : first, GRACE_DAYS);
    await db.transaction().execute(async (tx) => {
      const r = await tx.insertInto("gym_invoices").values({
        gym_id: g.id, month: first, active_members: n, tier_id: tier.id, tier_name_en: tier.name_en, tier_name_ar: tier.name_ar,
        amount: Number(tier.monthly_price), due_on: dueOn,
      }).onConflict((oc) => oc.columns(["gym_id", "month"]).doNothing()).returning("id").executeTakeFirst();
      if (!r) return;
      issued++;
      const price = Number(tier.monthly_price);
      await notify(tx, g.owner_user_id, {
        type: "billing.invoice", data: { gymId: g.id, invoiceId: r.id },
        titleEn: `GymMate for ${month}: ${price} EGP`, titleAr: `اشتراك GymMate لشهر ${month}: ${price} ج.م`,
        bodyEn: `${g.name} has ${n} active members (${tier.name_en}). Due by ${dueOn}.`,
        bodyAr: `${g.name} فيه ${n} عضو نشط (شريحة ${tier.name_ar}). آخر ميعاد ${dueOn}.`,
      });
    });
  }
  return { issued };
}

/** Called by the scheduler: makes sure this month's invoices exist. */
export const runBillingJobs = (db: Db, today = localDate()) => issueInvoices(db, today.slice(0, 7), today);

export const gymBillingRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();

  // ----------------------------------------------------------------- gym side
  app.get(
    "/gyms/:gymId/billing",
    {
      schema: {
        tags: ["gym billing"], summary: "The gym's GymMate subscription: tier, trial, and invoices", params: z.object({ gymId: Uuid }),
        response: {
          200: z.object({
            status: z.enum(["trial", "active", "due", "overdue"]), trialEndsOn: z.string(), activeMembers: z.number(),
            tier: TierOut.nullable(), nextTier: TierOut.nullable(), tiers: z.array(TierOut), unpaid: z.number(), invoices: z.array(InvoiceOut),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.requireScope("billing.read", gymId);
      await ensureBilling(db, gymId);
      const b = await db.selectFrom("gym_billing").selectAll().where("gym_id", "=", gymId).executeTakeFirst();
      if (!b) throw notFound("Gym");
      const t = today();
      const [tiers, counts, invoices] = await Promise.all([
        activeTiers(db), activeMembers(db, [gymId]),
        db.selectFrom("gym_invoices").selectAll().where("gym_id", "=", gymId).where("status", "<>", "void").orderBy("month", "desc").limit(24).execute(),
      ]);
      const n = counts.get(gymId) ?? 0;
      const tier = tierFor(tiers, n);
      const nextTier = tier ? tiers[tiers.indexOf(tier) + 1] ?? null : null;
      const list = invoices.map((i) => toInvoice(i, t));
      const due = list.filter((i) => i.status === "due");
      const status: "trial" | "active" | "due" | "overdue" = due.some((i) => i.overdue) ? "overdue" : due.length ? "due" : b.trial_ends_on >= t ? "trial" : "active";
      return {
        status, trialEndsOn: b.trial_ends_on, activeMembers: n, tier: tier && toTier(tier), nextTier: nextTier && toTier(nextTier),
        tiers: tiers.map(toTier), unpaid: due.reduce((s, i) => s + i.amount, 0), invoices: list,
      };
    },
  );

  // ----------------------------------------------------------------- admin side
  const TierIn = z.object({
    nameEn: z.string().trim().min(1).max(40), nameAr: z.string().trim().min(1).max(40),
    maxActiveMembers: z.number().int().positive().max(1_000_000).nullable(), monthlyPrice: z.number().min(0).max(1_000_000).multipleOf(0.01),
  });
  const sizeClash = (e: unknown) => {
    if ((e as { code?: string }).code === "23505") throw conflict("Another tier already covers that many members");
    throw e;
  };

  app.get(
    "/admin/billing/tiers",
    { schema: { tags: ["admin"], summary: "Subscription tiers, smallest first", response: { 200: z.object({ items: z.array(TierOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      const rows = await db.selectFrom("billing_tiers").selectAll().orderBy("status").orderBy(sql`coalesce(max_active_members, 2147483647)`).execute();
      return { items: rows.map(toTier) };
    },
  );

  app.post(
    "/admin/billing/tiers",
    { schema: { tags: ["admin"], summary: "Add a tier", body: TierIn.strict(), response: { 201: TierOut, ...errorResponses } } },
    async (req, reply) => {
      req.authz.requirePlatform("platform.billing");
      const b = req.body;
      const t = await db.insertInto("billing_tiers").values({ name_en: b.nameEn, name_ar: b.nameAr, max_active_members: b.maxActiveMembers, monthly_price: b.monthlyPrice })
        .returningAll().executeTakeFirstOrThrow().catch(sizeClash);
      await audit(db, req.auditCtx, { action: "billing.tier_created", entityType: "billing_tier", entityId: t.id, after: b });
      return reply.code(201).send(toTier(t));
    },
  );

  app.patch(
    "/admin/billing/tiers/:id",
    {
      schema: {
        tags: ["admin"], summary: "Change a tier's name, size or price (invoices already issued keep theirs)", params: z.object({ id: Uuid }),
        body: TierIn.extend({ status: z.enum(["active", "archived"]) }).partial().strict(), response: { 200: TierOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      const b = req.body;
      const before = await db.selectFrom("billing_tiers").selectAll().where("id", "=", req.params.id).executeTakeFirst();
      if (!before) throw notFound("Tier");
      const t = await db.updateTable("billing_tiers").set({
        ...(b.nameEn !== undefined && { name_en: b.nameEn }), ...(b.nameAr !== undefined && { name_ar: b.nameAr }),
        ...(b.maxActiveMembers !== undefined && { max_active_members: b.maxActiveMembers }), ...(b.monthlyPrice !== undefined && { monthly_price: b.monthlyPrice }),
        ...(b.status !== undefined && { status: b.status }),
      }).where("id", "=", before.id).returningAll().executeTakeFirstOrThrow().catch(sizeClash);
      await audit(db, req.auditCtx, { action: "billing.tier_updated", entityType: "billing_tier", entityId: t.id, before: toTier(before), after: b });
      return toTier(t);
    },
  );

  const AdminGym = z.object({
    gymId: z.string(), name: z.string(), city: z.string(), status: z.string(), trialEndsOn: z.string(), note: z.string(), activeMembers: z.number(),
    tier: TierOut.nullable(), unpaid: z.number(), overdue: z.boolean(), lastPaidMonth: z.string().nullable(),
  });
  app.get(
    "/admin/billing/gyms",
    { schema: { tags: ["admin"], summary: "Every gym's tier, trial and what it owes", response: { 200: z.object({ items: z.array(AdminGym) }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      await ensureBilling(db);
      const t = today();
      const gyms = await db.selectFrom("gyms as g").innerJoin("gym_billing as b", "b.gym_id", "g.id")
        .select(["g.id", "g.name", "g.city", "g.status", "b.trial_ends_on", "b.note"])
        .select((eb) => [
          eb.selectFrom("gym_invoices as i").select(sql<string>`coalesce(sum(amount), 0)`.as("s")).whereRef("i.gym_id", "=", "g.id").where("i.status", "=", "due").as("unpaid"),
          eb.selectFrom("gym_invoices as i").select(sql<boolean>`count(*) > 0`.as("o")).whereRef("i.gym_id", "=", "g.id").where("i.status", "=", "due").where("i.due_on", "<", t).as("overdue"),
          eb.selectFrom("gym_invoices as i").select(sql<string>`to_char(max(month), 'YYYY-MM')`.as("m")).whereRef("i.gym_id", "=", "g.id").where("i.status", "=", "paid").as("last_paid"),
        ])
        .orderBy("g.name").execute();
      const tiers = await activeTiers(db);
      const counts = await activeMembers(db, gyms.map((g) => g.id));
      return {
        items: gyms.map((g) => {
          const n = counts.get(g.id) ?? 0;
          const tier = tierFor(tiers, n);
          return {
            gymId: g.id, name: g.name, city: g.city, status: g.status, trialEndsOn: g.trial_ends_on, note: g.note, activeMembers: n, tier: tier && toTier(tier),
            unpaid: Number(g.unpaid ?? 0), overdue: Boolean(g.overdue), lastPaidMonth: g.last_paid ?? null,
          };
        }),
      };
    },
  );

  app.patch(
    "/admin/billing/gyms/:gymId",
    {
      schema: {
        tags: ["admin"], summary: "Extend a gym's trial or leave a note", params: z.object({ gymId: Uuid }),
        body: z.object({ trialEndsOn: DateStr, note: z.string().trim().max(300) }).partial().strict(), response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.billing");
      await ensureBilling(db, req.params.gymId);
      const r = await db.updateTable("gym_billing").set({
        ...(req.body.trialEndsOn !== undefined && { trial_ends_on: req.body.trialEndsOn }), ...(req.body.note !== undefined && { note: req.body.note }), updated_at: new Date(),
      }).where("gym_id", "=", req.params.gymId).executeTakeFirst();
      if (!r.numUpdatedRows) throw notFound("Gym");
      await audit(db, req.auditCtx, { action: "billing.gym_updated", entityType: "gym", entityId: req.params.gymId, gymId: req.params.gymId, after: req.body });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/admin/billing/run",
    {
      schema: {
        tags: ["admin"], summary: "Issue a month's invoices now (also runs by itself every day)",
        body: z.object({ month: Month.optional() }).strict(), response: { 200: z.object({ issued: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      const t = today();
      const month = req.body.month ?? t.slice(0, 7);
      if (month > t.slice(0, 7)) throw badRequest("That month hasn't started yet");
      return issueInvoices(db, month, t);
    },
  );

  app.get(
    "/admin/billing/invoices",
    {
      schema: {
        tags: ["admin"], summary: "Invoices, newest month first",
        querystring: z.object({ status: z.enum(["due", "paid", "void"]).optional(), gymId: Uuid.optional(), limit: z.coerce.number().int().min(1).max(200).default(100) }),
        response: { 200: z.object({ items: z.array(InvoiceOut.extend({ gymName: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      let q = db.selectFrom("gym_invoices as i").innerJoin("gyms as g", "g.id", "i.gym_id").selectAll("i").select("g.name as gym_name");
      if (req.query.status) q = q.where("i.status", "=", req.query.status);
      if (req.query.gymId) q = q.where("i.gym_id", "=", req.query.gymId);
      const t = today();
      const rows = await q.orderBy("i.month", "desc").orderBy("g.name").limit(req.query.limit).execute();
      return { items: rows.map((r) => ({ ...toInvoice(r, t), gymName: r.gym_name })) };
    },
  );

  const settle = (to: "paid" | "void") => async (req: { params: { id: string }; body: { method?: string; reference?: string }; user: { id: string }; authz: { requirePlatform(p: string): void }; auditCtx: Parameters<typeof audit>[1] }) => {
    req.authz.requirePlatform("platform.billing");
    return db.transaction().execute(async (tx) => {
      const i = await tx.selectFrom("gym_invoices as i").innerJoin("gyms as g", "g.id", "i.gym_id").selectAll("i").select(["g.owner_user_id", "g.name as gym_name"])
        .where("i.id", "=", req.params.id).forUpdate("i").executeTakeFirst();
      if (!i) throw notFound("Invoice");
      if (i.status !== "due") throw conflict(`This invoice is already ${i.status}`);
      const r = await tx.updateTable("gym_invoices").set(to === "paid"
        ? { status: "paid", paid_at: new Date(), method: req.body.method as "cash", reference: req.body.reference ?? null, recorded_by: req.user.id }
        : { status: "void", recorded_by: req.user.id }).where("id", "=", i.id).returningAll().executeTakeFirstOrThrow();
      await audit(tx, req.auditCtx, { action: `billing.invoice_${to}`, entityType: "gym_invoice", entityId: i.id, gymId: i.gym_id, after: req.body });
      if (to === "paid") {
        await notify(tx, i.owner_user_id, {
          type: "billing.paid", data: { gymId: i.gym_id, invoiceId: i.id },
          titleEn: `Thanks! GymMate for ${i.month.slice(0, 7)} is paid`, titleAr: `شكرًا! اشتراك GymMate لشهر ${i.month.slice(0, 7)} اتدفع`,
          bodyEn: `${Number(i.amount)} EGP received for ${i.gym_name}.`, bodyAr: `وصلنا ${Number(i.amount)} ج.م لـ ${i.gym_name}.`,
        });
      }
      return toInvoice(r, today());
    });
  };

  app.post(
    "/admin/billing/invoices/:id/pay",
    {
      schema: {
        tags: ["admin"], summary: "Record that the gym paid (the owner is told)", params: z.object({ id: Uuid }),
        body: z.object({ method: z.enum(["cash", "bank_transfer", "wallet", "card", "instapay"]), reference: z.string().trim().max(100).optional() }).strict(),
        response: { 200: InvoiceOut, ...errorResponses },
      },
    },
    settle("paid"),
  );

  app.post(
    "/admin/billing/invoices/:id/void",
    { schema: { tags: ["admin"], summary: "Cancel an invoice issued by mistake", params: z.object({ id: Uuid }), body: z.object({}).strict().default({}), response: { 200: InvoiceOut, ...errorResponses } } },
    settle("void"),
  );

};
