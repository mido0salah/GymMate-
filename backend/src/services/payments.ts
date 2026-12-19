import { randomBytes } from "node:crypto";
import { sql, type Kysely, type Transaction } from "kysely";
import type { AccountType, DB, OrdersTable } from "../db/types.js";
import type { Selectable } from "kysely";
import { ApiError, badRequest, conflict, notFound } from "../lib/errors.js";
import { joinCode } from "../lib/qr.js";
import type { PaymentProvider, PaymentResult } from "../payments/provider.js";
import { activateLink, closeLink } from "./coaching.js";
import { PLATFORM_PAYEE, PREMIUM_DAYS } from "./premium.js";
import { addDays, bestOffer, createMembership, localDate, publicOffers, setActor } from "./memberships.js";
import { fulfilPass } from "./pass.js";

type Tx = Kysely<DB> | Transaction<DB>;
export type Order = Selectable<OrdersTable>;

export interface PaymentSettings {
  commissionCoach: number;
  commissionGym: number;
  commissionShop: number;
  /** Pickup gym's share of shop goods, out of commissionShop. */
  pickupGymShare: number;
  /** A recommending gym's share of coaching sold to its members, out of commissionCoach. */
  coachGymShare?: number;
  /** GymMate Premium price per 30 days; unset means it isn't sold. */
  premiumPrice?: number | undefined;
  holdDays: number;
}

/** Puts a shop order's reserved stock back (once). */
export async function releaseStock(tx: Tx, orderId: string) {
  const so = await tx.updateTable("shop_orders").set({ stock_released: true }).where("order_id", "=", orderId).where("stock_released", "=", false)
    .where("status", "in", ["awaiting_payment", "paid", "preparing", "cancelled", "refunded"]).returning("id").executeTakeFirst();
  if (!so) return;
  const items = await tx.selectFrom("shop_order_items").select(["product_id", "quantity"]).where("shop_order_id", "=", so.id).execute();
  for (const i of items) await tx.updateTable("products").set((eb) => ({ stock: eb("stock", "+", i.quantity) })).where("id", "=", i.product_id).execute();
}

/** Takes stock again for a shop order whose reservation was released (late payment). */
async function reserveAgain(tx: Transaction<DB>, shopOrderId: string) {
  const items = await tx.selectFrom("shop_order_items").select(["product_id", "quantity", "title"]).where("shop_order_id", "=", shopOrderId).execute();
  for (const i of items) {
    const ok = await tx.updateTable("products").set((eb) => ({ stock: eb("stock", "-", i.quantity) })).where("id", "=", i.product_id).where("stock", ">=", i.quantity).executeTakeFirst();
    if (!ok.numUpdatedRows) throw conflict(`${i.title} is out of stock`);
  }
  await tx.updateTable("shop_orders").set({ stock_released: false }).where("id", "=", shopOrderId).execute();
}

const round2 = (n: number) => Math.round(n * 100) / 100;

/** Platform commission and the payee's share, rounded to piasters. */
export function splitAmount(amount: number, rate: number) {
  const commission = round2(amount * rate);
  return { commission, payee: round2(amount - commission) };
}

export async function notify(
  tx: Tx,
  userId: string,
  n: { type: string; titleEn: string; titleAr: string; bodyEn?: string; bodyAr?: string; data?: Record<string, unknown>; dedupeKey?: string },
): Promise<void> {
  await tx
    .insertInto("notifications")
    .values({
      user_id: userId, type: n.type, title_en: n.titleEn, title_ar: n.titleAr, body_en: n.bodyEn ?? "", body_ar: n.bodyAr ?? "",
      data: JSON.stringify(n.data ?? {}), dedupe_key: n.dedupeKey ?? null,
    })
    .onConflict((oc) => oc.columns(["user_id", "dedupe_key"]).where("dedupe_key", "is not", null).doNothing())
    .execute();
}

export interface CheckoutItem {
  kind: "coach_package" | "gym_plan" | "premium" | "pass";
  /** The package or plan (not used for premium). */
  itemId?: string | undefined;
  /** A coach's discount code (coach packages only). */
  code?: string | undefined;
}

