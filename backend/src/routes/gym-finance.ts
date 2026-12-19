import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { z } from "zod";
import { sql, type Kysely, type Transaction } from "kysely";
import type { FastifyPluginAsync, FastifyRequest } from "fastify";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import { readSheet } from "read-excel-file/node";
import writeXlsxFile from "write-excel-file/node";
import type { Db } from "../db/database.js";
import type { DB, ExpenseCategory } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, notFound } from "../lib/errors.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import { joinCode } from "../lib/qr.js";
import { addDays, localDate, setActor } from "../services/memberships.js";
import { Uuid, errorResponses } from "./schemas.js";

// Money and the front desk: offers, balances, receipts, expenses, cash
// closes, the monthly profit and loss, and members in and out of Excel.

const Money = z.number().min(0).max(1_000_000).multipleOf(0.01);
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const GymParams = z.object({ gymId: Uuid });
const CATEGORIES = ["rent", "salaries", "utilities", "maintenance", "equipment", "marketing", "supplies", "other"] as const satisfies readonly ExpenseCategory[];
const METHODS = ["cash", "card", "wallet", "bank_transfer", "online"] as const;
const round2 = (n: number) => Math.round(n * 100) / 100;

// ----------------------------------------------------------- signed links
export const sig = (secret: string, payload: string) => createHmac("sha256", secret).update(payload).digest("base64url").slice(0, 22);
export const sigOk = (secret: string, payload: string, given: string) => {
  const a = Buffer.from(sig(secret, payload));
  const b = Buffer.from(given);
  return a.length === b.length && timingSafeEqual(a, b);
};
/** Anyone with the link can see the receipt: it holds no more than a paper one. */
export const receiptPath = (secret: string, paymentId: string) => `/r/${paymentId}/${sig(secret, `rcpt:${paymentId}`)}`;
/** A coach's receipt for a payment taken outside the app. */
export const coachReceiptPath = (secret: string, paymentId: string) => `/cr/${paymentId}/${sig(secret, `crcpt:${paymentId}`)}`;
const EXPORT_TTL_S = 600;

export const baseUrl = (req: FastifyRequest, publicUrl: string | undefined) => publicUrl ?? `${req.protocol}://${req.host}`;

// ------------------------------------------------------------------ out
const OfferOut = z.object({
  id: z.string(), name: z.string(), code: z.string().nullable(), kind: z.enum(["percent", "amount"]), value: z.number(), planIds: z.array(z.string()),
  startsOn: z.string().nullable(), endsOn: z.string().nullable(), maxUses: z.number().nullable(), uses: z.number(), status: z.string(), createdAt: z.date(),
});
const toOffer = (o: { id: string; name: string; code: string | null; kind: "percent" | "amount"; value: string; plan_ids: string[]; starts_on: string | null; ends_on: string | null; max_uses: number | null; uses: number; status: string; created_at: Date }) => ({
  id: o.id, name: o.name, code: o.code, kind: o.kind, value: Number(o.value), planIds: o.plan_ids, startsOn: o.starts_on, endsOn: o.ends_on, maxUses: o.max_uses,
  uses: o.uses, status: o.status, createdAt: o.created_at,
});

const ExpenseOut = z.object({
  id: z.string(), branchId: z.string().nullable(), category: z.enum(CATEGORIES), amount: z.number(), method: z.string(), spentOn: z.string(), note: z.string(),
  createdBy: z.string().nullable(), createdByName: z.string().nullable(), createdAt: z.date(), voided: z.boolean(), voidReason: z.string().nullable(),
});

const Totals = z.object({
  payments: z.object({ cash: z.number(), card: z.number(), wallet: z.number(), bank_transfer: z.number(), online: z.number() }),
  paymentCount: z.number(),
  cashExpenses: z.number(),
});
const CloseOut = z.object({
  id: z.string(), branchId: z.string().nullable(), closedBy: z.string(), closedByName: z.string().nullable(), periodStart: z.date(), periodEnd: z.date(),
  totals: Totals, expectedCash: z.number(), countedCash: z.number(), difference: z.number(), note: z.string(), createdAt: z.date(),
});

