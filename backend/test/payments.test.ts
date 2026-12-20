import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { PaymobProvider, transactionHmac } from "../src/payments/paymob.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { applyPaymentResult, runPaymentJobs, splitAmount } from "../src/services/payments.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, buyer: TestUser, owner: TestUser, admin: TestUser, other: TestUser;
let packageId: string, gymId: string, planId: string;
const provider = new TestProvider("t".repeat(64));
const today = localDate();
const settings = { commissionCoach: 0.15, commissionGym: 0.05, commissionShop: 0.1, pickupGymShare: 0.04, holdDays: 7 };

const call = (method: "GET" | "POST" | "PATCH" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string, outcome: "pay" | "decline", amount?: number) =>
  app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome, ...(amount !== undefined && { amount }) } });
// Makes held sales available now (ledger rows are append-only otherwise).
const releaseHolds = async () =>
  db.transaction().execute(async (tx) => {
    await sql`select set_config('gymmate.purge', 'on', true)`.execute(tx);
    await sql`update ledger_entries set available_at = now() - interval '1 minute'`.execute(tx);
  });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [coach, buyer, owner, admin, other] = (await Promise.all(["coach", "buyer", "owner", "admin", "other"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, buyer, owner, admin, other]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  await call("PATCH", "/api/v1/me/profile", buyer, { displayName: "Mona Adel" });
  await call("PUT", "/api/v1/coach/profile", coach, { displayName: "Coach Karim", bio: "Ten years of strength coaching in Cairo. Powerlifting and beginners welcome.", specialties: ["strength"], modes: ["online"] });
  await call("POST", "/api/v1/coach/profile/publish", coach, { published: true });
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  // Only verified gyms sell online.
  expect((await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" })).statusCode).toBe(200);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("money math and Paymob (unit)", () => {
  it("splits commission to the piaster", () => {
    expect(splitAmount(1000, 0.15)).toEqual({ commission: 150, payee: 850 });
    expect(splitAmount(333.33, 0.15)).toEqual({ commission: 50, payee: 283.33 });
    expect(splitAmount(99.99, 0.05)).toEqual({ commission: 5, payee: 94.99 });
  });

  it("verifies Paymob callbacks by HMAC and reads the order id", () => {
    const p = new PaymobProvider({ secretKey: "sk_test_123456", publicKey: "pk_test_123456", hmacSecret: "hmac_secret_123", integrationIds: [1], notificationUrl: "https://x/cb", redirectionUrl: "https://x/r" });
    const obj = {
      id: 987654, amount_cents: 120000, created_at: "2026-12-14T01:00:00", currency: "EGP", error_occured: false, has_parent_transaction: false,
      integration_id: 1, is_3d_secure: true, is_auth: false, is_capture: false, is_refunded: false, is_standalone_payment: true, is_voided: false,
      order: { id: 555, merchant_order_id: "6f1c9a52-7f0e-4b7f-9a55-2b0f8d1d6a10" }, owner: 42, pending: false,
      source_data: { pan: "2346", sub_type: "MasterCard", type: "card" }, success: true,
    };
    const hmac = transactionHmac(obj, "hmac_secret_123");
    const ok = p.parseCallback({ hmac }, { type: "TRANSACTION", obj });
    expect(ok).toMatchObject({ verified: true, type: "payment", orderId: "6f1c9a52-7f0e-4b7f-9a55-2b0f8d1d6a10", txnId: "987654", success: true, amount: 1200 });
    expect(p.parseCallback({ hmac }, { type: "TRANSACTION", obj: { ...obj, amount_cents: 100 } }).verified).toBe(false);
    expect(p.parseCallback({ hmac: "zz" }, { type: "TRANSACTION", obj }).verified).toBe(false);
    expect(p.parseCallback({ hmac }, { type: "TRANSACTION", obj: { ...obj, is_refunded: true } }).type).toBe("refund");
  });

  it("creates a Paymob intention and builds the checkout URL", async () => {
    let sent: { url: string; init: RequestInit } | undefined;
    const fake = (async (url: string, init: RequestInit) => {
      sent = { url, init };
      return new Response(JSON.stringify({ id: "pi_1", client_secret: "egy_csk_abc" }), { status: 201 });
    }) as unknown as typeof fetch;
    const p = new PaymobProvider({ secretKey: "sk_test_123456", publicKey: "egy_pk_test", hmacSecret: "h".repeat(12), integrationIds: [11, 12], notificationUrl: "https://api.x/cb", redirectionUrl: "https://api.x/r", fetch: fake });
    const s = await p.createCheckout({ orderId: "o-1", amount: 1200.5, title: "Monthly", customer: { name: "Mona Adel", email: null, phone: null }, publicBaseUrl: "" });
    expect(s).toEqual({ providerRef: "pi_1", checkoutUrl: "https://accept.paymob.com/unifiedcheckout/?publicKey=egy_pk_test&clientSecret=egy_csk_abc" });
    expect(sent!.url).toBe("https://accept.paymob.com/v1/intention/");
    expect((sent!.init.headers as Record<string, string>).authorization).toBe("Token sk_test_123456");
    const body = JSON.parse(String(sent!.init.body));
    expect(body).toMatchObject({ amount: 120050, currency: "EGP", payment_methods: [11, 12], special_reference: "o-1", notification_url: "https://api.x/cb" });
    expect(body.billing_data).toMatchObject({ first_name: "Mona", last_name: "Adel", email: "NA" });
  });
});

describe("coach packages", () => {
  it("coaches create packages; members see them on the profile", async () => {
    expect((await call("POST", "/api/v1/coach/packages", buyer, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price: 1200 })).statusCode).toBe(403);
    const r = await call("POST", "/api/v1/coach/packages", coach, { titleEn: "Monthly coaching", titleAr: "متابعة شهرية", durationDays: 30, price: 1200, description: "Program + weekly check-in" });
    expect(r.statusCode).toBe(201);
    packageId = r.json().id;
    expect((await call("POST", "/api/v1/coach/packages", coach, { titleEn: "Too cheap", titleAr: "رخيص", durationDays: 30, price: 10 })).statusCode).toBe(400);
    const list = (await call("GET", `/api/v1/coaches/${coach.id}/packages`, buyer)).json();
    expect(list.paymentsEnabled).toBe(true);
    expect(list.items).toHaveLength(1);
    expect(list.items[0]).toMatchObject({ titleEn: "Monthly coaching", price: 1200, durationDays: 30 });
  });
});

describe("buying coaching", () => {
  let orderId: string;
  it("checkout is idempotent and returns a payment page", async () => {
    const body = { kind: "coach_package", itemId: packageId, idempotencyKey: "buy-coach-0001" };
    const r = await call("POST", "/api/v1/checkout", buyer, body);
    expect(r.statusCode).toBe(201);
    const o = r.json();
    orderId = o.id;
    expect(o).toMatchObject({ status: "pending", amount: 1200, provider: "test", delivered: false });
    expect(o.checkoutUrl).toContain(`/api/v1/payments/test/checkout/${o.id}?sig=`);
    expect((await call("POST", "/api/v1/checkout", buyer, body)).json().id).toBe(orderId);
    expect((await call("POST", "/api/v1/checkout", coach, { ...body, idempotencyKey: "own-package-01" })).statusCode).toBe(400);
    const page = await app.inject({ method: "GET", url: new URL(o.checkoutUrl).pathname + new URL(o.checkoutUrl).search });
    expect(page.statusCode).toBe(200);
    expect(page.body).toContain("1200.00 EGP");
    expect((await app.inject({ method: "GET", url: `/api/v1/payments/test/checkout/${orderId}?sig=bad` })).statusCode).toBe(404);
  });

  it("a forged callback changes nothing; a real one pays, links the coach and fills the ledger", async () => {
    const forged = await app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: "f".repeat(64), outcome: "pay" } });
    expect(forged.json().status).toBe("pending");
    expect((await pay(orderId, "pay", 1200)).json().status).toBe("paid");
    // Delivered twice? No.
    expect((await pay(orderId, "pay", 1200)).json().status).toBe("paid");
    const o = (await call("GET", `/api/v1/me/orders/${orderId}`, buyer)).json();
    expect(o).toMatchObject({ status: "paid", delivered: true, checkoutUrl: null });
    expect((await call("GET", `/api/v1/me/orders/${orderId}`, other)).statusCode).toBe(404);
    const coaches = (await call("GET", "/api/v1/me/coaches", buyer)).json().items;
    expect(coaches.find((c: { coachUserId: string }) => c.coachUserId === coach.id)?.status).toBe("active");
    const subs = await db.selectFrom("coach_subscriptions").selectAll().execute();
    expect(subs).toHaveLength(1);
    expect(subs[0]).toMatchObject({ starts_on: today, ends_on: addDays(today, 29), status: "active" });
    const w = (await call("GET", "/api/v1/coach/wallet", coach)).json();
    expect(w).toMatchObject({ available: 0, pending: 1020, lifetimeSales: 1020, holdDays: 7 });
    const platform = await db.selectFrom("ledger_entries").select(["kind", "amount"]).where("account_type", "=", "platform").execute();
    expect(platform.map((p) => Number(p.amount))).toEqual([180]);
    const notes = (await call("GET", "/api/v1/me/notifications", coach)).json().items;
    expect(notes.some((n: { type: string }) => n.type === "coach.package_sold")).toBe(true);
  });

  it("a second purchase extends the coaching period", async () => {
    const o = (await call("POST", "/api/v1/checkout", buyer, { kind: "coach_package", itemId: packageId, idempotencyKey: "buy-coach-0002" })).json();
    await pay(o.id, "pay", 1200);
    const subs = await db.selectFrom("coach_subscriptions").select(["starts_on", "ends_on"]).orderBy("starts_on").execute();
    expect(subs[1]).toEqual({ starts_on: addDays(today, 30), ends_on: addDays(today, 59) });
  });

  it("a declined payment fails the order and delivers nothing", async () => {
    const o = (await call("POST", "/api/v1/checkout", other, { kind: "coach_package", itemId: packageId, idempotencyKey: "declined-0001" })).json();
    expect((await pay(o.id, "decline")).json().status).toBe("failed");
    expect((await call("GET", `/api/v1/me/orders/${o.id}`, other)).json()).toMatchObject({ status: "failed", delivered: false });
    expect((await call("GET", "/api/v1/me/coaches", other)).json().items).toHaveLength(0);
  });

  it("a wrong amount is not accepted", async () => {
    const o = (await call("POST", "/api/v1/checkout", other, { kind: "coach_package", itemId: packageId, idempotencyKey: "wrong-amount-1" })).json();
    expect((await pay(o.id, "pay", 1.0)).json().status).toBe("pending");
    const row = await db.selectFrom("orders").select(["status", "failure_reason"]).where("id", "=", o.id).executeTakeFirstOrThrow();
    expect(row.failure_reason).toMatch(/doesn't match/);
  });
});

