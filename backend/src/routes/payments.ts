import { z } from "zod";
import type { FastifyPluginAsyncZod, ZodTypeProvider } from "fastify-type-provider-zod";
import type { FastifyRequest } from "fastify";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, conflict, forbidden, notFound } from "../lib/errors.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import type { PaymentProvider } from "../payments/provider.js";
import { TestProvider } from "../payments/test-provider.js";
import {
  applyPaymentResult, walletView, refundOrder, requestPayout, reviewPayout, startCheckout, type Order, type PaymentSettings,
} from "../services/payments.js";
import { bestOffer, localDate, publicOffers } from "../services/memberships.js";
import { PREMIUM_DAYS, premiumUntil } from "../services/premium.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";

const OrderOut = z.object({
  id: z.string(), kind: z.string(), title: z.string(), amount: z.number(), currency: z.string(), status: z.string(), provider: z.string(),
  checkoutUrl: z.string().nullable(), failureReason: z.string().nullable(), paidAt: z.date().nullable(), refundedAt: z.date().nullable(),
  createdAt: z.date(), itemId: z.string().nullable(), payeeType: z.string(), payeeId: z.string().nullable(), delivered: z.boolean(),
});
export const toOrder = (o: Order) => ({
  id: o.id, kind: o.kind, title: o.title, amount: Number(o.amount), currency: o.currency, status: o.status, provider: o.provider,
  checkoutUrl: o.status === "pending" ? o.checkout_url : null, failureReason: o.failure_reason, paidAt: o.paid_at, refundedAt: o.refunded_at,
  createdAt: o.created_at, itemId: o.coach_package_id ?? o.plan_id ?? o.pass_plan_id ?? null, payeeType: o.payee_type, payeeId: o.payee_id, delivered: o.fulfilled_ref !== null,
});
const AdminOrderOut = OrderOut.extend({ userId: z.string(), commissionAmount: z.number(), payeeAmount: z.number(), providerTxnId: z.string().nullable() });

const PackageIn = z.object({
  titleEn: z.string().trim().min(2).max(80),
  titleAr: z.string().trim().min(2).max(80),
  description: z.string().trim().max(1000).default(""),
  mode: z.enum(["online", "in_gym"]).default("online"),
  durationDays: z.number().int().min(7).max(365),
  price: z.number().min(50).max(100_000).multipleOf(0.01),
});
const PackageOut = z.object({
  id: z.string(), coachUserId: z.string(), titleEn: z.string(), titleAr: z.string(), description: z.string(), mode: z.string(),
  durationDays: z.number(), price: z.number(), status: z.string(),
});
type PackageRow = { id: string; coach_user_id: string; title_en: string; title_ar: string; description: string; mode: string; duration_days: number; price: string; status: string };
const toPackage = (p: PackageRow) => ({
  id: p.id, coachUserId: p.coach_user_id, titleEn: p.title_en, titleAr: p.title_ar, description: p.description, mode: p.mode,
  durationDays: p.duration_days, price: Number(p.price), status: p.status,
});

export const WalletOut = z.object({
  available: z.number(), pending: z.number(), lifetimeSales: z.number(), holdDays: z.number(),
  openPayout: z.object({ id: z.string(), amount: z.number(), method: z.string(), destination: z.string(), createdAt: z.date() }).nullable(),
  entries: z.array(z.object({ id: z.string(), kind: z.string(), amount: z.number(), title: z.string().nullable(), availableAt: z.date(), createdAt: z.date() })),
});
const PayoutIn = z.object({
  amount: z.number().min(100).max(1_000_000).multipleOf(0.01),
  method: z.enum(["instapay", "bank_transfer", "mobile_wallet"]),
  destination: z.string().trim().min(4).max(120),
});
const PayoutOut = z.object({
  id: z.string(), accountType: z.string(), accountId: z.string(), amount: z.number(), method: z.string(), destination: z.string(), status: z.string(),
  reference: z.string().nullable(), note: z.string().nullable(), createdAt: z.date(), reviewedAt: z.date().nullable(),
});
type PayoutRow = { id: string; account_type: string; account_id: string; amount: string; method: string; destination: string; status: string; reference: string | null; note: string | null; created_at: Date; reviewed_at: Date | null };
const toPayout = (p: PayoutRow) => ({
  id: p.id, accountType: p.account_type, accountId: p.account_id, amount: Number(p.amount), method: p.method, destination: p.destination, status: p.status,
  reference: p.reference, note: p.note, createdAt: p.created_at, reviewedAt: p.reviewed_at,
});