/** What a code takes off a coach package's price. Throws if the code can't be used. */
export async function coachCodeDiscount(tx: Tx, coachUserId: string, packageId: string, price: number, rawCode: string, today = localDate()) {
  const code = rawCode.trim().toUpperCase();
  const c = await tx.selectFrom("coach_discount_codes").selectAll().where("coach_user_id", "=", coachUserId).where("code", "=", code).where("status", "=", "active").executeTakeFirst();
  if (!c || (c.ends_on !== null && c.ends_on < today) || (c.max_uses !== null && c.uses >= c.max_uses) || (c.package_ids.length > 0 && !c.package_ids.includes(packageId))) {
    throw new ApiError(400, "invalid_code", "This code isn't valid for this package");
  }
  const raw = c.kind === "percent" ? (price * Number(c.value)) / 100 : Number(c.value);
  // Something is always paid: at least 10% of the price.
  const discount = Math.min(Math.round(raw * 100) / 100, Math.round(price * 90) / 100);
  return { codeId: c.id, code, discount, price: Math.round((price - discount) * 100) / 100 };
}

/**
 * The gym that sent this member to this coach: a verified gym the buyer is an
 * active member of, that recommends the coach. The longest partnership wins.
 */
export async function referringGym(tx: Tx, userId: string, coachUserId: string): Promise<string | null> {
  const r = await tx.selectFrom("gym_coach_partners as cp").innerJoin("gym_members as m", "m.gym_id", "cp.gym_id").innerJoin("gyms as g", "g.id", "cp.gym_id")
    .select("cp.gym_id").where("cp.coach_user_id", "=", coachUserId).where("cp.status", "=", "active").where("m.user_id", "=", userId).where("m.status", "=", "active")
    .where("g.status", "=", "active").where("g.verification_status", "=", "verified").orderBy("cp.created_at").orderBy("cp.gym_id").executeTakeFirst();
  return r?.gym_id ?? null;
}

/** Looks up what's being bought and checks the buyer may buy it. */
export async function priceItem(tx: Tx, userId: string, item: CheckoutItem, s: PaymentSettings) {
  if (item.kind === "premium") {
    if (!s.premiumPrice) throw notFound("Premium");
    return {
      payeeType: "platform" as const, payeeId: PLATFORM_PAYEE, title: `GymMate Premium · ${PREMIUM_DAYS} days`, amount: s.premiumPrice, rate: 1,
      packageId: null, planId: null, listAmount: null, discountCodeId: null, gymOfferId: null, partnerGymId: null, partnerRate: 0,
    };
  }
  if (!item.itemId) throw badRequest("itemId is required");
  if (item.kind === "pass") {
    const p = await tx.selectFrom("pass_plans").selectAll().where("id", "=", item.itemId).where("status", "=", "active").executeTakeFirst();
    if (!p) throw notFound("Pass");
    // GymMate is the seller: the whole price is GymMate's, gyms are paid per visit.
    return {
      payeeType: "platform" as const, payeeId: PLATFORM_PAYEE, title: `GymMate Pass · ${p.name_en}`, amount: Number(p.price), rate: 1,
      packageId: null, planId: null, passPlanId: p.id, listAmount: null, discountCodeId: null, gymOfferId: null, partnerGymId: null, partnerRate: 0,
    };
  }
  if (item.kind === "coach_package") {
    const p = await tx
      .selectFrom("coach_packages as p")
      .innerJoin("coach_profiles as c", "c.user_id", "p.coach_user_id")
      .select(["p.id", "p.coach_user_id", "p.title_en", "p.price", "p.status", "c.status as coach_status", "c.display_name"])
      .where("p.id", "=", item.itemId!)
      .executeTakeFirst();
    if (!p || p.status !== "active" || p.coach_status !== "published") throw notFound("Package");
    if (p.coach_user_id === userId) throw badRequest("You can't buy your own package");
    const list = Number(p.price);
    const d = item.code ? await coachCodeDiscount(tx, p.coach_user_id, p.id, list, item.code) : null;
    const partner = await referringGym(tx, userId, p.coach_user_id);
    return {
      payeeType: "coach" as const, payeeId: p.coach_user_id, title: `${p.title_en} · ${p.display_name}${d ? ` · ${d.code}` : ""}`, amount: d ? d.price : list, rate: s.commissionCoach,
      packageId: p.id, planId: null, listAmount: d ? list : null, discountCodeId: d?.codeId ?? null, gymOfferId: null,
      partnerGymId: partner, partnerRate: partner ? Math.min(s.coachGymShare ?? 0, s.commissionCoach) : 0,
    };
  }
  const plan = await tx
    .selectFrom("membership_plans as p")
    .innerJoin("gyms as g", "g.id", "p.gym_id")
    .select(["p.id", "p.gym_id", "p.name_en", "p.price", "p.status", "p.sell_online", "g.name as gym_name", "g.status as gym_status", "g.verification_status"])
    .where("p.id", "=", item.itemId)
    .executeTakeFirst();
  if (!plan || plan.status !== "active" || !plan.sell_online || plan.gym_status !== "active") throw notFound("Plan");
  // Online sales open once GymMate has verified the gym.
  if (plan.verification_status !== "verified") throw notFound("Plan");
  const member = await tx.selectFrom("gym_members").select("id").where("gym_id", "=", plan.gym_id).where("user_id", "=", userId).executeTakeFirst();
  if (member) {
    const queued = await tx.selectFrom("memberships").select("id").where("member_id", "=", member.id).where("status", "=", "pending").executeTakeFirst();
    if (queued) throw conflict("You already have a renewal waiting to start at this gym");
  }
  const list = Number(plan.price);
  if (list <= 0) throw badRequest("This plan is free; ask the front desk");
  // The gym's best open offer comes off the price, as advertised on the gym's page.
  const today = localDate();
  // Something is always paid online: an offer that makes the plan free is for the front desk.
  const best = bestOffer(await publicOffers(tx, [plan.gym_id], today), plan.id, list, today, true);
  const amount = best ? Math.round((list - best.discount) * 100) / 100 : list;
  return {
    payeeType: "gym" as const, payeeId: plan.gym_id, title: `${plan.name_en} · ${plan.gym_name}${best ? ` · ${best.offer.name}` : ""}`, amount, rate: s.commissionGym,
    packageId: null, planId: plan.id, listAmount: best ? list : null, discountCodeId: null, gymOfferId: best?.offer.id ?? null,
    partnerGymId: null, partnerRate: 0,
  };
}

