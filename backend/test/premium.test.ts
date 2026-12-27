import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import type { AiModel, JsonCall } from "../src/ai/model.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

// GymMate Premium: paid to GymMate, 30 days at a time, raises the AI limits.

let app: FastifyInstance;
let db: Db;
let mona: TestUser, admin: TestUser;
const provider = new TestProvider("t".repeat(64));
const today = localDate();
const fake: AiModel = {
  name: "fake-model",
  async json<T>(call: JsonCall<T>) {
    return { data: call.parse({ answer: "Drink water.", see_professional: false }), model: "fake-model", inputTokens: 1, outputTokens: 1 };
  },
};

const call = (method: "GET" | "POST", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string) => app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome: "pay" } });
const ask = (u: TestUser) => call("POST", "/api/v1/me/ai/ask", u, { question: "How much water should I drink?", lang: "en" });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider, ai: fake }, { PREMIUM_PRICE: "99", AI_DAILY_LIMIT: "2", AI_PREMIUM_DAILY_LIMIT: "5" }));
  [mona, admin] = (await Promise.all(["mona", "admin"].map(newUser))) as [TestUser, TestUser];
  for (const u of [mona, admin]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("GymMate Premium", () => {
  let orderId: string;
  it("free members hit the free AI limit", async () => {
    expect((await call("GET", "/api/v1/me/premium", mona)).json()).toEqual({ available: true, price: 99, days: 30, activeUntil: null, aiDailyLimit: 5, freeAiDailyLimit: 2 });
    for (let i = 0; i < 2; i++) expect((await ask(mona)).statusCode).toBe(200);
    expect((await ask(mona)).statusCode).toBe(429);
  });

  it("paying gives 30 days, all of it to GymMate, and a higher limit", async () => {
    const o = (await call("POST", "/api/v1/checkout", mona, { kind: "premium", idempotencyKey: "premium-0001" })).json();
    expect(o).toMatchObject({ kind: "premium", amount: 99, payeeType: "platform", status: "pending" });
    orderId = o.id;
    expect((await pay(orderId)).json().status).toBe("paid");
    expect((await call("GET", "/api/v1/me/premium", mona)).json().activeUntil).toBe(addDays(today, 29));
    const row = await db.selectFrom("orders").selectAll().where("id", "=", orderId).executeTakeFirstOrThrow();
    expect([Number(row.commission_amount), Number(row.payee_amount)]).toEqual([99, 0]);
    const ledger = await db.selectFrom("ledger_entries").select(["account_type", "amount"]).where("order_id", "=", orderId).execute();
    expect(ledger.map((l) => [l.account_type, Number(l.amount)])).toEqual([["platform", 99]]);
    expect((await call("GET", "/api/v1/me/ai/usage", mona)).json().limit).toBe(5);
    expect((await ask(mona)).statusCode).toBe(200);
  });

  it("a second month starts after the first", async () => {
    const o = (await call("POST", "/api/v1/checkout", mona, { kind: "premium", idempotencyKey: "premium-0002" })).json();
    await pay(o.id);
    expect((await call("GET", "/api/v1/me/premium", mona)).json().activeUntil).toBe(addDays(today, 59));
  });

  it("a refund takes the month away", async () => {
    expect((await call("POST", `/api/v1/admin/orders/${orderId}/refund`, admin, { reason: "Asked for a refund" })).statusCode).toBe(200);
    const periods = await db.selectFrom("premium_periods").select(["status", "starts_on"]).orderBy("starts_on").execute();
    expect(periods.map((p) => p.status)).toEqual(["refunded", "active"]);
    // The second month hasn't started yet, so there's no Premium today.
    expect((await call("GET", "/api/v1/me/premium", mona)).json().activeUntil).toBeNull();
  });
});

describe("not sold", () => {
  it("without a price, Premium can't be bought", async () => {
    const other = await setup({ jobs: false, payments: provider });
    const u = await newUser("x");
    await other.app.inject({ method: "GET", url: "/api/v1/me", headers: u.auth });
    expect((await other.app.inject({ method: "GET", url: "/api/v1/me/premium", headers: u.auth })).json()).toMatchObject({ available: false, price: null });
    expect((await other.app.inject({ method: "POST", url: "/api/v1/checkout", headers: u.auth, payload: { kind: "premium", idempotencyKey: "premium-x-01" } })).statusCode).toBe(404);
    await other.app.close();
    await other.db.destroy();
  });
});
