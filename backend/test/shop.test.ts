import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { runPaymentJobs } from "../src/services/payments.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let seller: TestUser, buyer: TestUser, admin: TestUser, other: TestUser;
let sellerId: string, whey: string, creatine: string, otherSellerProduct: string;
const provider = new TestProvider("s".repeat(64));
const ship = { name: "Mona Adel", phone: "+201001234567", city: "Cairo", address: "12 Street 9, Maadi" };

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string, amount: number, outcome: "pay" | "decline" = "pay") =>
  app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome, amount } });
const stock = async (id: string) => (await db.selectFrom("products").select("stock").where("id", "=", id).executeTakeFirstOrThrow()).stock;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [seller, buyer, admin, other] = (await Promise.all(["seller", "buyer", "admin", "other"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [seller, buyer, admin, other]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("sellers", () => {
  it("apply, wait for review, then list products", async () => {
    const a = await call("POST", "/api/v1/seller/apply", seller, { name: "Nutri Store", phone: "+201112223334", city: "Giza", licenseNo: "CR-55123", shippingFee: 60 });
    expect(a.statusCode).toBe(201);
    sellerId = a.json().id;
    expect(a.json().status).toBe("pending");
    expect((await call("POST", "/api/v1/seller/products", seller, { titleEn: "Whey", titleAr: "واي", category: "protein", price: 2400, stock: 5 })).statusCode).toBe(403);
    expect((await call("GET", "/api/v1/admin/sellers", seller)).statusCode).toBe(403);
    expect((await call("GET", "/api/v1/admin/sellers", admin)).json().items.map((s: { id: string }) => s.id)).toEqual([sellerId]);
    expect((await call("POST", `/api/v1/admin/sellers/${sellerId}/review`, admin, { status: "approved" })).json().status).toBe("approved");
    whey = (await call("POST", "/api/v1/seller/products", seller, { titleEn: "Whey Gold 2lb", titleAr: "واي جولد ٢ رطل", category: "protein", brand: "ON", price: 2400, stock: 5 })).json().id;
    creatine = (await call("POST", "/api/v1/seller/products", seller, { titleEn: "Creatine 300g", titleAr: "كرياتين ٣٠٠ جرام", category: "creatine", price: 850, stock: 2 })).json().id;
    const roles = await db.selectFrom("user_roles").select("role_code").where("user_id", "=", seller.id).execute();
    expect(roles.map((r) => r.role_code)).toContain("supplement_seller");
  });
});

describe("browsing", () => {
  it("the shop is closed until its flag is on", async () => {
    const r = await call("GET", "/api/v1/shop/products", buyer);
    expect(r.statusCode).toBe(403);
    expect(r.json().error.code).toBe("shop_closed");
    await db.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "marketplace.supplements").execute();
  });

  it("lists, filters and searches approved products", async () => {
    expect((await call("GET", "/api/v1/shop/products", buyer)).json().items).toHaveLength(2);
    expect((await call("GET", "/api/v1/shop/products?category=creatine", buyer)).json().items.map((p: { id: string }) => p.id)).toEqual([creatine]);
    expect((await call("GET", "/api/v1/shop/products?q=gold", buyer)).json().items.map((p: { id: string }) => p.id)).toEqual([whey]);
    expect((await call("GET", "/api/v1/shop/products?q=واي", buyer)).json().items.map((p: { id: string }) => p.id)).toEqual([whey]);
    const p = (await call("GET", `/api/v1/shop/products/${whey}`, buyer)).json();
    expect(p).toMatchObject({ sellerName: "Nutri Store", price: 2400, inStock: true, shippingFee: 60 });
  });
});

describe("buying", () => {
  let shopOrderId: string, orderId: string;
  it("checkout reserves stock and prices goods plus delivery", async () => {
    const r = await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 2 }, { productId: creatine, quantity: 1 }], ship, idempotencyKey: "shop-0001" });
    expect(r.statusCode).toBe(201);
    const o = r.json();
    shopOrderId = o.id;
    orderId = o.orderId;
    expect(o).toMatchObject({ status: "awaiting_payment", itemsTotal: 5650, shippingFee: 60, total: 5710, payment: { status: "pending" } });
    expect(o.payment.checkoutUrl).toContain("/payments/test/checkout/");
    expect(await stock(whey)).toBe(3);
    expect(await stock(creatine)).toBe(1);
    // Same key: same order, no second reservation.
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 2 }], ship, idempotencyKey: "shop-0001" })).json().id).toBe(shopOrderId);
    expect(await stock(whey)).toBe(3);
    const money = await db.selectFrom("orders").select(["commission_amount", "payee_amount"]).where("id", "=", orderId).executeTakeFirstOrThrow();
    expect(money).toEqual({ commission_amount: "565.00", payee_amount: "5145.00" }); // 10% of goods only
  });

  it("refuses more than in stock, own products, and mixed sellers", async () => {
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: creatine, quantity: 2 }], ship, idempotencyKey: "shop-0002" })).statusCode).toBe(409);
    expect((await call("POST", "/api/v1/shop/checkout", seller, { items: [{ productId: creatine, quantity: 1 }], ship, idempotencyKey: "shop-0003" })).statusCode).toBe(400);
    await call("POST", "/api/v1/seller/apply", other, { name: "Gear Hub", phone: "+201112223335", city: "Cairo", licenseNo: "CR-777" });
    const otherId = (await call("GET", "/api/v1/seller", other)).json().id;
    await call("POST", `/api/v1/admin/sellers/${otherId}/review`, admin, { status: "approved" });
    otherSellerProduct = (await call("POST", "/api/v1/seller/products", other, { titleEn: "Lifting belt", titleAr: "حزام", category: "gear", price: 900, stock: 3 })).json().id;
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }, { productId: otherSellerProduct, quantity: 1 }], ship, idempotencyKey: "shop-0004" })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: { ...ship, phone: "0100" }, idempotencyKey: "shop-0005" })).statusCode).toBe(400);
  });

  it("payment moves it to the seller, who ships it; the buyer confirms", async () => {
    expect((await pay(orderId, 5710)).json().status).toBe("paid");
    expect((await call("GET", `/api/v1/shop/orders/${shopOrderId}`, buyer)).json()).toMatchObject({ status: "paid", payment: { status: "paid", checkoutUrl: null } });
    const queue = (await call("GET", "/api/v1/seller/orders", seller)).json().items;
    expect(queue.map((o: { id: string }) => o.id)).toEqual([shopOrderId]);
    expect(queue[0].items).toHaveLength(2);
    expect((await call("GET", "/api/v1/seller/orders", other)).json().items).toHaveLength(0);
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, seller, { status: "delivered" })).statusCode).toBe(409);
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, seller, { status: "preparing" })).json().status).toBe("preparing");
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, other, { status: "shipped" })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, seller, { status: "shipped", tracking: "BOSTA-123" })).json()).toMatchObject({ status: "shipped", tracking: "BOSTA-123" });
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/cancel`, seller, { reason: "too late" })).statusCode).toBe(409);
    const notes = (await call("GET", "/api/v1/me/notifications", buyer)).json().items.map((n: { type: string }) => n.type);
    expect(notes).toContain("shop.shipped");
    expect((await call("POST", `/api/v1/shop/orders/${shopOrderId}/received`, buyer)).json().status).toBe("delivered");
    expect(await stock(whey)).toBe(3);
    const w = (await call("GET", "/api/v1/seller/wallet", seller)).json();
    expect(w).toMatchObject({ pending: 5145, available: 0 });
  });

  it("a declined payment cancels and returns the stock", async () => {
    const o = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 3 }], ship, idempotencyKey: "shop-0006" })).json();
    expect(await stock(whey)).toBe(0);
    expect((await call("GET", "/api/v1/shop/products/" + whey, buyer)).json().inStock).toBe(false);
    await pay(o.orderId, 7260, "decline");
    expect((await call("GET", `/api/v1/shop/orders/${o.id}`, buyer)).json().status).toBe("cancelled");
    expect(await stock(whey)).toBe(3);
  });

  it("abandoned checkouts give the stock back; a late payment takes it again", async () => {
    const o = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: creatine, quantity: 1 }], ship, idempotencyKey: "shop-0007" })).json();
    expect(await stock(creatine)).toBe(0);
    await sql`update orders set created_at = now() - interval '3 hours' where id = ${o.orderId}`.execute(db);
    await runPaymentJobs(db);
    expect(await stock(creatine)).toBe(1);
    expect((await pay(o.orderId, 910)).json().status).toBe("paid");
    expect(await stock(creatine)).toBe(0);
    expect((await call("GET", `/api/v1/shop/orders/${o.id}`, buyer)).json().status).toBe("paid");
  });

  it("the seller cancels before shipping: full refund, stock back", async () => {
    const o = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship, idempotencyKey: "shop-0008" })).json();
    await pay(o.orderId, 2460);
    expect(await stock(whey)).toBe(2);
    const r = await call("POST", `/api/v1/seller/orders/${o.id}/cancel`, seller, { reason: "Expired batch" });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toMatchObject({ status: "refunded", payment: { status: "refunded" } });
    expect(await stock(whey)).toBe(3);
  });

  it("admins can block a product", async () => {
    await call("POST", `/api/v1/admin/products/${whey}/block`, admin, { blocked: true, reason: "Counterfeit reports" });
    expect((await call("GET", `/api/v1/shop/products/${whey}`, buyer)).statusCode).toBe(404);
    expect((await call("PATCH", `/api/v1/seller/products/${whey}`, seller, { stock: 10 })).statusCode).toBe(403);
  });
});