/**
 * Creates (or returns, for the same idempotency key) an order and its
 * provider checkout.
 */
export async function startCheckout(
  db: Kysely<DB>,
  provider: PaymentProvider,
  s: PaymentSettings,
  user: { id: string; email: string | null; phone: string | null },
  item: CheckoutItem,
  idempotencyKey: string,
  publicBaseUrl: string,
): Promise<Order> {
  const existing = await db.selectFrom("orders").selectAll().where("user_id", "=", user.id).where("idempotency_key", "=", idempotencyKey).executeTakeFirst();
  if (existing) return existing;
  const priced = await priceItem(db, user.id, item, s);
  const split = splitAmount(priced.amount, priced.rate);
  // The referring gym's share comes out of the platform's commission, never the coach's.
  const partner = Math.min(split.commission, round2(priced.amount * priced.partnerRate));
  const order = await db
    .insertInto("orders")
    .values({
      user_id: user.id, kind: item.kind, coach_package_id: priced.packageId, plan_id: priced.planId, pass_plan_id: "passPlanId" in priced ? priced.passPlanId : null, payee_type: priced.payeeType, payee_id: priced.payeeId,
      title: priced.title.slice(0, 120), amount: priced.amount, commission_rate: priced.rate, commission_amount: round2(split.commission - partner), payee_amount: split.payee,
      partner_gym_id: partner > 0 ? priced.partnerGymId : null, partner_amount: partner > 0 ? partner : 0,
      provider: provider.name, idempotency_key: idempotencyKey, list_amount: priced.listAmount, discount_code_id: priced.discountCodeId,
      gym_offer_id: priced.gymOfferId,
    })
    .onConflict((oc) => oc.columns(["user_id", "idempotency_key"]).doNothing())
    .returningAll()
    .executeTakeFirst();
  if (!order) return db.selectFrom("orders").selectAll().where("user_id", "=", user.id).where("idempotency_key", "=", idempotencyKey).executeTakeFirstOrThrow();
  return openCheckout(db, provider, order, user, publicBaseUrl);
}