export const gymFinanceRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string; publicApiUrl?: string | undefined }> = async (app, { db, qrSecret, publicApiUrl }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();

  // --------------------------------------------------------------- offers
  app.get(
    "/gyms/:gymId/offers",
    { schema: { tags: ["gym finance"], params: GymParams, querystring: z.object({ all: z.coerce.boolean().default(false) }), response: { 200: z.object({ items: z.array(OfferOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requireScope("membership.write", req.params.gymId);
      let q = db.selectFrom("gym_offers").selectAll().where("gym_id", "=", req.params.gymId);
      if (!req.query.all) {
        const t = today();
        q = q.where("status", "=", "active").where((eb) => eb.or([eb("ends_on", "is", null), eb("ends_on", ">=", t)]));
      }
      return { items: (await q.orderBy("created_at", "desc").limit(200).execute()).map(toOffer) };
    },
  );

  const OfferIn = z.object({
    name: z.string().trim().min(2).max(80),
    code: z.string().trim().toUpperCase().regex(/^[A-Z0-9]{3,20}$/).nullable().default(null),
    kind: z.enum(["percent", "amount"]),
    value: Money.min(0.01),
    planIds: z.array(Uuid).max(50).default([]),
    startsOn: DateStr.nullable().default(null),
    endsOn: DateStr.nullable().default(null),
    maxUses: z.number().int().min(1).max(100_000).nullable().default(null),
  }).refine((o) => o.kind !== "percent" || o.value <= 100, { message: "A percent offer can't be over 100", path: ["value"] })
    .refine((o) => !o.startsOn || !o.endsOn || o.endsOn >= o.startsOn, { message: "The end is before the start", path: ["endsOn"] });

  app.post(
    "/gyms/:gymId/offers",
    { schema: { tags: ["gym finance"], summary: "Create an offer or discount code", params: GymParams, body: OfferIn, response: { 201: OfferOut, ...errorResponses } } },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("offer.manage", gymId);
      const b = req.body;
      if (b.planIds.length) {
        const n = await db.selectFrom("membership_plans").select((eb) => eb.fn.countAll<string>().as("n")).where("gym_id", "=", gymId).where("id", "in", b.planIds).executeTakeFirstOrThrow();
        if (Number(n.n) !== new Set(b.planIds).size) throw notFound("Plan");
      }
      const row = await db.transaction().execute(async (tx) => {
        if (b.code) {
          const dup = await tx.selectFrom("gym_offers").select("id").where("gym_id", "=", gymId).where("code", "=", b.code).where("status", "=", "active").executeTakeFirst();
          if (dup) throw conflict("Another active offer uses this code");
        }
        const r = await tx.insertInto("gym_offers").values({
          gym_id: gymId, name: b.name, code: b.code, kind: b.kind, value: b.value, plan_ids: b.planIds, starts_on: b.startsOn, ends_on: b.endsOn, max_uses: b.maxUses, created_by: req.user.id,
        }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "offer.created", entityType: "gym_offer", entityId: r.id, gymId, after: b });
        return r;
      });
      return reply.code(201).send(toOffer(row));
    },
  );

  app.post(
    "/gyms/:gymId/offers/:offerId/end",
    { schema: { tags: ["gym finance"], summary: "End an offer now", params: z.object({ gymId: Uuid, offerId: Uuid }), response: { 200: OfferOut, ...errorResponses } } },
    async (req) => {
      req.authz.require("offer.manage", req.params.gymId);
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gym_offers").set({ status: "archived" }).where("id", "=", req.params.offerId).where("gym_id", "=", req.params.gymId).returningAll().executeTakeFirst();
        if (!r) throw notFound("Offer");
        await audit(tx, req.auditCtx, { action: "offer.ended", entityType: "gym_offer", entityId: r.id, gymId: req.params.gymId });
        return r;
      });
      return toOffer(row);
    },
  );

  // ------------------------------------------------------------- balances
  app.get(
    "/gyms/:gymId/balances",
    {
      schema: {
        tags: ["gym finance"], summary: "Members who still owe money, overdue first", params: GymParams,
        response: {
          200: z.object({
            total: z.number(), overdue: z.number(),
            items: z.array(z.object({
              membershipId: z.string(), memberId: z.string(), fullName: z.string(), phone: z.string().nullable(), planNameEn: z.string(), planNameAr: z.string(),
              price: z.number(), amountPaid: z.number(), balance: z.number(), dueOn: z.string().nullable(), overdue: z.boolean(), status: z.string(),
            })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      req.authz.requireScope("payment.record", req.params.gymId);
      const t = today();
      const rows = await db.selectFrom("memberships as m").innerJoin("gym_members as gm", "gm.id", "m.member_id").innerJoin("membership_plans as p", "p.id", "m.plan_id")
        .select(["m.id", "m.member_id", "gm.full_name", "gm.phone", "p.name_en", "p.name_ar", "m.price", "m.amount_paid", "m.balance_due_on", "m.status"])
        .where("m.gym_id", "=", req.params.gymId).where("gm.status", "<>", "removed")
        .where("m.status", "in", ["pending", "active", "frozen", "suspended", "expired"])
        .whereRef("m.amount_paid", "<", "m.price")
        .orderBy(sql`m.balance_due_on is null`).orderBy("m.balance_due_on").orderBy("m.created_at")
        .limit(500).execute();
      const items = rows.map((r) => {
        const balance = round2(Number(r.price) - Number(r.amount_paid));
        return {
          membershipId: r.id, memberId: r.member_id, fullName: r.full_name, phone: r.phone, planNameEn: r.name_en, planNameAr: r.name_ar, price: Number(r.price),
          amountPaid: Number(r.amount_paid), balance, dueOn: r.balance_due_on, overdue: r.balance_due_on !== null && r.balance_due_on <= t, status: r.status,
        };
      });
      return { total: round2(items.reduce((a, b) => a + b.balance, 0)), overdue: round2(items.filter((i) => i.overdue).reduce((a, b) => a + b.balance, 0)), items };
    },
  );

  // ------------------------------------------------------------- receipts
  app.get(
    "/gyms/:gymId/payments/:paymentId/receipt",
    {
      schema: {
        tags: ["gym finance"], summary: "A link to the payment's receipt, and a message to send it on WhatsApp",
        params: z.object({ gymId: Uuid, paymentId: Uuid }),
        response: { 200: z.object({ receiptNo: z.number(), url: z.string(), message: z.string(), whatsappUrl: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, paymentId } = req.params;
      req.authz.requireScope("payment.record", gymId);
      const p = await db.selectFrom("gym_payments as gp").innerJoin("gyms as g", "g.id", "gp.gym_id").leftJoin("gym_members as gm", "gm.id", "gp.member_id")
        .select(["gp.id", "gp.receipt_no", "gp.amount", "g.name", "gm.phone", "gm.full_name"]).where("gp.id", "=", paymentId).where("gp.gym_id", "=", gymId).executeTakeFirst();
      if (!p) throw notFound("Payment");
      const url = baseUrl(req, publicApiUrl) + receiptPath(qrSecret, p.id);
      const message = `${p.name}\nإيصال رقم ${p.receipt_no} بمبلغ ${Number(p.amount).toFixed(2)} جنيه${p.full_name ? ` باسم ${p.full_name}` : ""}.\n${url}`;
      const whatsappUrl = p.phone ? `https://wa.me/${p.phone.replace(/^\+/, "")}?text=${encodeURIComponent(message)}` : null;
      return { receiptNo: p.receipt_no, url, message, whatsappUrl };
    },
  );

  // ------------------------------------------------------------- expenses
  app.get(
    "/gyms/:gymId/expenses",
    {
      schema: {
        tags: ["gym finance"], params: GymParams,
        querystring: PageQuery.extend({ month: z.string().regex(/^\d{4}-\d{2}$/).optional(), includeVoided: z.coerce.boolean().default(false) }),
        response: { 200: z.object({ items: z.array(ExpenseOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requireScope("revenue.read", req.params.gymId);
      const c = decodeCursor(req.query.cursor);
      let q = db.selectFrom("gym_expenses as e").leftJoin("profiles as pr", "pr.user_id", "e.created_by")
        .selectAll("e").select("pr.display_name").where("e.gym_id", "=", req.params.gymId);
      if (req.query.month) q = q.where(sql<boolean>`to_char(e.spent_on, 'YYYY-MM') = ${req.query.month}`);
      if (!req.query.includeVoided) q = q.where("e.voided_at", "is", null);
      if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("e.created_at", "e.id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await q.orderBy("e.created_at", "desc").orderBy("e.id", "desc").limit(req.query.limit + 1).execute();
      const p = page(rows, req.query.limit);
      return {
        items: p.items.map((e) => ({
          id: e.id, branchId: e.branch_id, category: e.category, amount: Number(e.amount), method: e.method, spentOn: e.spent_on, note: e.note, createdBy: e.created_by,
          createdByName: e.display_name ?? null, createdAt: e.created_at, voided: e.voided_at !== null, voidReason: e.void_reason,
        })),
        nextCursor: p.nextCursor,
      };
    },
  );

  app.post(
    "/gyms/:gymId/expenses",
    {
      schema: {
        tags: ["gym finance"], summary: "Record an expense (cash ones come out of your shift's drawer)", params: GymParams,
        body: z.object({
          category: z.enum(CATEGORIES), amount: Money.min(0.01), method: z.enum(["cash", "card", "wallet", "bank_transfer"]).default("cash"),
          spentOn: DateStr.optional(), note: z.string().trim().max(300).default(""), branchId: Uuid.nullable().default(null),
        }),
        response: { 201: z.object({ id: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("expense.manage", gymId, req.body.branchId);
      const b = req.body;
      const t = today();
      const spentOn = b.spentOn ?? t;
      if (spentOn > t || spentOn < addDays(t, -366)) throw badRequest("The date must be within the last year");
      const id = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_expenses").values({
          gym_id: gymId, branch_id: b.branchId, category: b.category, amount: b.amount, method: b.method, spent_on: spentOn, note: b.note, created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "expense.created", entityType: "gym_expense", entityId: r.id, gymId, after: b });
        return r.id;
      });
      return reply.code(201).send({ id });
    },
  );

  app.post(
    "/gyms/:gymId/expenses/:expenseId/void",
    {
      schema: {
        tags: ["gym finance"], summary: "Cancel an expense entered by mistake (it stays on record)",
        params: z.object({ gymId: Uuid, expenseId: Uuid }), body: z.object({ reason: z.string().trim().min(3).max(200) }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.require("expense.manage", req.params.gymId);
      await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gym_expenses").set({ voided_at: new Date(), voided_by: req.user.id, void_reason: req.body.reason })
          .where("id", "=", req.params.expenseId).where("gym_id", "=", req.params.gymId).where("voided_at", "is", null).returning("id").executeTakeFirst();
        if (!r) throw notFound("Expense");
        await audit(tx, req.auditCtx, { action: "expense.voided", entityType: "gym_expense", entityId: r.id, gymId: req.params.gymId, after: req.body });
      });
      return reply.code(204).send(null);
    },
  );

  // ----------------------------------------------------------- cash close
  /** What one staff member took since their last close. */
  const shift = async (q: Kysely<DB> | Transaction<DB>, gymId: string, userId: string) => {
    const last = await q.selectFrom("gym_cash_closes").select("period_end").where("gym_id", "=", gymId).where("closed_by", "=", userId).orderBy("period_end", "desc").executeTakeFirst();
    const start = last
      ? new Date(last.period_end)
      : (await sql<{ s: Date }>`select date_trunc('day', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo' as s`.execute(q)).rows[0]!.s;
    const end = new Date();
    const pays = await q.selectFrom("gym_payments").select(["method", (eb) => eb.fn.sum<string>("amount").as("s"), (eb) => eb.fn.countAll<string>().as("n")])
      .where("gym_id", "=", gymId).where("received_by", "=", userId).where("created_at", ">", start).where("created_at", "<=", end).groupBy("method").execute();
    const exp = await q.selectFrom("gym_expenses").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), sql<string>`0`).as("s"))
      .where("gym_id", "=", gymId).where("created_by", "=", userId).where("method", "=", "cash").where("voided_at", "is", null)
      .where("created_at", ">", start).where("created_at", "<=", end).executeTakeFirstOrThrow();
    const payments = { cash: 0, card: 0, wallet: 0, bank_transfer: 0, online: 0 };
    let paymentCount = 0;
    for (const p of pays) {
      payments[p.method] = Number(p.s);
      paymentCount += Number(p.n);
    }
    const totals = { payments, paymentCount, cashExpenses: Number(exp.s) };
    return { start, end, totals, expectedCash: round2(payments.cash - totals.cashExpenses) };
  };

  app.get(
    "/gyms/:gymId/cash-close/preview",
    {
      schema: {
        tags: ["gym finance"], summary: "My shift so far: what should be in the drawer", params: GymParams,
        response: { 200: z.object({ periodStart: z.date(), periodEnd: z.date(), totals: Totals, expectedCash: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requireScope("finance.close", req.params.gymId);
      const s = await shift(db, req.params.gymId, req.user.id);
      return { periodStart: s.start, periodEnd: s.end, totals: s.totals, expectedCash: s.expectedCash };
    },
  );

  const loadCloses = (gymId: string) =>
    db.selectFrom("gym_cash_closes as c").leftJoin("profiles as pr", "pr.user_id", "c.closed_by").selectAll("c").select("pr.display_name").where("c.gym_id", "=", gymId);
  const toClose = (c: Awaited<ReturnType<ReturnType<typeof loadCloses>["executeTakeFirstOrThrow"]>>) => ({
    id: c.id, branchId: c.branch_id, closedBy: c.closed_by, closedByName: c.display_name ?? null, periodStart: new Date(c.period_start), periodEnd: new Date(c.period_end),
    totals: c.totals as z.infer<typeof Totals>, expectedCash: Number(c.expected_cash), countedCash: Number(c.counted_cash), difference: Number(c.difference), note: c.note, createdAt: c.created_at,
  });

  app.post(
    "/gyms/:gymId/cash-close",
    {
      schema: {
        tags: ["gym finance"], summary: "Close my shift with the cash counted in the drawer", params: GymParams,
        body: z.object({ countedCash: Money, note: z.string().trim().max(300).default(""), branchId: Uuid.nullable().default(null) }),
        response: { 201: CloseOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("finance.close", gymId);
      // Staff tied to one branch close in that branch.
      const branchId = req.body.branchId ?? (scope.all ? null : scope.branchIds[0]!);
      req.authz.require("finance.close", gymId, branchId);
      const id = await db.transaction().execute(async (tx) => {
        await sql`select pg_advisory_xact_lock(hashtext(${`close:${gymId}:${req.user.id}`}))`.execute(tx);
        const s = await shift(tx, gymId, req.user.id);
        const r = await tx.insertInto("gym_cash_closes").values({
          gym_id: gymId, branch_id: branchId, closed_by: req.user.id, period_start: s.start, period_end: s.end, totals: JSON.stringify(s.totals),
          expected_cash: s.expectedCash, counted_cash: req.body.countedCash, note: req.body.note,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "cash.closed", entityType: "gym_cash_close", entityId: r.id, gymId, after: { expected: s.expectedCash, counted: req.body.countedCash } });
        return r.id;
      });
      return reply.code(201).send(toClose(await loadCloses(gymId).where("c.id", "=", id).executeTakeFirstOrThrow()));
    },
  );

  app.get(
    "/gyms/:gymId/cash-closes",
    {
      schema: {
        tags: ["gym finance"], summary: "Past shift closes (managers see everyone's, staff their own)", params: GymParams, querystring: PageQuery,
        response: { 200: z.object({ items: z.array(CloseOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("finance.close", gymId);
      const c = decodeCursor(req.query.cursor);
      let q = loadCloses(gymId);
      if (!req.authz.scopeIn("revenue.read", gymId)?.all) q = q.where("c.closed_by", "=", req.user.id);
      if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("c.created_at", "c.id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await q.orderBy("c.created_at", "desc").orderBy("c.id", "desc").limit(req.query.limit + 1).execute();
      const p = page(rows, req.query.limit);
      return { items: p.items.map(toClose), nextCursor: p.nextCursor };
    },
  );

  // ---------------------------------------------------------------- P&L
  app.get(
    "/gyms/:gymId/finance/summary",
    {
      schema: {
        tags: ["gym finance"], summary: "Profit and loss for a month", params: GymParams,
        querystring: z.object({ month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/).optional() }),
        response: {
          200: z.object({
            month: z.string(),
            income: z.number(), expenses: z.number(), net: z.number(),
            incomeByMethod: z.array(z.object({ method: z.string(), amount: z.number() })),
            incomeByPlan: z.array(z.object({ planId: z.string().nullable(), nameEn: z.string(), nameAr: z.string(), amount: z.number(), count: z.number() })),
            expensesByCategory: z.array(z.object({ category: z.string(), amount: z.number() })),
            discounts: z.number(), sales: z.number(),
            outstanding: z.number(), overdue: z.number(),
            previous: z.object({ income: z.number(), expenses: z.number(), net: z.number() }),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      if (!req.authz.scopeIn("revenue.read", gymId)?.all) throw new ApiError(403, "forbidden", "Only the owner or a gym manager can see the whole gym's money");
      const t = today();
      const month = req.query.month ?? t.slice(0, 7);
      const [y, mo] = month.split("-").map(Number) as [number, number];
      const prev = mo === 1 ? `${y - 1}-12` : `${y}-${String(mo - 1).padStart(2, "0")}`;
      const inMonth = (col: string, m: string) => sql<boolean>`to_char(${sql.ref(col)} at time zone 'Africa/Cairo', 'YYYY-MM') = ${m}`;
      const byMethod = await db.selectFrom("gym_payments").select(["method", (eb) => eb.fn.sum<string>("amount").as("s")])
        .where("gym_id", "=", gymId).where(inMonth("created_at", month)).groupBy("method").execute();
      const byPlan = await db.selectFrom("gym_payments as gp").leftJoin("memberships as m", "m.id", "gp.membership_id").leftJoin("membership_plans as p", "p.id", "m.plan_id")
        .select(["p.id", "p.name_en", "p.name_ar", sql<string>`case when gp.pt_subscription_id is not null then 'pt' when gp.sale_id is not null then 'sale' else 'other' end`.as("kind"), (eb) => eb.fn.sum<string>("gp.amount").as("s"), (eb) => eb.fn.countAll<string>().as("n")])
        .where("gp.gym_id", "=", gymId).where(inMonth("gp.created_at", month)).groupBy(["p.id", "p.name_en", "p.name_ar", sql`case when gp.pt_subscription_id is not null then 'pt' when gp.sale_id is not null then 'sale' else 'other' end`]).execute();
      const expenses = await db.selectFrom("gym_expenses").select(["category", (eb) => eb.fn.sum<string>("amount").as("s")])
        .where("gym_id", "=", gymId).where("voided_at", "is", null).where(sql<boolean>`to_char(spent_on, 'YYYY-MM') = ${month}`).groupBy("category").execute();
      const sales = await db.selectFrom("memberships").select([(eb) => eb.fn.coalesce(eb.fn.sum<string>("discount"), sql<string>`0`).as("d"), (eb) => eb.fn.countAll<string>().as("n")])
        .where("gym_id", "=", gymId).where("status", "<>", "cancelled").where(inMonth("created_at", month)).executeTakeFirstOrThrow();
      const owed = await db.selectFrom("memberships").where("gym_id", "=", gymId).where("status", "in", ["pending", "active", "frozen", "suspended", "expired"]).whereRef("amount_paid", "<", "price")
        .select([
          (eb) => eb.fn.coalesce(eb.fn.sum<string>(sql`price - amount_paid`), sql<string>`0`).as("all"),
          (eb) => eb.fn.coalesce(eb.fn.sum<string>(sql`price - amount_paid`).filterWhere("balance_due_on", "<=", t), sql<string>`0`).as("late"),
        ]).executeTakeFirstOrThrow();
      const prevIncome = await db.selectFrom("gym_payments").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), sql<string>`0`).as("s")).where("gym_id", "=", gymId).where(inMonth("created_at", prev)).executeTakeFirstOrThrow();
      const prevExp = await db.selectFrom("gym_expenses").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), sql<string>`0`).as("s")).where("gym_id", "=", gymId).where("voided_at", "is", null)
        .where(sql<boolean>`to_char(spent_on, 'YYYY-MM') = ${prev}`).executeTakeFirstOrThrow();
      const income = round2(byMethod.reduce((a, b) => a + Number(b.s), 0));
      const spent = round2(expenses.reduce((a, b) => a + Number(b.s), 0));
      return {
        month, income, expenses: spent, net: round2(income - spent),
        incomeByMethod: byMethod.map((b) => ({ method: b.method, amount: Number(b.s) })).sort((a, b) => b.amount - a.amount),
        incomeByPlan: byPlan.map((b) => ({ planId: b.id, nameEn: b.name_en ?? ({ pt: "Personal training", sale: "Cashier" }[b.kind] ?? "Other"), nameAr: b.name_ar ?? ({ pt: "تدريب شخصي", sale: "الكاشير" }[b.kind] ?? "أخرى"), amount: Number(b.s), count: Number(b.n) })).sort((a, b) => b.amount - a.amount),
        expensesByCategory: expenses.map((e) => ({ category: e.category, amount: Number(e.s) })).sort((a, b) => b.amount - a.amount),
        discounts: Number(sales.d), sales: Number(sales.n),
        outstanding: round2(Number(owed.all)), overdue: round2(Number(owed.late)),
        previous: { income: Number(prevIncome.s), expenses: Number(prevExp.s), net: round2(Number(prevIncome.s) - Number(prevExp.s)) },
      };
    },
  );

  // ------------------------------------------------------- Excel: export
  app.post(
    "/gyms/:gymId/members/export",
    {
      schema: {
        tags: ["gym members"], summary: "A link (valid 10 minutes) to download all members as an Excel file", params: GymParams,
        response: { 200: z.object({ url: z.string(), expiresAt: z.date() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("member.write", gymId);
      const exp = Math.floor(Date.now() / 1000) + EXPORT_TTL_S;
      const payload = `xm:${gymId}:${exp}`;
      await db.transaction().execute((tx) => audit(tx, req.auditCtx, { action: "member.exported", entityType: "gym", entityId: gymId, gymId }));
      return { url: `${baseUrl(req, publicApiUrl)}/x/members/${gymId}/${exp}/${sig(qrSecret, payload)}/members.xlsx`, expiresAt: new Date(exp * 1000) };
    },
  );

  // ------------------------------------------------------- Excel: import
  app.post(
    "/gyms/:gymId/members/import",
    {
      bodyLimit: 8_000_000,
      schema: {
        tags: ["gym members"], summary: "Bring members in from an Excel sheet. Check first with dryRun, then send again without it.",
        description: "Columns (Arabic or English headers): Name, Phone, Gender, Birth date, National ID, Plan, Ends on, Notes. Only Name is required. With Plan and Ends on, a paid membership ending on that date is added.",
        params: GymParams,
        body: z.object({ fileBase64: z.string().min(10).max(10_000_000), dryRun: z.boolean().default(true) }),
        response: {
          200: z.object({
            total: z.number(), ready: z.number(), imported: z.number(),
            errors: z.array(z.object({ row: z.number(), message: z.string() })),
            preview: z.array(z.object({ row: z.number(), fullName: z.string(), phone: z.string().nullable(), plan: z.string().nullable(), endsOn: z.string().nullable() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("member.write", gymId);
      req.authz.requireScope("membership.write", gymId);
      let sheet: unknown[][];
      try {
        sheet = (await readSheet(Buffer.from(req.body.fileBase64, "base64"))) as unknown[][];
      } catch {
        throw badRequest("This isn't an Excel (.xlsx) file we can read");
      }
      const plans = await db.selectFrom("membership_plans").select(["id", "name_en", "name_ar", "duration_days", "price", "visit_limit", "max_freeze_days"]).where("gym_id", "=", gymId).execute();
      const parsed = parseMemberSheet(sheet, plans, today());
      if (parsed.rows.length > 3000) throw badRequest("Up to 3,000 members at a time");
      const existing = new Set((await db.selectFrom("gym_members").select("phone").where("gym_id", "=", gymId).where("phone", "is not", null).where("status", "<>", "removed").execute()).map((m) => m.phone));
      const errors = [...parsed.errors];
      const seen = new Set<string>();
      const ready = parsed.rows.filter((r) => {
        if (!r.phone) return true;
        if (existing.has(r.phone)) { errors.push({ row: r.row, message: "Already a member (same phone)" }); return false; }
        if (seen.has(r.phone)) { errors.push({ row: r.row, message: "The same phone is on another row" }); return false; }
        seen.add(r.phone);
        return true;
      });
      errors.sort((a, b) => a.row - b.row);
      let imported = 0;
      if (!req.body.dryRun && ready.length) {
        const t = today();
        await db.transaction().execute(async (tx) => {
          await setActor(tx, req.user.id);
          for (const r of ready) {
            const m = await tx.insertInto("gym_members").values({
              gym_id: gymId, full_name: r.fullName, phone: r.phone, gender: r.gender, birth_date: r.birthDate, national_id: r.nationalId, notes: r.notes,
              join_code: joinCode(randomBytes), created_by: req.user.id,
            }).returning("id").executeTakeFirstOrThrow();
            if (r.plan && r.endsOn) {
              const startsOn = addDays(r.endsOn, -(r.plan.duration_days - 1));
              const status = r.endsOn < t ? "expired" : startsOn > t ? "pending" : "active";
              await tx.insertInto("memberships").values({
                gym_id: gymId, member_id: m.id, plan_id: r.plan.id, status, starts_on: startsOn, ends_on: r.endsOn, price: r.plan.price, list_price: r.plan.price,
                amount_paid: r.plan.price, visit_limit: r.plan.visit_limit, max_freeze_days: r.plan.max_freeze_days, created_by: req.user.id, status_reason: "imported",
              }).execute();
            }
            imported++;
          }
          await audit(tx, req.auditCtx, { action: "member.imported", entityType: "gym", entityId: gymId, gymId, after: { count: imported } });
        });
      }
      return {
        total: parsed.rows.length + parsed.errors.length, ready: ready.length, imported, errors: errors.slice(0, 200),
        preview: ready.slice(0, 20).map((r) => ({ row: r.row, fullName: r.fullName, phone: r.phone, plan: r.plan ? r.plan.name_ar : null, endsOn: r.endsOn })),
      };
    },
  );
};

// ------------------------------------------------------- public pages
export const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
const METHOD_AR: Record<string, string> = { cash: "كاش", card: "كارت", wallet: "محفظة", bank_transfer: "تحويل بنكي", online: "أونلاين" };

/** The receipt page and the Excel download, opened from signed links. */
export const publicFinanceRoutes: FastifyPluginAsync<{ db: Db; qrSecret: string }> = async (app, { db, qrSecret }) => {
  app.get<{ Params: { id: string; sig: string } }>("/r/:id/:sig", { schema: { hide: true } }, async (req, reply) => {
    const { id, sig: given } = req.params;
    if (!/^[0-9a-f-]{36}$/.test(id) || !sigOk(qrSecret, `rcpt:${id}`, given)) return reply.code(404).type("text/plain").send("Not found");
    const p = await db.selectFrom("gym_payments as gp").innerJoin("gyms as g", "g.id", "gp.gym_id")
      .leftJoin("gym_members as gm", "gm.id", "gp.member_id").leftJoin("memberships as m", "m.id", "gp.membership_id").leftJoin("membership_plans as pl", "pl.id", "m.plan_id")
      .leftJoin("gym_branches as b", "b.id", "gp.branch_id").leftJoin("profiles as pr", "pr.user_id", "gp.received_by")
      .select(["gp.receipt_no", "gp.amount", "gp.method", "gp.created_at", "g.name as gym", "gm.full_name", "pl.name_ar as plan", "m.starts_on", "m.ends_on", "m.price", "m.amount_paid",
        "m.discount", "b.name as branch", "pr.display_name as staff"])
      .where("gp.id", "=", id).executeTakeFirst();
    if (!p) return reply.code(404).type("text/plain").send("Not found");
    const when = new Intl.DateTimeFormat("ar-EG", { timeZone: "Africa/Cairo", dateStyle: "medium", timeStyle: "short" }).format(p.created_at);
    const egp = (n: string | number) => `${Number(n).toLocaleString("ar-EG", { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ج.م`;
    const rows: [string, string][] = [
      ["التاريخ", when], ...(p.full_name ? [["العضو", p.full_name] as [string, string]] : []), ...(p.plan ? [["الباقة", p.plan] as [string, string]] : []),
      ...(p.starts_on && p.ends_on ? [["المدة", `${p.starts_on} ← ${p.ends_on}`] as [string, string]] : []),
      ["طريقة الدفع", METHOD_AR[p.method] ?? p.method],
      ...(p.discount && Number(p.discount) > 0 ? [["الخصم", egp(p.discount)] as [string, string]] : []),
      ...(p.price && Number(p.amount_paid) < Number(p.price) ? [["المتبقي", egp(Number(p.price) - Number(p.amount_paid))] as [string, string]] : []),
      ...(p.branch ? [["الفرع", p.branch] as [string, string]] : []), ...(p.staff ? [["استلم", p.staff] as [string, string]] : []),
    ];
    const html = `<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>إيصال ${p.receipt_no} - ${esc(p.gym)}</title><style>
body{font-family:system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif;background:#f3f4f6;margin:0;padding:24px;color:#111}
.r{max-width:420px;margin:auto;background:#fff;border-radius:16px;padding:24px;box-shadow:0 2px 12px #0001}
h1{font-size:20px;margin:0}.n{color:#6b7280;font-size:14px;margin-top:4px}.a{font-size:32px;font-weight:700;margin:20px 0;color:#16a34a}
table{width:100%;border-collapse:collapse;font-size:15px}td{padding:8px 0;border-top:1px solid #eee}td:last-child{text-align:left;font-weight:600}
.f{color:#9ca3af;font-size:12px;text-align:center;margin-top:16px}@media print{body{background:#fff}.r{box-shadow:none}}
</style></head><body><div class="r"><h1>${esc(p.gym)}</h1><div class="n">إيصال رقم ${p.receipt_no}</div><div class="a">${egp(p.amount)}</div>
<table>${rows.map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join("")}</table><div class="f">GymMate</div></div></body></html>`;
    return reply.type("text/html; charset=utf-8").header("cache-control", "private, max-age=300").header("x-robots-tag", "noindex").send(html);
  });

  app.get<{ Params: { gymId: string; exp: string; sig: string } }>("/x/members/:gymId/:exp/:sig/members.xlsx", { schema: { hide: true } }, async (req, reply) => {
    const { gymId, exp, sig: given } = req.params;
    if (!/^[0-9a-f-]{36}$/.test(gymId) || !/^\d{10}$/.test(exp) || !sigOk(qrSecret, `xm:${gymId}:${exp}`, given)) return reply.code(404).type("text/plain").send("Not found");
    if (Number(exp) * 1000 < Date.now()) return reply.code(410).type("text/plain; charset=utf-8").send("انتهت صلاحية الرابط، صدّر تاني من التطبيق.");
    const t = localDate();
    const rows = await sql<{
      full_name: string; phone: string | null; gender: string | null; birth_date: string | null; national_id: string | null; join_code: string; status: string; notes: string; created_at: Date;
      plan: string | null; m_status: string | null; ends_on: string | null; price: string | null; amount_paid: string | null; last_visit: Date | null;
    }>`
      select gm.full_name, gm.phone, gm.gender, gm.birth_date::text, gm.national_id, gm.join_code, gm.status, gm.notes, gm.created_at,
             p.name_ar as plan, m.status as m_status, m.ends_on::text, m.price, m.amount_paid,
             (select max(c.created_at) from check_ins c where c.member_id = gm.id and c.result = 'ok') as last_visit
        from gym_members gm
        left join lateral (
          select * from memberships x where x.member_id = gm.id
           order by case x.status when 'active' then 0 when 'frozen' then 1 when 'suspended' then 2 when 'pending' then 3 else 4 end, x.ends_on desc limit 1
        ) m on true
        left join membership_plans p on p.id = m.plan_id
       where gm.gym_id = ${gymId} and gm.status <> 'removed'
       order by gm.created_at`.execute(db);
    const header = ["Name", "Phone", "Gender", "Birth date", "National ID", "Plan", "Status", "Ends on", "Days left", "Paid", "Balance", "Last visit", "Joined", "Join code", "Notes"]
      .map((value) => ({ value, fontWeight: "bold" as const }));
    const data = [header, ...rows.rows.map((r) => {
      const left = r.ends_on ? Math.max(0, Math.round((Date.parse(r.ends_on) - Date.parse(t)) / 86_400_000) + 1) : null;
      return [
        { value: r.full_name }, { value: r.phone ?? "" }, { value: r.gender ?? "" }, { value: r.birth_date ?? "" }, { value: r.national_id ?? "" },
        { value: r.plan ?? "" }, { value: r.m_status ?? "none" }, { value: r.ends_on ?? "" }, { value: left ?? "", type: left === null ? String : Number },
        { value: r.amount_paid === null ? "" : Number(r.amount_paid), type: r.amount_paid === null ? String : Number },
        { value: r.price === null ? "" : Math.max(0, Number(r.price) - Number(r.amount_paid)), type: r.price === null ? String : Number },
        { value: r.last_visit ? r.last_visit.toISOString().slice(0, 10) : "" }, { value: r.created_at.toISOString().slice(0, 10) }, { value: r.join_code }, { value: r.notes },
      ];
    })];
    const buf = await writeXlsxFile(data as never, { rightToLeft: true, columns: [{ width: 24 }, { width: 16 }, { width: 8 }, { width: 12 }, { width: 16 }, { width: 18 }, { width: 10 }, { width: 12 }, { width: 9 }, { width: 10 }, { width: 10 }, { width: 12 }, { width: 12 }, { width: 11 }, { width: 30 }] } as never).toBuffer();
    return reply
      .type("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      .header("content-disposition", `attachment; filename="members-${t}.xlsx"`)
      .header("cache-control", "no-store")
      .send(buf);
  });
};

// --------------------------------------------------------- import parsing
type PlanRow = { id: string; name_en: string; name_ar: string; duration_days: number; price: string; visit_limit: number | null; max_freeze_days: number };
export interface ImportRow {
  row: number; fullName: string; phone: string | null; gender: "male" | "female" | null; birthDate: string | null; nationalId: string | null;
  plan: PlanRow | null; endsOn: string | null; notes: string;
}

const HEADERS: Record<string, string[]> = {
  name: ["name", "full name", "member", "الاسم", "اسم", "الإسم", "اسم العضو", "الاسم بالكامل"],
  phone: ["phone", "mobile", "phone number", "الموبايل", "التليفون", "الهاتف", "رقم الموبايل", "رقم التليفون", "موبايل", "تليفون"],
  gender: ["gender", "sex", "النوع", "الجنس"],
  birth: ["birth date", "birthday", "date of birth", "dob", "تاريخ الميلاد", "الميلاد"],
  nid: ["national id", "id number", "الرقم القومي", "رقم قومي", "الرقم القومى"],
  plan: ["plan", "package", "subscription", "الباقة", "الاشتراك", "نوع الاشتراك", "الباقه"],
  ends: ["ends on", "end date", "expiry", "expires", "تاريخ الانتهاء", "ينتهي", "الانتهاء", "نهاية الاشتراك"],
  notes: ["notes", "note", "ملاحظات", "ملاحظة"],
};
const norm = (s: string) => s.trim().toLowerCase().replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي").replace(/\s+/g, " ");
const toDigits = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0));

/** Phone in E.164; Egyptian local numbers (01xxxxxxxxx) get +20. */
export function normalizePhone(v: unknown): string | null | false {
  if (v === null || v === undefined || v === "") return null;
  let s = toDigits(String(v)).replace(/[\s\-().]/g, "");
  if (/^1[0125]\d{8}$/.test(s)) s = `0${s}`; // a number cell drops the leading 0
  if (/^01[0125]\d{8}$/.test(s)) return `+2${s}`;
  if (/^00\d{8,15}$/.test(s)) return `+${s.slice(2)}`;
  if (/^20\d{10}$/.test(s)) return `+${s}`;
  if (/^\+\d{8,15}$/.test(s)) return s;
  return false;
}

function toDate(v: unknown): string | null | false {
  if (v === null || v === undefined || v === "") return null;
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? false : v.toISOString().slice(0, 10);
  if (typeof v === "number") {
    // Excel serial day number.
    const d = new Date(Date.UTC(1899, 11, 30) + Math.round(v) * 86_400_000);
    return d.getUTCFullYear() > 1900 && d.getUTCFullYear() < 2200 ? d.toISOString().slice(0, 10) : false;
  }
  const s = toDigits(String(v)).trim();
  let m = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/.exec(s);
  if (m) return iso(+m[1]!, +m[2]!, +m[3]!);
  m = /^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$/.exec(s); // day/month/year, as written in Egypt
  if (m) return iso(+m[3]!, +m[2]!, +m[1]!);
  return false;
}
const iso = (y: number, mo: number, d: number) => {
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d && y > 1900 && y < 2200 ? dt.toISOString().slice(0, 10) : false;
};

export function parseMemberSheet(sheet: unknown[][], plans: PlanRow[], today: string): { rows: ImportRow[]; errors: { row: number; message: string }[] } {
  const headerAt = sheet.findIndex((r) => r.some((c) => typeof c === "string" && HEADERS.name!.map(norm).includes(norm(c))));
  if (headerAt < 0) throw badRequest("Couldn't find a Name (الاسم) column in the first sheet");
  const header = sheet[headerAt]!.map((c) => (typeof c === "string" ? norm(c) : ""));
  const col = Object.fromEntries(Object.entries(HEADERS).map(([k, names]) => [k, header.findIndex((h) => names.map(norm).includes(h))])) as Record<keyof typeof HEADERS, number>;
  const planBy = new Map<string, PlanRow>();
  for (const p of plans) { planBy.set(norm(p.name_en), p); planBy.set(norm(p.name_ar), p); }
  const rows: ImportRow[] = [];
  const errors: { row: number; message: string }[] = [];
  sheet.slice(headerAt + 1).forEach((r, i) => {
    const rowNo = headerAt + i + 2;
    const cell = (k: string) => (col[k]! >= 0 ? r[col[k]!] : null);
    const str = (k: string) => { const v = cell(k); return v === null || v === undefined ? "" : String(v).trim(); };
    if (r.every((c) => c === null || c === undefined || String(c).trim() === "")) return;
    const fail = (message: string) => errors.push({ row: rowNo, message });
    const fullName = str("name");
    if (fullName.length < 2 || fullName.length > 80) return fail("Name is missing or too long");
    const phone = normalizePhone(cell("phone"));
    if (phone === false) return fail(`Phone "${str("phone")}" isn't a valid number`);
    const g = norm(str("gender"));
    const gender = !g ? null : ["male", "m", "ذكر", "ولد", "رجل"].includes(g) ? "male" : ["female", "f", "انثي", "بنت", "ست", "سيده"].includes(g) ? "female" : undefined;
    if (gender === undefined) return fail(`Gender "${str("gender")}" should be male or female`);
    const birthDate = toDate(cell("birth"));
    if (birthDate === false || (birthDate && (birthDate >= today || birthDate < "1900-01-02"))) return fail("Birth date isn't a valid date");
    const nid = toDigits(str("nid")).replace(/\s/g, "") || null;
    if (nid && !/^\d{14}$/.test(nid)) return fail("National ID must be 14 digits");
    const planName = str("plan");
    const plan = planName ? planBy.get(norm(planName)) ?? null : null;
    if (planName && !plan) return fail(`No plan named "${planName}" in this gym`);
    const endsOn = toDate(cell("ends"));
    if (endsOn === false) return fail("Ends-on isn't a valid date");
    if (endsOn && !plan) return fail("An end date needs a plan");
    rows.push({ row: rowNo, fullName, phone, gender, birthDate, nationalId: nid, plan, endsOn: plan ? endsOn : null, notes: str("notes").slice(0, 1000) });
  });
  return { rows, errors };
}
