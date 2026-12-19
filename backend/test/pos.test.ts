import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, u1: TestUser;
let gymId: string, branchA: string, monthly: string, memberId: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser | null, payload?: unknown, headers: Record<string, string> = {}) =>
  app.inject({ method, url, headers: { ...(user ? user.auth : {}), ...headers }, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, u1] = (await Promise.all(["owner", "desk", "u1"].map(newUser))) as [TestUser, TestUser, TestUser];
  for (const u of [owner, desk, u1]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Brand Gym", city: "Cairo", firstBranch: { name: "Zamalek" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
  const m = (await call("POST", g("/members"), desk, { fullName: "Aya", membership: { planId: monthly, amountPaid: 600 } })).json();
  memberId = m.id;
  await call("POST", "/api/v1/me/gyms/join", u1, { code: m.joinCode });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("brand", () => {
  it("owners set the logo, colour and tagline; members see them", async () => {
    const body = { logoUrl: "https://cdn.example.com/logo.png", brandColor: "#FF6600", tagline: "Train hard" };
    expect((await call("PATCH", g("/brand"), desk, body)).statusCode).toBe(403);
    expect((await call("PATCH", g("/brand"), owner, { logoUrl: "http://x.com/a.png" })).statusCode).toBe(400);
    expect((await call("PATCH", g("/brand"), owner, { brandColor: "orange" })).statusCode).toBe(400);
    const r = await call("PATCH", g("/brand"), owner, body);
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toEqual(body);
    const mine = (await call("GET", "/api/v1/me/gyms", u1)).json().items[0];
    expect(mine).toMatchObject({ logoUrl: body.logoUrl, brandColor: "#FF6600", tagline: "Train hard" });
  });
});

describe("cashier", () => {
  let water: string, protein: string, locker: string, saleId: string;
  it("managers add items; the desk can't", async () => {
    expect((await call("POST", g("/products"), desk, { name: "Water", price: 10 })).statusCode).toBe(403);
    water = (await call("POST", g("/products"), owner, { name: "Water", category: "drinks", price: 10, cost: 6, stock: 5, lowStockAt: 2, barcode: "6221234" })).json().id;
    protein = (await call("POST", g("/products"), owner, { name: "Protein bar", category: "snacks", price: 45.5, cost: 30, stock: 20 })).json().id;
    locker = (await call("POST", g("/products"), owner, { name: "Locker (day)", category: "services", price: 20 })).json().id;
    expect((await call("POST", g("/products"), owner, { name: "Water 2", price: 10, barcode: "6221234" })).statusCode).toBe(409);
    const list = (await call("GET", g("/products"), desk)).json().items;
    expect(list).toHaveLength(3);
    expect(list.find((p: { id: string }) => p.id === locker)).toMatchObject({ stock: null, low: false });
  });

  it("the desk sells: stock goes down, it's a payment with a receipt, and low stock is flagged", async () => {
    const r = await call("POST", g("/sales"), desk, { branchId: branchA, memberId, method: "cash", items: [{ productId: water, qty: 2 }, { productId: protein, qty: 1 }, { productId: water, qty: 1 }, { productId: locker, qty: 1 }] });
    expect(r.statusCode, r.body).toBe(201);
    const s = r.json();
    expect(s).toMatchObject({ total: 95.5, profit: 95.5 - 48, method: "cash", memberName: "Aya" });
    expect(s.items).toHaveLength(3);
    expect(s.lowStock).toEqual([{ name: "Water", stock: 2 }]);
    expect(s.paymentId).toBeTruthy();
    saleId = s.id;
    const receipt = await call("GET", g(`/payments/${s.paymentId}/receipt`), desk);
    expect(receipt.statusCode, receipt.body).toBe(200);
    const big = await call("POST", g("/sales"), desk, { branchId: branchA, items: [{ productId: water, qty: 3 }] });
    expect(big.statusCode).toBe(409);
    expect(big.json().error.code).toBe("out_of_stock");
    expect((await call("GET", g("/products"), desk)).json().items.find((p: { id: string }) => p.id === water).stock).toBe(2);
  });

  it("the day's sales add up; the finance page shows cashier income", async () => {
    const d = (await call("GET", g(`/sales?date=${today}`), owner)).json();
    expect(d).toMatchObject({ total: 95.5, count: 1, byMethod: { cash: 95.5 } });
    expect(d.top[0]).toMatchObject({ name: "Protein bar", qty: 1, amount: 45.5 });
    const fin = (await call("GET", g(`/finance/summary?month=${today.slice(0, 7)}`), owner)).json();
    expect(fin.incomeByPlan.find((x: { nameEn: string }) => x.nameEn === "Cashier")).toMatchObject({ amount: 95.5, count: 1 });
  });

  it("restock and count; undoing a sale puts stock back and records a refund", async () => {
    let r = await call("POST", g(`/products/${water}/stock`), owner, { kind: "restock", qty: 10 });
    expect(r.json().stock).toBe(12);
    r = await call("POST", g(`/products/${water}/stock`), owner, { kind: "count", qty: 11, note: "One broke" });
    expect(r.json().stock).toBe(11);
    expect((await call("POST", g(`/products/${locker}/stock`), owner, { kind: "restock", qty: 1 })).statusCode).toBe(409);
    expect((await call("POST", g(`/sales/${saleId}/void`), desk, { reason: "Changed mind" })).statusCode).toBe(403);
    const v = await call("POST", g(`/sales/${saleId}/void`), owner, { reason: "Changed mind" });
    expect(v.statusCode, v.body).toBe(200);
    expect(v.json().voided).toBe(true);
    expect((await call("GET", g("/products"), owner)).json().items.find((p: { id: string }) => p.id === water).stock).toBe(14);
    expect((await call("POST", g(`/sales/${saleId}/void`), owner, { reason: "Again" })).statusCode).toBe(409);
    const moves = (await call("GET", g(`/products/${water}/moves`), owner)).json().items.map((m: { reason: string; qty: number }) => [m.reason, m.qty]);
    expect(moves).toEqual([["void", 3], ["count", -1], ["restock", 10], ["sale", -3], ["restock", 5]]);
    const refund = await db.selectFrom("gym_expenses").select(["amount", "note"]).where("gym_id", "=", gymId).execute();
    expect(refund.map((e) => Number(e.amount))).toEqual([95.5]);
    expect((await call("GET", g(`/sales?date=${today}`), owner)).json()).toMatchObject({ total: 0, count: 0 });
  });
});

describe("door devices", () => {
  let key: string, deviceId: string;
  it("owners register a door and get its key once", async () => {
    expect((await call("POST", g("/devices"), desk, { branchId: branchA, name: "Main gate" })).statusCode).toBe(403);
    const r = await call("POST", g("/devices"), owner, { branchId: branchA, name: "Main gate" });
    expect(r.statusCode, r.body).toBe(201);
    key = r.json().key;
    deviceId = r.json().id;
    expect(key).toMatch(/^gmd_/);
    const list = (await call("GET", g("/devices"), owner)).json().items;
    expect(list[0]).toMatchObject({ name: "Main gate", keyHint: key.slice(-4), status: "active" });
    expect(list[0].key).toBeUndefined();
  });

  it("opens for a valid member QR, again on re-entry, and not for junk", async () => {
    const qr = (await call("GET", `/api/v1/me/gyms/${memberId}/qr`, u1)).json().token;
    expect((await call("POST", "/api/v1/door/check", null, { code: qr })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/door/check", null, { code: qr }, { "x-device-key": "gmd_wrong_key_123" })).statusCode).toBe(401);
    let r = await call("POST", "/api/v1/door/check", null, { code: qr }, { "x-device-key": key });
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toMatchObject({ open: true, result: "ok", memberName: "Aya" });
    r = await call("POST", "/api/v1/door/check", null, { code: qr }, { "x-device-key": key });
    expect(r.json()).toMatchObject({ open: true, result: "duplicate" });
    r = await call("POST", "/api/v1/door/check", null, { code: "GM1.junk.junk" }, { "x-device-key": key });
    expect(r.json()).toMatchObject({ open: false, result: "invalid_code" });
    const visits = (await call("GET", g("/check-ins"), owner)).json().items;
    expect(visits.filter((v: { result: string }) => v.result === "ok")).toHaveLength(1);
    expect((await call("GET", g("/devices"), owner)).json().items[0].lastSeenAt).toBeTruthy();
  });

  it("a revoked door stops working", async () => {
    expect((await call("POST", g(`/devices/${deviceId}/revoke`), owner)).json().status).toBe("revoked");
    expect((await call("POST", "/api/v1/door/check", null, { code: "GM1.x.y" }, { "x-device-key": key })).statusCode).toBe(401);
  });
});

describe("offline desk", () => {
  it("a scan saved offline is checked and recorded as of when it happened", async () => {
    const qr = (await call("GET", `/api/v1/me/gyms/${memberId}/qr`, u1)).json().token;
    const at = new Date(Date.now() - 3 * 3_600_000);
    const r = await call("POST", g("/check-ins"), desk, { branchId: branchA, code: qr, offlineAt: at.toISOString() });
    expect(r.statusCode, r.body).toBe(200);
    // The door visit was just now, more than 2 hours later, so this one counts too.
    expect(r.json()).toMatchObject({ result: "ok", memberName: "Aya" });
    expect(Math.abs(new Date(r.json().at).getTime() - at.getTime())).toBeLessThan(1000);
    const again = await call("POST", g("/check-ins"), desk, { branchId: branchA, code: qr, offlineAt: new Date(at.getTime() + 60_000).toISOString() });
    expect(again.json().result).toBe("duplicate");
    const old = await call("POST", g("/check-ins"), desk, { branchId: branchA, code: qr, offlineAt: new Date(Date.now() - 25 * 3_600_000).toISOString() });
    expect(old.statusCode).toBe(400);
  });
});