const unavailable = () => new ApiError(503, "payments_unavailable", "Online payments aren't set up yet");

const html = (title: string, body: string) => `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title}</title><style>body{font-family:system-ui,sans-serif;max-width:420px;margin:40px auto;padding:0 20px;color:#111}h1{font-size:22px}
.card{border:1px solid #ddd;border-radius:16px;padding:20px;margin:16px 0}.amt{font-size:32px;font-weight:700}
button{width:100%;padding:16px;font-size:18px;border-radius:12px;border:0;margin-top:12px}.pay{background:#16a34a;color:#fff}.no{background:#eee}
.note{color:#666;font-size:14px}</style></head><body>${body}</body></html>`;
const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

export const paymentRoutes: FastifyPluginAsyncZod<{
  db: Db; provider: PaymentProvider | null; settings: PaymentSettings; publicApiUrl?: string | undefined; freeAiLimit?: number; premiumAiLimit?: number;
}> = async (
  app,
  { db, provider, settings, publicApiUrl, freeAiLimit = 10, premiumAiLimit = 40 },
) => {
  const baseUrl = (req: FastifyRequest) => publicApiUrl ?? `${req.protocol}://${req.headers.host}`;

  // ---- Provider callbacks and pages (no sign-in) ----
  await app.register(async (pubBase) => {
    const pub = pubBase.withTypeProvider<ZodTypeProvider>();
    pub.post(
      "/payments/paymob/callback",
      { schema: { tags: ["payments"], summary: "Paymob transaction callback (HMAC-verified)", security: [], querystring: z.object({ hmac: z.string().max(256).optional() }).passthrough() } },
      async (req, reply) => {
        if (!provider || provider.name !== "paymob") return reply.code(404).send({ error: { code: "not_found", message: "Not found" } });
        const r = provider.parseCallback(req.query as Record<string, unknown>, req.body);
        const out = await applyPaymentResult(db, "paymob", r, req.body, settings);
        if (!r.verified) req.log.warn({ orderId: r.orderId }, "paymob callback with a bad signature");
        // Paymob only needs a 200; nothing else is returned to it.
        return reply.code(200).send({ ok: true, changed: out.changed });
      },
    );

    pub.get(
      "/payments/return",
      { schema: { tags: ["payments"], summary: "Page shown after checkout; the app checks the order itself", security: [], hide: true } },
      async (_req, reply) =>
        reply.type("text/html").send(html("GymMate", `<h1>رجّع للأبلكيشن</h1><p>هنأكد الدفع في الأبلكيشن خلال ثواني.</p><p class="note">Return to the GymMate app. Your payment is confirmed there in a few seconds.</p>`)),
    );

    if (provider instanceof TestProvider) {
      const P = z.object({ orderId: Uuid });
      pub.get(
        "/payments/test/checkout/:orderId",
        { schema: { tags: ["payments"], summary: "Test checkout page (development only)", security: [], hide: true, params: P, querystring: z.object({ sig: z.string().max(128) }) } },
        async (req, reply) => {
          const o = await db.selectFrom("orders").selectAll().where("id", "=", req.params.orderId).executeTakeFirst();
          if (!o || !provider.checkSig(o.id, req.query.sig)) return reply.code(404).type("text/html").send(html("GymMate", "<h1>Not found</h1>"));
          const payload = JSON.stringify({ orderId: o.id, sig: req.query.sig, amount: Number(o.amount) });
          return reply.type("text/html").send(html("GymMate test checkout", `
<h1>دفع تجريبي · Test checkout</h1>
<p class="note">ده سيرفر التطوير: مفيش فلوس حقيقية بتتحرك. This is the development server; no real money moves.</p>
<div class="card"><div>${esc(o.title)}</div><div class="amt">${Number(o.amount).toFixed(2)} EGP</div><div class="note">Status: <b id="st">${o.status}</b></div></div>
<button class="pay" onclick="go('pay')">ادفع · Pay</button><button class="no" onclick="go('decline')">ارفض · Decline</button>
<script>const p=${payload};async function go(outcome){document.querySelectorAll('button').forEach(b=>b.disabled=true);
const r=await fetch(location.pathname,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({...p,outcome})});
const j=await r.json();document.getElementById('st').textContent=j.status;location.href='${baseUrl(req)}/api/v1/payments/return';}</script>`));
        },
      );
      pub.post(
        "/payments/test/checkout/:orderId",
        {
          schema: {
            tags: ["payments"], summary: "Test checkout result (development only)", security: [], hide: true, params: P,
            body: z.object({ orderId: Uuid, sig: z.string().max(128), outcome: z.enum(["pay", "decline"]), amount: z.number().optional() }),
            response: { 200: z.object({ status: z.string().nullable() }), ...errorResponses },
          },
        },
        async (req) => {
          if (req.body.orderId !== req.params.orderId) throw notFound("Order");
          const r = provider.parseCallback({}, req.body);
          const out = await applyPaymentResult(db, "test", r, req.body, settings);
          return { status: out.status };
        },
      );
    }
  });

  // ---- Signed-in routes ----
  await app.register(async (sBase) => {
    const s = sBase.withTypeProvider<ZodTypeProvider>();
    s.addHook("onRequest", s.authenticate);

    // Coach packages
    const coachOnly = async (userId: string) => {
      const c = await db.selectFrom("coach_profiles").select(["user_id", "status"]).where("user_id", "=", userId).executeTakeFirst();
      if (!c) throw forbidden("Create your coach profile first");
      return c;
    };
    s.get("/coach/packages", { schema: { tags: ["payments"], summary: "My coaching packages", response: { 200: z.object({ items: z.array(PackageOut) }), ...errorResponses } } }, async (req) => {
      await coachOnly(req.user.id);
      const rows = await db.selectFrom("coach_packages").selectAll().where("coach_user_id", "=", req.user.id).orderBy("status").orderBy("price").execute();
      return { items: rows.map(toPackage) };
    });
    s.post("/coach/packages", { schema: { tags: ["payments"], summary: "Create a coaching package", body: PackageIn, response: { 201: PackageOut, ...errorResponses } } }, async (req, reply) => {
      await coachOnly(req.user.id);
      const b = req.body;
      const count = await db.selectFrom("coach_packages").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).where("status", "=", "active").executeTakeFirstOrThrow();
      if (Number(count.n) >= 10) throw conflict("Up to 10 active packages");
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("coach_packages").values({
          coach_user_id: req.user.id, title_en: b.titleEn, title_ar: b.titleAr, description: b.description, mode: b.mode, duration_days: b.durationDays, price: b.price,
        }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "coach_package.created", entityType: "coach_package", entityId: r.id, after: b });
        return r;
      });
      return reply.code(201).send(toPackage(row));
    });
    s.patch(
      "/coach/packages/:id",
      { schema: { tags: ["payments"], summary: "Edit or archive a package (sold ones keep their price)", params: z.object({ id: Uuid }), body: patchOf(PackageIn).extend({ status: z.enum(["active", "archived"]).optional() }), response: { 200: PackageOut, ...errorResponses } } },
      async (req) => {
        const b = req.body;
        return db.transaction().execute(async (tx) => {
          const before = await tx.selectFrom("coach_packages").selectAll().where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).forUpdate().executeTakeFirst();
          if (!before) throw notFound("Package");
          const r = await tx.updateTable("coach_packages").set({
            ...(b.titleEn !== undefined && { title_en: b.titleEn }), ...(b.titleAr !== undefined && { title_ar: b.titleAr }),
            ...(b.description !== undefined && { description: b.description }), ...(b.mode !== undefined && { mode: b.mode }),
            ...(b.durationDays !== undefined && { duration_days: b.durationDays }), ...(b.price !== undefined && { price: b.price }),
            ...(b.status !== undefined && { status: b.status }),
          }).where("id", "=", before.id).returningAll().executeTakeFirstOrThrow();
          await audit(tx, req.auditCtx, { action: "coach_package.updated", entityType: "coach_package", entityId: r.id, before: toPackage(before), after: toPackage(r) });
          return toPackage(r);
        });
      },
    );
    s.get(
      "/coaches/:userId/packages",
      { schema: { tags: ["payments"], summary: "A published coach's packages", params: z.object({ userId: Uuid }), response: { 200: z.object({ items: z.array(PackageOut), paymentsEnabled: z.boolean() }), ...errorResponses } } },
      async (req) => {
        const rows = await db.selectFrom("coach_packages as p").innerJoin("coach_profiles as c", "c.user_id", "p.coach_user_id").selectAll("p")
          .where("p.coach_user_id", "=", req.params.userId).where("p.status", "=", "active").where("c.status", "=", "published").orderBy("p.price").execute();
        return { items: rows.map(toPackage), paymentsEnabled: provider !== null };
      },
    );

    // Gym plans members can buy in the app
    s.get(
      "/gyms/:gymId/online-plans",
      {
        schema: {
          tags: ["payments"], summary: "Plans this gym sells in the app", params: z.object({ gymId: Uuid }),
          response: {
            200: z.object({
              items: z.array(z.object({
                id: z.string(), nameEn: z.string(), nameAr: z.string(), durationDays: z.number(), price: z.number(), visitLimit: z.number().nullable(),
                // Price after the gym's best open offer today, which checkout charges.
                offerPrice: z.number().nullable(), offerName: z.string().nullable(), offerEndsOn: z.string().nullable(),
              })),
              paymentsEnabled: z.boolean(),
            }),
            ...errorResponses,
          },
        },
      },
      async (req) => {
        const rows = await db.selectFrom("membership_plans as p").innerJoin("gyms as g", "g.id", "p.gym_id")
          .select(["p.id", "p.name_en", "p.name_ar", "p.duration_days", "p.price", "p.visit_limit"])
          .where("p.gym_id", "=", req.params.gymId).where("p.status", "=", "active").where("p.sell_online", "=", true).where("g.status", "=", "active")
          .where("g.verification_status", "=", "verified")
          .orderBy("p.price").execute();
        const today = localDate();
        const offers = await publicOffers(db, [req.params.gymId], today);
        return {
          items: rows.map((p) => {
            const price = Number(p.price);
            const best = bestOffer(offers, p.id, price, today, true);
            return {
              id: p.id, nameEn: p.name_en, nameAr: p.name_ar, durationDays: p.duration_days, price, visitLimit: p.visit_limit,
              offerPrice: best ? Math.round((price - best.discount) * 100) / 100 : null, offerName: best?.offer.name ?? null, offerEndsOn: best?.offer.ends_on ?? null,
            };
          }),
          paymentsEnabled: provider !== null,
        };
      },
    );

    // Checkout and the buyer's orders
    s.post(
      "/checkout",
      {
        config: { rateLimit: { max: 20, timeWindow: "1 minute" } },
        schema: {
          tags: ["payments"], summary: "Start paying for a coach package, a gym plan, a GymMate Pass or Premium. Open checkoutUrl, then poll GET /me/orders/:id.",
          body: z.object({ kind: z.enum(["coach_package", "gym_plan", "premium", "pass"]), itemId: Uuid.optional().describe("Not used for premium"), idempotencyKey: z.string().min(8).max(80), code: z.string().trim().min(3).max(20).optional() }),
          response: { 200: OrderOut, 201: OrderOut, ...errorResponses, 503: errorResponses[400] },
        },
      },
      async (req, reply) => {
        if (!provider) throw unavailable();
        const o = await startCheckout(db, provider, settings, req.user, { kind: req.body.kind, itemId: req.body.itemId, code: req.body.kind === "coach_package" ? req.body.code : undefined }, req.body.idempotencyKey, baseUrl(req));
        return reply.code(201).send(toOrder(o));
      },
    );
    s.get(
      "/me/premium",
      {
        schema: {
          tags: ["payments"], summary: "GymMate Premium: whether it's sold, its price, and until when I have it",
          response: { 200: z.object({ available: z.boolean(), price: z.number().nullable(), days: z.number(), activeUntil: z.string().nullable(), aiDailyLimit: z.number(), freeAiDailyLimit: z.number() }), ...errorResponses },
        },
      },
      async (req) => ({
        available: provider !== null && !!settings.premiumPrice, price: settings.premiumPrice ?? null, days: PREMIUM_DAYS,
        activeUntil: await premiumUntil(db, req.user.id), aiDailyLimit: premiumAiLimit, freeAiDailyLimit: freeAiLimit,
      }),
    );
    s.get("/me/orders", { schema: { tags: ["payments"], summary: "My payments", querystring: PageQuery, response: { 200: z.object({ items: z.array(OrderOut), nextCursor: z.string().nullable() }), ...errorResponses } } }, async (req) => {
      const c = decodeCursor(req.query.cursor);
      let q = db.selectFrom("orders").selectAll().where("user_id", "=", req.user.id);
      if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("created_at", "id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await q.orderBy("created_at", "desc").orderBy("id", "desc").limit(req.query.limit + 1).execute();
      const p = page(rows, req.query.limit);
      return { items: p.items.map(toOrder), nextCursor: p.nextCursor };
    });
    s.get("/me/orders/:id", { schema: { tags: ["payments"], summary: "One of my payments", params: z.object({ id: Uuid }), response: { 200: OrderOut, ...errorResponses } } }, async (req) => {
      const o = await db.selectFrom("orders").selectAll().where("id", "=", req.params.id).where("user_id", "=", req.user.id).executeTakeFirst();
      if (!o) throw notFound("Order");
      return toOrder(o);
    });

    // Wallets and payouts
    const wallet = (account: "coach" | "gym", id: string) => walletView(db, account, id, settings.holdDays);
    s.get("/coach/wallet", { schema: { tags: ["payments"], summary: "My coaching earnings", response: { 200: WalletOut, ...errorResponses } } }, async (req) => {
      await coachOnly(req.user.id);
      return wallet("coach", req.user.id);
    });
    s.post("/coach/payouts", { schema: { tags: ["payments"], summary: "Withdraw available earnings", body: PayoutIn, response: { 201: PayoutOut, ...errorResponses } } }, async (req, reply) => {
      await coachOnly(req.user.id);
      const p = await requestPayout(db, { account: "coach", id: req.user.id, ...req.body, userId: req.user.id });
      await audit(db, req.auditCtx, { action: "payout.requested", entityType: "payout", entityId: p.id, after: { account: "coach", amount: req.body.amount, method: req.body.method } });
      return reply.code(201).send(toPayout(p));
    });
    const G = z.object({ gymId: Uuid });
    s.get("/gyms/:gymId/wallet", { schema: { tags: ["payments"], summary: "The gym's online sales balance", params: G, response: { 200: WalletOut, ...errorResponses } } }, async (req) => {
      const scope = req.authz.requireScope("revenue.read", req.params.gymId);
      if (!scope.all) throw forbidden("Only gym-wide staff can see the wallet");
      return wallet("gym", req.params.gymId);
    });
    s.post("/gyms/:gymId/payouts", { schema: { tags: ["payments"], summary: "Withdraw the gym's available balance", params: G, body: PayoutIn, response: { 201: PayoutOut, ...errorResponses } } }, async (req, reply) => {
      req.authz.require("gym.update", req.params.gymId);
      req.authz.require("revenue.read", req.params.gymId);
      const p = await requestPayout(db, { account: "gym", id: req.params.gymId, ...req.body, userId: req.user.id });
      await audit(db, req.auditCtx, { action: "payout.requested", entityType: "payout", entityId: p.id, gymId: req.params.gymId, after: { amount: req.body.amount, method: req.body.method } });
      return reply.code(201).send(toPayout(p));
    });

    // Platform finance
    s.get(
      "/admin/orders",
      { schema: { tags: ["admin"], summary: "Orders", querystring: PageQuery.extend({ status: z.enum(["pending", "paid", "failed", "expired", "refunded"]).optional() }), response: { 200: z.object({ items: z.array(AdminOrderOut), nextCursor: z.string().nullable() }), ...errorResponses } } },
      async (req) => {
        if (!req.authz.canPlatform("platform.admin") && !req.authz.canPlatform("platform.support")) throw forbidden();
        const c = decodeCursor(req.query.cursor);
        let q = db.selectFrom("orders").selectAll();
        if (req.query.status) q = q.where("status", "=", req.query.status);
        if (c) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("created_at", "id"), "<", tuple(new Date(c.createdAt), c.id)));
        const rows = await q.orderBy("created_at", "desc").orderBy("id", "desc").limit(req.query.limit + 1).execute();
        const p = page(rows, req.query.limit);
        return {
          items: p.items.map((o) => ({ ...toOrder(o), userId: o.user_id, commissionAmount: Number(o.commission_amount), payeeAmount: Number(o.payee_amount), providerTxnId: o.provider_txn_id })),
          nextCursor: p.nextCursor,
        };
      },
    );
    s.post(
      "/admin/orders/:id/refund",
      { schema: { tags: ["admin"], summary: "Refund a paid order in full", params: z.object({ id: Uuid }), body: z.object({ reason: z.string().trim().min(3).max(300) }), response: { 200: OrderOut, ...errorResponses, 503: errorResponses[400] } } },
      async (req) => {
        req.authz.requirePlatform("platform.admin");
        if (!provider) throw unavailable();
        const o = await refundOrder(db, provider, req.params.id);
        await audit(db, req.auditCtx, { action: "order.refunded", entityType: "order", entityId: o.id, after: { reason: req.body.reason, amount: Number(o.amount) } });
        return toOrder(o);
      },
    );
    s.get(
      "/admin/payouts",
      { schema: { tags: ["admin"], summary: "Payout requests", querystring: z.object({ status: z.enum(["requested", "paid", "rejected"]).default("requested") }), response: { 200: z.object({ items: z.array(PayoutOut.extend({ accountName: z.string().nullable() })) }), ...errorResponses } } },
      async (req) => {
        req.authz.requirePlatform("platform.admin");
        const rows = await db.selectFrom("payouts as p").leftJoin("coach_profiles as c", (j) => j.onRef("c.user_id", "=", "p.account_id").on("p.account_type", "=", "coach"))
          .leftJoin("gyms as g", (j) => j.onRef("g.id", "=", "p.account_id").on("p.account_type", "=", "gym"))
          .leftJoin("sellers as v", (j) => j.onRef("v.id", "=", "p.account_id").on("p.account_type", "=", "seller"))
          .selectAll("p").select(["c.display_name", "g.name as gym_name", "v.name as seller_name"]).where("p.status", "=", req.query.status).orderBy("p.created_at").limit(200).execute();
        return { items: rows.map((r) => ({ ...toPayout(r), accountName: r.display_name ?? r.gym_name ?? r.seller_name ?? null })) };
      },
    );
    s.post(
      "/admin/payouts/:id/review",
      {
        schema: {
          tags: ["admin"], summary: "Mark a payout as sent, or reject it (the amount goes back to the balance)", params: z.object({ id: Uuid }),
          body: z.discriminatedUnion("status", [z.object({ status: z.literal("paid"), reference: z.string().trim().min(2).max(120) }), z.object({ status: z.literal("rejected"), note: z.string().trim().min(2).max(300) })]),
          response: { 200: PayoutOut, ...errorResponses },
        },
      },
      async (req) => {
        req.authz.requirePlatform("platform.admin");
        const p = await reviewPayout(db, req.params.id, req.body, req.user.id);
        await audit(db, req.auditCtx, { action: `payout.${req.body.status}`, entityType: "payout", entityId: p.id, after: req.body });
        return toPayout(p);
      },
    );
    s.get(
      "/admin/finance/summary",
      { schema: { tags: ["admin"], summary: "Sales, commission and balances owed", response: { 200: z.object({ today: z.string(), salesMonth: z.number(), commissionMonth: z.number(), refundsMonth: z.number(), owedToPayees: z.number(), openPayouts: z.number() }), ...errorResponses } } },
      async (req) => {
        req.authz.requirePlatform("platform.admin");
        const today = localDate();
        const month = `${today.slice(0, 7)}-01`;
        const r = await db.selectFrom("orders").select([
          (eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("sales"),
          (eb) => eb.fn.coalesce(eb.fn.sum<string>("commission_amount"), eb.lit(0)).as("commission"),
        ]).where("status", "in", ["paid", "refunded"]).where("paid_at", ">=", new Date(`${month}T00:00:00+02:00`)).executeTakeFirstOrThrow();
        const refunds = await db.selectFrom("orders").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("v")).where("status", "=", "refunded")
          .where("refunded_at", ">=", new Date(`${month}T00:00:00+02:00`)).executeTakeFirstOrThrow();
        const owed = await db.selectFrom("ledger_entries").select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("v")).where("account_type", "<>", "platform").executeTakeFirstOrThrow();
        const open = await db.selectFrom("payouts").select((eb) => eb.fn.countAll<string>().as("n")).where("status", "=", "requested").executeTakeFirstOrThrow();
        return { today, salesMonth: Number(r.sales), commissionMonth: Number(r.commission), refundsMonth: Number(refunds.v), owedToPayees: Number(owed.v), openPayouts: Number(open.n) };
      },
    );
  });
};