/** Asks the provider for a payment page for a new order; fails the order if it can't. */
export async function openCheckout(db: Kysely<DB>, provider: PaymentProvider, order: Order, user: { id: string; email: string | null; phone: string | null }, publicBaseUrl: string): Promise<Order> {
  const profile = await db.selectFrom("profiles").select("display_name").where("user_id", "=", user.id).executeTakeFirst();
  try {
    const session = await provider.createCheckout({
      orderId: order.id, amount: Number(order.amount), title: order.title,
      customer: { name: profile?.display_name || "GymMate member", email: user.email, phone: user.phone }, publicBaseUrl,
    });
    return await db.updateTable("orders").set({ provider_ref: session.providerRef, checkout_url: session.checkoutUrl }).where("id", "=", order.id).returningAll().executeTakeFirstOrThrow();
  } catch (err) {
    await db.transaction().execute(async (tx) => {
      await tx.updateTable("orders").set({ status: "failed", failure_reason: "Couldn't open the payment page" }).where("id", "=", order.id).execute();
      if (order.kind === "shop") {
        await releaseStock(tx, order.id);
        await tx.updateTable("shop_orders").set({ status: "cancelled" }).where("order_id", "=", order.id).execute();
      }
    });
    throw err;
  }
}

async function post(tx: Tx, e: { account: AccountType; id: string | null; orderId?: string; payoutId?: string; kind: "sale" | "commission" | "refund" | "payout" | "payout_reversal"; amount: number; availableAt?: Date }) {
  if (e.amount === 0) return;
  await tx.insertInto("ledger_entries").values({
    account_type: e.account, account_id: e.id, order_id: e.orderId ?? null, payout_id: e.payoutId ?? null, kind: e.kind, amount: e.amount,
    ...(e.availableAt && { available_at: e.availableAt }),
  }).execute();
}

/** Gives the buyer what they paid for. Returns the membership or subscription id. */
async function fulfil(tx: Transaction<DB>, order: Order, today: string): Promise<string> {
  if (order.kind === "pass") return fulfilPass(tx, order, today);
  if (order.kind === "premium") {
    const last = await tx.selectFrom("premium_periods").select("ends_on").where("user_id", "=", order.user_id).where("status", "=", "active")
      .orderBy("ends_on", "desc").executeTakeFirst();
    const startsOn = last && last.ends_on >= today ? addDays(last.ends_on, 1) : today;
    const p = await tx.insertInto("premium_periods").values({ user_id: order.user_id, order_id: order.id, starts_on: startsOn, ends_on: addDays(startsOn, PREMIUM_DAYS - 1) })
      .returning("id").executeTakeFirstOrThrow();
    return p.id;
  }
  if (order.kind === "shop") {
    const so = await tx.selectFrom("shop_orders as s").innerJoin("sellers as v", "v.id", "s.seller_id").select(["s.id", "s.stock_released", "v.owner_user_id"])
      .where("s.order_id", "=", order.id).forUpdate().executeTakeFirstOrThrow();
    if (so.stock_released) await reserveAgain(tx, so.id);
    await tx.updateTable("shop_orders").set({ status: "paid" }).where("id", "=", so.id).where("status", "in", ["awaiting_payment", "cancelled"]).execute();
    await notify(tx, so.owner_user_id, {
      type: "shop.order_paid", titleEn: "New paid order", titleAr: "طلب جديد مدفوع", bodyEn: order.title, bodyAr: order.title,
      data: { orderId: order.id, shopOrderId: so.id }, dedupeKey: `order:${order.id}:seller`,
    });
    return so.id;
  }
  if (order.kind === "coach_package") {
    const pkg = await tx.selectFrom("coach_packages").selectAll().where("id", "=", order.coach_package_id!).executeTakeFirstOrThrow();
    let link = await tx.selectFrom("coach_clients").select(["id", "status"]).where("coach_user_id", "=", pkg.coach_user_id).where("client_user_id", "=", order.user_id)
      .where("status", "in", ["pending", "active", "paused"]).forUpdate().executeTakeFirst();
    if (!link) {
      link = await tx.insertInto("coach_clients").values({ coach_user_id: pkg.coach_user_id, client_user_id: order.user_id, mode: pkg.mode, status: "pending", source: "marketplace" })
        .returning(["id", "status"]).executeTakeFirstOrThrow();
    }
    if (link.status !== "active") await activateLink(tx, link.id);
    const last = await tx.selectFrom("coach_subscriptions").select("ends_on").where("coach_client_id", "=", link.id).where("status", "=", "active")
      .orderBy("ends_on", "desc").executeTakeFirst();
    const startsOn = last && last.ends_on >= today ? addDays(last.ends_on, 1) : today;
    if (order.discount_code_id) await tx.updateTable("coach_discount_codes").set((eb) => ({ uses: eb("uses", "+", 1) })).where("id", "=", order.discount_code_id).execute();
    const sub = await tx.insertInto("coach_subscriptions").values({
      coach_client_id: link.id, package_id: pkg.id, order_id: order.id, starts_on: startsOn, ends_on: addDays(startsOn, pkg.duration_days - 1),
    }).returning("id").executeTakeFirstOrThrow();
    const buyer = await tx.selectFrom("profiles").select("display_name").where("user_id", "=", order.user_id).executeTakeFirst();
    await notify(tx, pkg.coach_user_id, {
      type: "coach.package_sold", titleEn: "New paid client", titleAr: "عميل جديد دفع",
      bodyEn: `${buyer?.display_name || "A member"} bought ${pkg.title_en}`, bodyAr: `${buyer?.display_name || "عضو"} اشترى ${pkg.title_ar}`,
      data: { orderId: order.id, linkId: link.id }, dedupeKey: `order:${order.id}:coach`,
    });
    return sub.id;
  }

  const plan = await tx.selectFrom("membership_plans").select(["id", "gym_id"]).where("id", "=", order.plan_id!).executeTakeFirstOrThrow();
  let member = await tx.selectFrom("gym_members").select("id").where("gym_id", "=", plan.gym_id).where("user_id", "=", order.user_id).executeTakeFirst();
  if (!member) {
    const u = await tx.selectFrom("users as u").leftJoin("profiles as p", "p.user_id", "u.id").select(["u.phone", "p.display_name"]).where("u.id", "=", order.user_id).executeTakeFirstOrThrow();
    const name = (u.display_name ?? "").trim().length >= 2 ? u.display_name! : "GymMate member";
    let phone = u.phone && /^\+\d{8,15}$/.test(u.phone) ? u.phone : null;
    if (phone) {
      const taken = await tx.selectFrom("gym_members").select("id").where("gym_id", "=", plan.gym_id).where("phone", "=", phone).where("status", "<>", "removed").executeTakeFirst();
      if (taken) phone = null;
    }
    member = await tx.insertInto("gym_members").values({
      gym_id: plan.gym_id, user_id: order.user_id, full_name: name.slice(0, 80), phone, join_code: joinCode((n) => randomBytes(n)), created_by: order.user_id,
    }).returning("id").executeTakeFirstOrThrow();
  }
  const m = await createMembership(tx, {
    gymId: plan.gym_id, memberId: member.id, planId: plan.id, amountPaid: Number(order.amount), method: "online", actorUserId: order.user_id, today,
    paidOffer: order.gym_offer_id && order.list_amount !== null
      ? { id: order.gym_offer_id, discount: Math.round((Number(order.list_amount) - Number(order.amount)) * 100) / 100 }
      : undefined,
  });
  return m.id;
}