describe("buying a gym plan", () => {
  let orderId: string;
  it("only plans marked for online sale can be bought", async () => {
    const hidden = (await call("POST", `/api/v1/gyms/${gymId}/plans`, owner, { nameEn: "Desk only", nameAr: "من الريسبشن", durationDays: 30, price: 500 })).json();
    planId = (await call("POST", `/api/v1/gyms/${gymId}/plans`, owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600, sellOnline: true })).json().id;
    const plans = (await call("GET", `/api/v1/gyms/${gymId}/online-plans`, buyer)).json().items;
    expect(plans.map((p: { id: string }) => p.id)).toEqual([planId]);
    expect((await call("POST", "/api/v1/checkout", buyer, { kind: "gym_plan", itemId: hidden.id, idempotencyKey: "hidden-plan-1" })).statusCode).toBe(404);
  });

  it("paying creates the member and an active membership with an online payment", async () => {
    orderId = (await call("POST", "/api/v1/checkout", buyer, { kind: "gym_plan", itemId: planId, idempotencyKey: "gym-plan-0001" })).json().id;
    expect((await pay(orderId, "pay", 600)).json().status).toBe("paid");
    const mine = (await call("GET", "/api/v1/me/gyms", buyer)).json().items;
    expect(mine).toHaveLength(1);
    expect(mine[0]).toMatchObject({ gymId, fullName: "Mona Adel" });
    expect(mine[0].current).toMatchObject({ status: "active", startsOn: today, amountPaid: 600 });
    const payments = await db.selectFrom("gym_payments").select(["method", "amount"]).where("gym_id", "=", gymId).execute();
    expect(payments).toEqual([{ method: "online", amount: "600.00" }]);
    const w = (await call("GET", `/api/v1/gyms/${gymId}/wallet`, owner)).json();
    expect(w).toMatchObject({ pending: 570, available: 0 });
    expect((await call("GET", `/api/v1/gyms/${gymId}/wallet`, buyer)).statusCode).toBe(403);
  });

  it("renewing online queues after the current membership; a second queued renewal is refused", async () => {
    const o = (await call("POST", "/api/v1/checkout", buyer, { kind: "gym_plan", itemId: planId, idempotencyKey: "gym-plan-0002" })).json();
    await pay(o.id, "pay", 600);
    const mine = (await call("GET", "/api/v1/me/gyms", buyer)).json().items[0];
    expect(mine.current.status).toBe("active");
    const queued = await db.selectFrom("memberships").select(["status", "starts_on"]).where("status", "=", "pending").executeTakeFirstOrThrow();
    expect(queued.starts_on).toBe(addDays(today, 30));
    expect((await call("POST", "/api/v1/checkout", buyer, { kind: "gym_plan", itemId: planId, idempotencyKey: "gym-plan-0003" })).statusCode).toBe(409);
  });

  it("an admin refund reverses the ledger and cancels what was delivered", async () => {
    expect((await call("POST", `/api/v1/admin/orders/${orderId}/refund`, owner, { reason: "Changed mind" })).statusCode).toBe(403);
    const r = await call("POST", `/api/v1/admin/orders/${orderId}/refund`, admin, { reason: "Member moved city" });
    expect(r.statusCode).toBe(200);
    expect(r.json().status).toBe("refunded");
    const ms = await db.selectFrom("memberships").select(["status", "status_reason"]).where("status", "=", "cancelled").execute();
    expect(ms).toEqual([{ status: "cancelled", status_reason: "refunded" }]);
    expect((await call("GET", `/api/v1/gyms/${gymId}/wallet`, owner)).json()).toMatchObject({ pending: 1140, available: -570 });
    const all = await db.selectFrom("ledger_entries").select(["kind", "amount"]).where("account_type", "=", "gym").orderBy("id").execute();
    expect(all.map((e) => [e.kind, Number(e.amount)])).toEqual([["sale", 570], ["sale", 570], ["refund", -570]]);
    // Refunding twice is a no-op.
    expect((await call("POST", `/api/v1/admin/orders/${orderId}/refund`, admin, { reason: "Again" })).json().status).toBe("refunded");
  });
});

