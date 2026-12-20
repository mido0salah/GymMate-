import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

// Gym pickup (click and collect): the member picks a gym at checkout, the
// seller sends the parcel there, the desk receives it and hands it over
// against the member's code, and the gym earns a share of the order.

let app: FastifyInstance;
let db: Db;
let seller: TestUser, buyer: TestUser, admin: TestUser, owner: TestUser, desk: TestUser, stranger: TestUser;
let gymId: string, zamalek: string, maadi: string, whey: string;
const provider = new TestProvider("p".repeat(64));
const person = { name: "Mona Adel", phone: "+201001234567" };

const call = (method: "GET" | "POST" | "PATCH" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string, amount: number) =>
  app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome: "pay", amount } });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
const ledger = async (orderId: string) =>
  (await db.selectFrom("ledger_entries").select(["account_type", "kind", "amount"]).where("order_id", "=", orderId).orderBy("account_type").orderBy("kind").execute())
    .map((e) => `${e.account_type}:${e.kind}:${e.amount}`);

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [seller, buyer, admin, owner, desk, stranger] = (await Promise.all(["seller", "buyer", "admin", "owner", "desk", "stranger"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [seller, buyer, admin, owner, desk, stranger]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  await db.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "marketplace.supplements").execute();

  const sellerId = (await call("POST", "/api/v1/seller/apply", seller, { name: "Nutri Store", phone: "+201112223334", city: "Giza", licenseNo: "CR-55123", shippingFee: 60, pickupFee: 20 })).json().id;
  await call("POST", `/api/v1/admin/sellers/${sellerId}/review`, admin, { status: "approved" });
  whey = (await call("POST", "/api/v1/seller/products", seller, { titleEn: "Whey 2lb", titleAr: "واي", category: "protein", price: 2000, stock: 10 })).json().id;

  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Gym", city: "Cairo", firstBranch: { name: "Zamalek" } })).json().id;
  zamalek = (await call("GET", g("/branches"), owner)).json().items[0].id;
  maadi = (await call("POST", g("/branches"), owner, { name: "Maadi", city: "Cairo" })).json().id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: zamalek })).statusCode).toBe(201);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("gym opts in", () => {
  it("only verified gyms can turn pickup on, and only managers can change it", async () => {
    await db.updateTable("gyms").set({ verification_status: "pending" }).where("id", "=", gymId).execute();
    const r = await call("PUT", g(`/pickup/${zamalek}`), owner, { enabled: true, capacity: 2, note: "Reception, 10 am to 10 pm" });
    expect(r.statusCode).toBe(409);
    expect(r.json().error.code).toBe("gym_not_verified");
    expect((await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" })).statusCode).toBe(200);
    expect((await call("PUT", g(`/pickup/${zamalek}`), desk, { enabled: true })).statusCode).toBe(403);
    const ok = await call("PUT", g(`/pickup/${zamalek}`), owner, { enabled: true, capacity: 2, note: "Reception, 10 am to 10 pm" });
    expect(ok.statusCode, ok.body).toBe(200);
    expect(ok.json()).toMatchObject({ branchName: "Zamalek", enabled: true, capacity: 2, open: 0 });
    const s = (await call("GET", g("/pickup"), owner)).json();
    expect(s).toMatchObject({ verified: true, sharePercent: 4, waiting: 0, incoming: 0, earnedTotal: 0 });
    expect(s.points.map((p: { branchName: string; enabled: boolean }) => [p.branchName, p.enabled])).toEqual([["Maadi", false], ["Zamalek", true]]);
    // The desk sees the counts but not the money.
    expect((await call("GET", g("/pickup"), desk)).json()).toMatchObject({ earnedTotal: null, earned30d: null });
    expect((await call("GET", g("/pickup"), stranger)).statusCode).toBe(403);
  });

  it("members see enabled pickup gyms", async () => {
    const items = (await call("GET", "/api/v1/shop/pickup-points", buyer)).json().items;
    expect(items).toEqual([expect.objectContaining({ branchId: zamalek, gymName: "Iron Gym", branchName: "Zamalek", note: "Reception, 10 am to 10 pm", mine: false, full: false })]);
    expect((await call("GET", "/api/v1/shop/pickup-points?q=nothing", buyer)).json().items).toHaveLength(0);
  });
});

describe("click and collect", () => {
  let shopOrderId: string, orderId: string, code: string;

  it("checkout to a gym: pickup fee instead of delivery, and the gym's share comes out of GymMate's commission", async () => {
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: person, idempotencyKey: "pick-0000" })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: person, pickupBranchId: maadi, idempotencyKey: "pick-0001" })).statusCode).toBe(404);
    const r = await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 2 }], ship: person, pickupBranchId: zamalek, idempotencyKey: "pick-0002" });
    expect(r.statusCode, r.body).toBe(201);
    const o = r.json();
    shopOrderId = o.id;
    orderId = o.orderId;
    code = o.pickup.code;
    expect(code).toMatch(/^\d{6}$/);
    expect(o).toMatchObject({ fulfilment: "gym_pickup", itemsTotal: 4000, shippingFee: 20, total: 4020, ship: { city: null, address: null }, pickup: { gymId, branchId: zamalek, gymName: "Iron Gym" } });
    const money = await db.selectFrom("orders").select(["commission_amount", "payee_amount", "partner_amount", "partner_gym_id"]).where("id", "=", orderId).executeTakeFirstOrThrow();
    // Seller: 4020 - 10% of 4000 = 3620, same as without pickup. GymMate 400 - 160; gym 4% of 4000.
    expect(money).toEqual({ commission_amount: "240.00", payee_amount: "3620.00", partner_amount: "160.00", partner_gym_id: gymId });
  });

  it("payment credits seller, GymMate and the gym", async () => {
    expect((await pay(orderId, 4020)).json().status).toBe("paid");
    expect(await ledger(orderId)).toEqual(["gym:commission:160.00", "platform:commission:240.00", "seller:sale:3620.00"]);
    expect((await call("GET", g("/wallet"), owner)).json()).toMatchObject({ pending: 160 });
  });

  it("the seller ships to the gym but can't mark it delivered; the code stays private", async () => {
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, seller, { status: "shipped", tracking: "BOSTA-9" })).json()).toMatchObject({ status: "shipped" });
    expect((await call("POST", `/api/v1/seller/orders/${shopOrderId}/status`, seller, { status: "delivered" })).statusCode).toBe(409);
    expect((await call("GET", "/api/v1/seller/orders", seller)).json().items[0].pickup).toMatchObject({ branchName: "Zamalek", code: null });
    expect((await call("POST", `/api/v1/shop/orders/${shopOrderId}/received`, buyer)).statusCode).toBe(409);
    expect((await call("GET", `/api/v1/shop/orders/${shopOrderId}`, buyer)).json().pickup.code).toBe(code);
  });

  it("the desk receives it; the member is told; capacity counts it", async () => {
    const incoming = (await call("GET", g("/pickup/parcels?view=incoming"), desk)).json().items;
    expect(incoming).toEqual([expect.objectContaining({ id: shopOrderId, status: "shipped", memberName: "Mona Adel", memberPhoneEnd: "567", gymShare: null, items: [{ title: "Whey 2lb", quantity: 2 }] })]);
    expect((await call("POST", g(`/pickup/parcels/${shopOrderId}/collect`), desk, { code })).statusCode).toBe(409);
    expect((await call("POST", g(`/pickup/parcels/${shopOrderId}/arrived`), stranger)).statusCode).toBe(403);
    const a = await call("POST", g(`/pickup/parcels/${shopOrderId}/arrived`), desk);
    expect(a.statusCode, a.body).toBe(200);
    expect(a.json()).toMatchObject({ status: "at_gym" });
    expect((await call("POST", g(`/pickup/parcels/${shopOrderId}/arrived`), desk)).statusCode).toBe(409);
    const notes = (await call("GET", "/api/v1/me/notifications", buyer)).json().items.map((n: { type: string }) => n.type);
    expect(notes).toContain("shop.at_gym");
    expect((await call("GET", g("/pickup"), owner)).json()).toMatchObject({ waiting: 1, incoming: 0 });
    expect((await call("GET", g("/pickup/parcels?view=waiting"), owner)).json().items[0]).toMatchObject({ id: shopOrderId, gymShare: 160 });
  });

  it("a full branch refuses new pickups", async () => {
    const second = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: person, pickupBranchId: zamalek, idempotencyKey: "pick-0003" }));
    expect(second.statusCode).toBe(201);
    // Unpaid checkouts don't hold a place; paid ones do.
    expect((await call("GET", "/api/v1/shop/pickup-points", buyer)).json().items[0].full).toBe(false);
    await pay(second.json().orderId, 2020);
    expect((await call("GET", "/api/v1/shop/pickup-points", buyer)).json().items[0].full).toBe(true);
    const third = await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: person, pickupBranchId: zamalek, idempotencyKey: "pick-0004" });
    expect(third.statusCode).toBe(409);
    expect((await call("POST", `/api/v1/seller/orders/${second.json().id}/cancel`, seller, { reason: "out of stock" })).json().status).toBe("refunded");
    expect((await call("GET", "/api/v1/shop/pickup-points", buyer)).json().items[0].full).toBe(false);
  });

  it("wrong codes are counted and lock the parcel until the member gets a new code", async () => {
    const wrong = code === "000000" ? "111111" : "000000";
    for (let i = 0; i < 5; i++) {
      const r = await call("POST", g(`/pickup/parcels/${shopOrderId}/collect`), desk, { code: wrong });
      expect(r.statusCode).toBe(400);
      expect(r.json().error.code).toBe("wrong_code");
    }
    const locked = await call("POST", g(`/pickup/parcels/${shopOrderId}/collect`), desk, { code });
    expect(locked.statusCode).toBe(423);
    expect((await call("GET", g("/pickup/parcels?view=waiting"), desk)).json().items[0].locked).toBe(true);
    expect((await call("POST", `/api/v1/shop/orders/${shopOrderId}/pickup-code`, stranger)).statusCode).toBe(409);
    const fresh = (await call("POST", `/api/v1/shop/orders/${shopOrderId}/pickup-code`, buyer)).json().pickup.code;
    expect(fresh).toMatch(/^\d{6}$/);
    code = fresh;
  });

  it("the right code hands it over", async () => {
    const r = await call("POST", g(`/pickup/parcels/${shopOrderId}/collect`), desk, { code });
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toMatchObject({ status: "delivered", collectedAt: expect.any(String) });
    const o = (await call("GET", `/api/v1/shop/orders/${shopOrderId}`, buyer)).json();
    expect(o).toMatchObject({ status: "delivered", pickup: { code: null } });
    expect((await call("GET", g("/pickup/parcels?view=done"), desk)).json().items.map((p: { id: string }) => p.id)).toContain(shopOrderId);
    expect((await call("GET", g("/pickup"), owner)).json()).toMatchObject({ waiting: 0, earnedTotal: 160 });
  });
});