export interface ApplyResult {
  orderId: string | null;
  status: string | null;
  changed: boolean;
}

/**
 * Applies a provider callback. Every callback is stored; only verified ones
 * change anything. Safe to receive the same callback many times.
 */
export async function applyPaymentResult(
  db: Kysely<DB>,
  provider: string,
  r: PaymentResult,
  payload: unknown,
  s: PaymentSettings,
  now = new Date(),
): Promise<ApplyResult> {
  return db.transaction().execute(async (tx) => {
    const order = r.orderId && /^[0-9a-f-]{36}$/i.test(r.orderId)
      ? await tx.selectFrom("orders").selectAll().where("id", "=", r.orderId).where("provider", "=", provider as "paymob" | "test").forUpdate().executeTakeFirst()
      : undefined;
    await tx.insertInto("payment_events").values({
      provider, order_id: order?.id ?? null, txn_id: r.txnId, type: r.type, success: r.success, verified: r.verified, payload: JSON.stringify(payload ?? null),
    }).execute();
    if (!r.verified || !order) return { orderId: order?.id ?? null, status: order?.status ?? null, changed: false };

    if (r.type === "refund" || r.type === "void") {
      if (r.success && order.status === "paid") {
        await markRefunded(tx, order, now);
        return { orderId: order.id, status: "refunded", changed: true };
      }
      return { orderId: order.id, status: order.status, changed: false };
    }
    if (r.pending) return { orderId: order.id, status: order.status, changed: false };

    if (!r.success) {
      if (order.status === "pending") {
        await tx.updateTable("orders").set({ status: "failed", failure_reason: r.failureReason ?? "Declined" }).where("id", "=", order.id).execute();
        if (order.kind === "shop") {
          await releaseStock(tx, order.id);
          await tx.updateTable("shop_orders").set({ status: "cancelled" }).where("order_id", "=", order.id).where("status", "=", "awaiting_payment").execute();
        }
        return { orderId: order.id, status: "failed", changed: true };
      }
      return { orderId: order.id, status: order.status, changed: false };
    }

    if (order.status === "paid" || order.status === "refunded") {
      // Same transaction again, or a second charge for a paid order; the
      // second case stays in payment_events for the finance team.
      return { orderId: order.id, status: order.status, changed: false };
    }
    if (r.amount !== null && Math.abs(r.amount - Number(order.amount)) > 0.009) {
      await tx.updateTable("orders").set({ failure_reason: `Paid amount ${r.amount} doesn't match ${order.amount}` }).where("id", "=", order.id).execute();
      return { orderId: order.id, status: order.status, changed: false };
    }

    // A late success after "failed"/"expired" still counts: the money was taken.
    const today = localDate("Africa/Cairo", now);
    let fulfilled: string | null = null;
    let failure: string | null = null;
    await sql`savepoint fulfil`.execute(tx);
    try {
      fulfilled = await fulfil(tx, order, today);
      await sql`release savepoint fulfil`.execute(tx);
    } catch (err) {
      await sql`rollback to savepoint fulfil`.execute(tx);
      failure = `Paid but not delivered: ${(err as Error).message}`.slice(0, 200);
    }
    await tx.updateTable("orders").set({ status: "paid", paid_at: now, provider_txn_id: r.txnId, fulfilled_ref: fulfilled, failure_reason: failure }).where("id", "=", order.id).execute();
    const available = new Date(now.getTime() + s.holdDays * 86_400_000);
    await post(tx, { account: order.payee_type, id: order.payee_id, orderId: order.id, kind: "sale", amount: Number(order.payee_amount), availableAt: available });
    await post(tx, { account: "platform", id: null, orderId: order.id, kind: "commission", amount: Number(order.commission_amount) });
    if (order.partner_gym_id) await post(tx, { account: "gym", id: order.partner_gym_id, orderId: order.id, kind: "commission", amount: Number(order.partner_amount), availableAt: available });
    await notify(tx, order.user_id, {
      type: "payment.succeeded", titleEn: "Payment received", titleAr: "تم الدفع",
      bodyEn: `${order.title}: ${Number(order.amount).toFixed(2)} EGP`, bodyAr: `${order.title}: ${Number(order.amount).toFixed(2)} جنيه`,
      data: { orderId: order.id }, dedupeKey: `order:${order.id}:paid`,
    });
    return { orderId: order.id, status: "paid", changed: true };
  });
}

