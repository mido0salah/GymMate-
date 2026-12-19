import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { runCoachJobs } from "../src/routes/coach-business.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, sara: TestUser, buyer: TestUser, stranger: TestUser;
let saraLink: string, packageId: string;
const provider = new TestProvider("t".repeat(64));
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url: `/api/v1${url}`, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string) =>
  app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome: "pay" } });
const notes = async (u: TestUser) => (await call("GET", "/me/notifications", u)).json().items as { type: string; title: string; body: string }[];

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [coach, sara, buyer, stranger] = (await Promise.all([newUser("coach"), newUser("sara"), newUser("buyer"), newUser("stranger")])) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, sara, buyer, stranger]) await call("GET", "/me", u);
  await call("PATCH", "/me/profile", sara, { displayName: "Sara" });
  await call("PUT", "/coach/profile", coach, { displayName: "Coach Mona", bio: "Ten years of coaching women in Cairo, fat loss and strength, online and in the gym.", specialties: ["women"], modes: ["online"] });
  await call("POST", "/coach/profile/publish", coach, { published: true });
  saraLink = (await call("POST", "/coach/clients/invite", coach, { email: sara.email, mode: "online" })).json().id;
  await call("POST", `/me/coaches/${saraLink}/respond`, sara, { accept: true });
  packageId = (await call("POST", "/coach/packages", coach, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price: 1000 })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("settings and intake", () => {
  it("the coach sets questions and payment instructions", async () => {
    const s = await call("PUT", "/coach/settings", coach, { intakeQuestions: ["Any supplements?", "Why now?"], paymentInstructions: "InstaPay: mona@instapay" });
    expect(s.json()).toEqual({ intakeQuestions: ["Any supplements?", "Why now?"], paymentInstructions: "InstaPay: mona@instapay" });
    expect((await call("PUT", "/coach/settings", sara, { intakeQuestions: [], paymentInstructions: "" })).statusCode).toBe(404);
  });

  it("the client fills the form, the coach is told and reads it", async () => {
    const empty = (await call("GET", `/me/coaches/${saraLink}/intake`, sara)).json();
    expect(empty).toMatchObject({ answers: null, questions: ["Any supplements?", "Why now?"] });
    expect((await call("GET", `/me/coaches/${saraLink}/intake`, stranger)).statusCode).toBe(404);
    const answers = { goal: "lose_fat", targetWeightKg: 62, injuries: "Lower back", daysPerWeek: 4, place: "gym", foodsAvoided: "Lactose", custom: [{ question: "Why now?", answer: "Wedding in June" }] };
    expect((await call("PUT", `/me/coaches/${saraLink}/intake`, sara, { ...answers, daysPerWeek: 9 })).statusCode).toBe(400);
    const r = await call("PUT", `/me/coaches/${saraLink}/intake`, sara, answers);
    expect(r.statusCode).toBe(200);
    expect((await notes(coach)).map((n) => n.type)).toContain("coach.intake_submitted");
    const seen = (await call("GET", `/coach/clients/${sara.id}/intake`, coach)).json();
    expect(seen.answers).toMatchObject({ goal: "lose_fat", injuries: "Lower back", custom: [{ answer: "Wedding in June" }] });
    expect((await call("GET", `/coach/clients/${sara.id}/intake`, stranger)).statusCode).toBe(404);
    const roster = (await call("GET", "/coach/roster", coach)).json().items;
    expect(roster[0].intakeDone).toBe(true);
  });
});