describe("payouts", () => {
  it("held money can't be withdrawn; available money can, once at a time", async () => {
    expect((await call("POST", "/api/v1/coach/payouts", coach, { amount: 500, method: "instapay", destination: "karim@instapay" })).statusCode).toBe(409);
    await releaseHolds();
    expect((await call("GET", "/api/v1/coach/wallet", coach)).json().available).toBe(2040);
    expect((await call("POST", "/api/v1/coach/payouts", coach, { amount: 5000, method: "instapay", destination: "karim@instapay" })).statusCode).toBe(409);
    const p = await call("POST", "/api/v1/coach/payouts", coach, { amount: 2000, method: "instapay", destination: "karim@instapay" });
    expect(p.statusCode).toBe(201);
    expect((await call("POST", "/api/v1/coach/payouts", coach, { amount: 100, method: "instapay", destination: "karim@instapay" })).statusCode).toBe(409);
    const w = (await call("GET", "/api/v1/coach/wallet", coach)).json();
    expect(w.available).toBe(40);
    expect(w.openPayout).toMatchObject({ amount: 2000 });
  });

  it("admins reject (money returns) or mark as sent", async () => {
    const list = (await call("GET", "/api/v1/admin/payouts", admin)).json().items;
    expect(list).toHaveLength(1);
    expect(list[0]).toMatchObject({ accountName: "Coach Karim", amount: 2000 });
    expect((await call("POST", `/api/v1/admin/payouts/${list[0].id}/review`, coach, { status: "paid", reference: "x1" })).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/admin/payouts/${list[0].id}/review`, admin, { status: "rejected", note: "Wrong InstaPay address" })).json().status).toBe("rejected");
    expect((await call("GET", "/api/v1/coach/wallet", coach)).json().available).toBe(2040);
    const again = (await call("POST", "/api/v1/coach/payouts", coach, { amount: 2040, method: "bank_transfer", destination: "EG12 0001 2345" })).json();
    expect((await call("POST", `/api/v1/admin/payouts/${again.id}/review`, admin, { status: "paid", reference: "TRX-889" })).json()).toMatchObject({ status: "paid", reference: "TRX-889" });
    expect((await call("POST", `/api/v1/admin/payouts/${again.id}/review`, admin, { status: "paid", reference: "TRX-889" })).statusCode).toBe(409);
    expect((await call("GET", "/api/v1/coach/wallet", coach)).json().available).toBe(0);
    const s = (await call("GET", "/api/v1/admin/finance/summary", admin)).json();
    expect(s).toMatchObject({ openPayouts: 0, refundsMonth: 600 });
    expect(s.salesMonth).toBe(1200 * 2 + 600 * 2);
  });

  it("ledger and payment logs can't be edited", async () => {
    await expect(sql`update ledger_entries set amount = 1`.execute(db)).rejects.toThrow(/append-only/);
    await expect(sql`delete from payment_events`.execute(db)).rejects.toThrow(/append-only/);
  });
});

describe("gym offers for members", () => {
  let quarterId: string, offerId: string;
  it("open offers show on the gym's prices; code offers stay hidden", async () => {
    quarterId = (await call("POST", `/api/v1/gyms/${gymId}/plans`, owner, { nameEn: "Quarter", nameAr: "٣ شهور", durationDays: 90, price: 1500, sellOnline: true })).json().id;
    const o = await call("POST", `/api/v1/gyms/${gymId}/offers`, owner, { name: "New year 20%", kind: "percent", value: 20, planIds: [quarterId], endsOn: addDays(today, 10) });
    expect(o.statusCode).toBe(201);
    offerId = o.json().id;
    await call("POST", `/api/v1/gyms/${gymId}/offers`, owner, { name: "Friends", code: "VIP50", kind: "percent", value: 50 });
    await call("POST", `/api/v1/gyms/${gymId}/offers`, owner, { name: "Ended", kind: "amount", value: 900, endsOn: addDays(today, -1) });

    const online = (await call("GET", `/api/v1/gyms/${gymId}/online-plans`, other)).json().items as { id: string; offerPrice: number | null; offerName: string | null }[];
    expect(online.find((p) => p.id === quarterId)).toMatchObject({ price: 1500, offerPrice: 1200, offerName: "New year 20%", offerEndsOn: addDays(today, 10) });
    expect(online.find((p) => p.id === planId)).toMatchObject({ offerPrice: null, offerName: null });

    const gym = (await call("GET", "/api/v1/discover/gyms?q=Iron", other)).json().items[0];
    expect(gym.offers).toEqual([{ id: offerId, name: "New year 20%", kind: "percent", value: 20, planIds: [quarterId], endsOn: addDays(today, 10) }]);
    expect(gym.plans.find((p: { id: string }) => p.id === quarterId)).toMatchObject({ sellOnline: true, offerPrice: 1200, offerName: "New year 20%" });
  });

  it("buying online charges the offer price and the membership records the offer", async () => {
    const order = (await call("POST", "/api/v1/checkout", other, { kind: "gym_plan", itemId: quarterId, idempotencyKey: "gym-offer-0001" })).json();
    expect(order.amount).toBe(1200);
    // The offer ends before the payment comes back: the member still gets what they paid for.
    await db.updateTable("gym_offers").set({ status: "archived" }).where("id", "=", offerId).execute();
    expect((await pay(order.id, "pay", 1200)).json().status).toBe("paid");
    const m = await db.selectFrom("memberships as m").innerJoin("gym_members as g", "g.id", "m.member_id")
      .select(["m.status", "m.price", "m.list_price", "m.discount", "m.offer_id", "m.amount_paid"]).where("g.user_id", "=", other.id).executeTakeFirstOrThrow();
    expect(m).toMatchObject({ status: "active", price: "1200.00", list_price: "1500.00", discount: "300.00", offer_id: offerId, amount_paid: "1200.00" });
    const uses = await db.selectFrom("gym_offers").select("uses").where("id", "=", offerId).executeTakeFirstOrThrow();
    expect(uses.uses).toBe(1);
  });

  it("an offer that makes a plan free is for the front desk, not online", async () => {
    await call("POST", `/api/v1/gyms/${gymId}/offers`, owner, { name: "First month free", kind: "percent", value: 100, planIds: [planId] });
    const online = (await call("GET", `/api/v1/gyms/${gymId}/online-plans`, other)).json().items as { id: string; offerPrice: number | null }[];
    expect(online.find((p) => p.id === planId)!.offerPrice).toBeNull();
    const gym = (await call("GET", "/api/v1/discover/gyms?q=Iron", other)).json().items[0];
    expect(gym.plans.find((p: { id: string }) => p.id === planId).offerPrice).toBe(0);
    await db.updateTable("gym_offers").set({ status: "archived" }).where("gym_id", "=", gymId).execute();
  });
});

describe("jobs", () => {
  it("expires abandoned checkouts and ends finished coaching", async () => {
    const o = (await call("POST", "/api/v1/checkout", other, { kind: "coach_package", itemId: packageId, idempotencyKey: "abandoned-001" })).json();
    await sql`update orders set created_at = now() - interval '3 hours' where id = ${o.id}`.execute(db);
    const r = await runPaymentJobs(db, addDays(today, 61));
    expect(r.expiredOrders).toBeGreaterThanOrEqual(1);
    expect(r.endedSubscriptions).toBe(2);
    expect((await call("GET", `/api/v1/me/orders/${o.id}`, other)).json().status).toBe("expired");
    // A late success still delivers: the money was taken.
    const late = await applyPaymentResult(db, "test", { verified: true, type: "payment", orderId: o.id, txnId: "late-1", success: true, pending: false, amount: 1200, failureReason: null }, {}, settings);
    expect(late.status).toBe("paid");
  });

  it("payments are off when no provider is set up", async () => {
    const off = await setup({ jobs: false, payments: null });
    const u = await newUser("x");
    const r = await off.app.inject({ method: "POST", url: "/api/v1/checkout", headers: u.auth, payload: { kind: "gym_plan", itemId: planId, idempotencyKey: "off-000001" } });
    expect(r.statusCode).toBe(503);
    expect(r.json().error.code).toBe("payments_unavailable");
    await off.app.close();
    await off.db.destroy();
  });
});