/** Reverses a paid order: ledger, and what it delivered. */
async function markRefunded(tx: Transaction<DB>, order: Order, now: Date) {
  await tx.updateTable("orders").set({ status: "refunded", refunded_at: now }).where("id", "=", order.id).execute();
  await post(tx, { account: order.payee_type, id: order.payee_id, orderId: order.id, kind: "refund", amount: -Number(order.payee_amount) });
  await post(tx, { account: "platform", id: null, orderId: order.id, kind: "refund", amount: -Number(order.commission_amount) });
  if (order.partner_gym_id) await post(tx, { account: "gym", id: order.partner_gym_id, orderId: order.id, kind: "refund", amount: -Number(order.partner_amount) });
  if (order.fulfilled_ref && order.kind === "gym_plan") {
    await setActor(tx, null);
    await tx.updateTable("memberships").set({ status: "cancelled", status_reason: "refunded", frozen_on: null, freeze_until: null })
      .where("id", "=", order.fulfilled_ref).where("status", "in", ["pending", "active", "frozen"]).execute();
  }
  if (order.kind === "shop") {
    await releaseStock(tx, order.id);
    await tx.updateTable("shop_orders").set({ status: "refunded" }).where("order_id", "=", order.id).execute();
  }
  if (order.fulfilled_ref && order.kind === "pass") {
    await tx.updateTable("pass_subscriptions").set({ status: "refunded" }).where("id", "=", order.fulfilled_ref).execute();
  }
  if (order.fulfilled_ref && order.kind === "premium") {
    await tx.updateTable("premium_periods").set({ status: "refunded" }).where("id", "=", order.fulfilled_ref).execute();
  }
  if (order.fulfilled_ref && order.kind === "coach_package") {
    const sub = await tx.updateTable("coach_subscriptions").set({ status: "refunded" }).where("id", "=", order.fulfilled_ref).returning("coach_client_id").executeTakeFirst();
    if (sub) {
      const other = await tx.selectFrom("coach_subscriptions").select("id").where("coach_client_id", "=", sub.coach_client_id).where("status", "=", "active").executeTakeFirst();
      if (!other) await closeLink(tx, sub.coach_client_id, "ended", order.user_id);
    }
  }
  await notify(tx, order.user_id, {
    type: "payment.refunded", titleEn: "Refund issued", titleAr: "تم استرجاع المبلغ",
    bodyEn: `${order.title}: ${Number(order.amount).toFixed(2)} EGP`, bodyAr: `${order.title}: ${Number(order.amount).toFixed(2)} جنيه`,
    data: { orderId: order.id }, dedupeKey: `order:${order.id}:refunded`,
  });
}