describe("refunds", () => {
  it("a seller cancellation takes the gym's share back too", async () => {
    const o = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: person, pickupBranchId: zamalek, idempotencyKey: "pick-0005" })).json();
    await pay(o.orderId, 2020);
    expect((await call("POST", `/api/v1/seller/orders/${o.id}/cancel`, seller, { reason: "out of stock" })).json().status).toBe("refunded");
    expect(await ledger(o.orderId)).toEqual(["gym:commission:80.00", "gym:refund:-80.00", "platform:commission:120.00", "platform:refund:-120.00", "seller:refund:-1820.00", "seller:sale:1820.00"]);
    expect((await call("GET", g("/pickup"), owner)).json().earnedTotal).toBe(160);
  });
});

describe("home delivery still works", () => {
  it("no gym share without pickup", async () => {
    const o = (await call("POST", "/api/v1/shop/checkout", buyer, { items: [{ productId: whey, quantity: 1 }], ship: { ...person, city: "Cairo", address: "12 Street 9, Maadi" }, idempotencyKey: "pick-0006" })).json();
    expect(o).toMatchObject({ fulfilment: "delivery", shippingFee: 60, pickup: null });
    const money = await db.selectFrom("orders").select(["commission_amount", "partner_amount", "partner_gym_id"]).where("id", "=", o.orderId).executeTakeFirstOrThrow();
    expect(money).toEqual({ commission_amount: "200.00", partner_amount: "0.00", partner_gym_id: null });
  });
});