describe("discount codes", () => {
  it("creates codes, quotes, and a paid order uses the code once", async () => {
    expect((await call("POST", "/coach/discount-codes", coach, { code: "ramadan", kind: "percent", value: 95 })).statusCode).toBe(400);
    const c = await call("POST", "/coach/discount-codes", coach, { code: "ramadan", kind: "percent", value: 20, maxUses: 1 });
    expect(c.statusCode).toBe(201);
    expect(c.json()).toMatchObject({ code: "RAMADAN", uses: 0 });
    expect((await call("POST", "/coach/discount-codes", coach, { code: "RAMADAN", kind: "amount", value: 50 })).statusCode).toBe(409);

    const q = await call("GET", `/coaches/${coach.id}/packages/${packageId}/quote?code=ramadan`, buyer);
    expect(q.json()).toEqual({ code: "RAMADAN", listPrice: 1000, discount: 200, price: 800 });
    expect((await call("GET", `/coaches/${coach.id}/packages/${packageId}/quote?code=NOPE`, buyer)).json().error.code).toBe("invalid_code");

    const o = (await call("POST", "/checkout", buyer, { kind: "coach_package", itemId: packageId, idempotencyKey: "code-order-001", code: "ramadan" })).json();
    expect(o.amount).toBe(800);
    expect((await pay(o.id)).statusCode).toBe(200);
    const codes = (await call("GET", "/coach/discount-codes", coach)).json().items;
    expect(codes[0].uses).toBe(1);
    // Used up.
    expect((await call("POST", "/checkout", stranger, { kind: "coach_package", itemId: packageId, idempotencyKey: "code-order-002", code: "RAMADAN" })).statusCode).toBe(400);
    expect((await call("POST", `/coach/discount-codes/${c.json().id}/end`, coach)).json().status).toBe("archived");
  });

  it("an amount code never takes the price below 10%", async () => {
    await call("POST", "/coach/discount-codes", coach, { code: "BIG", kind: "amount", value: 5000 });
    expect((await call("GET", `/coaches/${coach.id}/packages/${packageId}/quote?code=BIG`, buyer)).json()).toMatchObject({ discount: 900, price: 100 });
  });
});

describe("receipts and renewals", () => {
  it("each recorded payment gets the next receipt number and a public page", async () => {
    const p1 = (await call("POST", `/coach/clients/${sara.id}/payments`, coach, { amount: 1500, method: "instapay", days: 4 })).json();
    expect(p1.receiptNo).toBe(1);
    expect(p1.receiptUrl).toMatch(/\/cr\/[0-9a-f-]{36}\/[\w-]+$/);
    const page = await app.inject({ method: "GET", url: new URL(p1.receiptUrl).pathname });
    expect(page.statusCode).toBe(200);
    expect(page.body).toContain("Coach Mona");
    expect(page.body).toContain("إيصال رقم 1");
    expect((await app.inject({ method: "GET", url: new URL(p1.receiptUrl).pathname.replace(/\/[^/]+$/, "/forged") })).statusCode).toBe(404);
  });

  it("three days before the end, the client and coach are reminded once; the day after, the coach", async () => {
    // Sara's paid period ends today + 3.
    expect((await runCoachJobs(db, today)).reminded).toBe(1);
    expect((await runCoachJobs(db, today)).reminded).toBe(1);
    const s = (await notes(sara)).filter((n) => n.type === "coach.renewal_due");
    expect(s).toHaveLength(1);
    expect(s[0]!.body).toContain("mona@instapay");
    expect((await notes(coach)).filter((n) => n.type === "coach.client_renewal_due")).toHaveLength(1);
    await runCoachJobs(db, addDays(today, 4));
    expect((await notes(coach)).filter((n) => n.type === "coach.client_expired")).toHaveLength(1);
  });

  it("the coach sends a renewal reminder into the chat", async () => {
    const r = await call("POST", `/coach/clients/${sara.id}/remind-renewal`, coach, {});
    expect(r.statusCode).toBe(200);
    expect(r.json().body).toContain("mona@instapay");
    const conv = (await call("GET", "/conversations", sara)).json().items[0];
    expect(conv.lastMessage).toContain("mona@instapay");
    expect((await call("POST", `/coach/clients/${stranger.id}/remind-renewal`, coach, {})).statusCode).toBe(404);
  });
});