/** Refunds through the provider, then records it (the provider's refund callback is then a no-op). */
export async function refundOrder(db: Kysely<DB>, provider: PaymentProvider, orderId: string, now = new Date()) {
  const order = await db.selectFrom("orders").selectAll().where("id", "=", orderId).executeTakeFirst();
  if (!order) throw notFound("Order");
  if (order.status === "refunded") return order;
  if (order.status !== "paid" || !order.provider_txn_id) throw conflict("Only paid orders can be refunded");
  if (order.provider !== provider.name) throw conflict(`This order was paid with ${order.provider}`);
  const res = await provider.refund(order.provider_txn_id, Number(order.amount));
  if (!res.ok) throw conflict(res.message ?? "The refund was declined");
  await db.transaction().execute(async (tx) => {
    const locked = await tx.selectFrom("orders").selectAll().where("id", "=", orderId).forUpdate().executeTakeFirstOrThrow();
    if (locked.status === "paid") await markRefunded(tx, locked, now);
  });
  return db.selectFrom("orders").selectAll().where("id", "=", orderId).executeTakeFirstOrThrow();
}

export async function balance(tx: Tx, account: "coach" | "gym" | "seller", id: string, now = new Date()) {
  const r = await tx
    .selectFrom("ledger_entries")
    .select([
      sql<string>`coalesce(sum(amount) filter (where available_at <= ${now}), 0)`.as("available"),
      sql<string>`coalesce(sum(amount) filter (where available_at > ${now}), 0)`.as("pending"),
      sql<string>`coalesce(sum(amount) filter (where kind = 'sale'), 0)`.as("lifetime"),
    ])
    .where("account_type", "=", account)
    .where("account_id", "=", id)
    .executeTakeFirstOrThrow();
  return { available: Number(r.available), pending: Number(r.pending), lifetimeSales: Number(r.lifetime) };
}

/** Reserves the amount from the available balance and opens a payout request. */
export async function requestPayout(
  db: Kysely<DB>,
  p: { account: "coach" | "gym" | "seller"; id: string; amount: number; method: "instapay" | "bank_transfer" | "mobile_wallet"; destination: string; userId: string },
  now = new Date(),
) {
  return db.transaction().execute(async (tx) => {
    // Serialize payouts per account.
    await sql`select pg_advisory_xact_lock(hashtext(${`${p.account}:${p.id}`}))`.execute(tx);
    const open = await tx.selectFrom("payouts").select("id").where("account_type", "=", p.account).where("account_id", "=", p.id).where("status", "=", "requested").executeTakeFirst();
    if (open) throw conflict("You already have a payout request in review");
    const b = await balance(tx, p.account, p.id, now);
    if (p.amount > b.available + 0.001) throw conflict(`You can withdraw up to ${b.available.toFixed(2)} EGP now`);
    const payout = await tx.insertInto("payouts").values({
      account_type: p.account, account_id: p.id, amount: p.amount, method: p.method, destination: p.destination, requested_by: p.userId,
    }).returningAll().executeTakeFirstOrThrow();
    await post(tx, { account: p.account, id: p.id, payoutId: payout.id, kind: "payout", amount: -p.amount });
    return payout;
  });
}

export async function reviewPayout(db: Kysely<DB>, payoutId: string, decision: { status: "paid"; reference: string } | { status: "rejected"; note: string }, reviewerId: string) {
  return db.transaction().execute(async (tx) => {
    const p = await tx.selectFrom("payouts").selectAll().where("id", "=", payoutId).forUpdate().executeTakeFirst();
    if (!p) throw notFound("Payout");
    if (p.status !== "requested") throw conflict("This payout was already reviewed");
    const updated = await tx.updateTable("payouts").set({
      status: decision.status, reviewed_by: reviewerId, reviewed_at: new Date(),
      ...(decision.status === "paid" ? { reference: decision.reference } : { note: decision.note }),
    }).where("id", "=", payoutId).returningAll().executeTakeFirstOrThrow();
    if (decision.status === "rejected") await post(tx, { account: p.account_type, id: p.account_id, payoutId: p.id, kind: "payout_reversal", amount: Number(p.amount) });
    return updated;
  });
}

/** Expires abandoned checkouts and ends finished coaching periods. */
export async function runPaymentJobs(db: Kysely<DB>, today = localDate(), now = new Date()) {
  const expiredRows = await db.updateTable("orders").set({ status: "expired" }).where("status", "=", "pending")
    .where("created_at", "<", new Date(now.getTime() - 2 * 3600_000)).returning(["id", "kind"]).execute();
  for (const o of expiredRows.filter((x) => x.kind === "shop")) {
    await db.transaction().execute(async (tx) => {
      await releaseStock(tx, o.id);
      await tx.updateTable("shop_orders").set({ status: "cancelled" }).where("order_id", "=", o.id).where("status", "=", "awaiting_payment").execute();
    });
  }
  const expired = { numUpdatedRows: BigInt(expiredRows.length) };
  const ended = await db.updateTable("coach_subscriptions").set({ status: "ended" }).where("status", "=", "active").where("ends_on", "<", today).executeTakeFirst();
  // Reminders 3 days before a paid coaching period ends (once per subscription).
  const soon = await db.selectFrom("coach_subscriptions as s").innerJoin("coach_clients as l", "l.id", "s.coach_client_id")
    .innerJoin("coach_packages as p", "p.id", "s.package_id")
    .select(["s.id", "s.ends_on", "l.client_user_id", "p.title_en", "p.title_ar", "p.id as package_id"])
    .where("s.status", "=", "active").where("s.ends_on", "=", addDays(today, 3))
    .where(({ not, exists, selectFrom }) => not(exists(selectFrom("coach_subscriptions as n").select("n.id").whereRef("n.coach_client_id", "=", "s.coach_client_id").whereRef("n.starts_on", ">", "s.ends_on"))))
    .execute();
  for (const s of soon) {
    await notify(db, s.client_user_id, {
      type: "coach.renewal_due", titleEn: "Coaching ends in 3 days", titleAr: "التدريب مع الكوتش هيخلص بعد 3 أيام",
      bodyEn: `Renew ${s.title_en} to keep your coach`, bodyAr: `جدّد ${s.title_ar} عشان تكمّل مع الكوتش`,
      data: { packageId: s.package_id }, dedupeKey: `coachsub:${s.id}:3d`,
    });
  }
  return { expiredOrders: Number(expired.numUpdatedRows), endedSubscriptions: Number(ended.numUpdatedRows), reminders: soon.length };
}

/** Balance, open payout and recent activity for a payee. */
export async function walletView(db: Kysely<DB>, account: "coach" | "gym" | "seller", id: string, holdDays: number) {
  const b = await balance(db, account, id);
  const open = await db.selectFrom("payouts").selectAll().where("account_type", "=", account).where("account_id", "=", id).where("status", "=", "requested").executeTakeFirst();
  const entries = await db.selectFrom("ledger_entries as l").leftJoin("orders as o", "o.id", "l.order_id")
    .select(["l.id", "l.kind", "l.amount", "l.available_at", "l.created_at", "o.title"])
    .where("l.account_type", "=", account).where("l.account_id", "=", id).orderBy("l.id", "desc").limit(50).execute();
  return {
    ...b, holdDays,
    openPayout: open ? { id: open.id, amount: Number(open.amount), method: open.method, destination: open.destination, createdAt: open.created_at } : null,
    entries: entries.map((e) => ({ id: e.id, kind: e.kind, amount: Number(e.amount), title: e.title ?? (e.kind === "pass_visit" ? "GymMate Pass visit" : null), availableAt: e.available_at, createdAt: e.created_at })),
  };
}
