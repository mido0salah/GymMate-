import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { branchCode } from "../src/lib/qr.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { cairoTime, withinHours } from "../src/services/pass.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let admin: TestUser, owner: TestUser, a: TestUser, b: TestUser, stranger: TestUser;
let gymId: string, code: string;
const provider = new TestProvider("t".repeat(64));
const today = localDate();

const call = (method: "GET" | "POST" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const scan = (u: TestUser) => call("POST", "/api/v1/me/pass/check-in", u, { code });
const rules = (r: { accessFrom: string | null; accessTo: string | null; dailyCapacity: number | null }) => call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { rules: r });
const shift = (hours: number) => cairoTime(new Date(Date.now() + hours * 3600_000));
const buy = async (u: TestUser, planId: string, key: string) => {
  const id = (await call("POST", "/api/v1/checkout", u, { kind: "pass", itemId: planId, idempotencyKey: key })).json().id;
  await app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${id}`, payload: { orderId: id, sig: provider.sign(id), outcome: "pay" } });
};

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [admin, owner, a, b, stranger] = (await Promise.all(["admin", "owner", "a", "b", "stranger"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [admin, owner, a, b, stranger]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" });
  await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { requestedPayout: 50 });
  await call("POST", `/api/v1/admin/pass/partners/${gymId}`, admin, { status: "active", creditsPerVisit: 1, payoutPerVisit: 50 });
  const br = await db.selectFrom("gym_branches").select(["id", "qr_secret"]).where("gym_id", "=", gymId).executeTakeFirstOrThrow();
  code = branchCode(br.id, br.qr_secret);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("hours", () => {
  it("handles same-day and past-midnight windows", () => {
    expect(withinHours("10:00", "09:00", "17:00")).toBe(true);
    expect(withinHours("17:00", "09:00", "17:00")).toBe(false);
    expect(withinHours("23:30", "22:00", "02:00")).toBe(true);
    expect(withinHours("01:59", "22:00", "02:00")).toBe(true);
    expect(withinHours("12:00", "22:00", "02:00")).toBe(false);
  });
});

describe("GymMate Pass rules", () => {
  it("admins can sell a day pass", async () => {
    const r = await call("POST", "/api/v1/admin/pass/plans", admin, { nameEn: "Day pass", nameAr: "باس يوم", credits: 1, durationDays: 1, price: 40 });
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ durationDays: 1, price: 40 });
    await buy(a, r.json().id, "day-pass-a-01");
    await buy(b, r.json().id, "day-pass-b-01");
    expect((await call("GET", "/api/v1/pass", a)).json().passes[0]).toMatchObject({ startsOn: today, endsOn: today, creditsTotal: 1 });
  });

  it("only the gym sets its rules, and only once approved", async () => {
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, stranger, { rules: { accessFrom: null, accessTo: null, dailyCapacity: 5 } })).statusCode).toBe(403);
    expect((await rules({ accessFrom: "10:00", accessTo: null, dailyCapacity: null })).statusCode).toBe(400);
    expect((await rules({ accessFrom: "10:00", accessTo: "10:00", dailyCapacity: null })).statusCode).toBe(400);
    expect((await rules({ accessFrom: "25:00", accessTo: "10:00", dailyCapacity: null })).statusCode).toBe(400);
    const r = await rules({ accessFrom: "10:00", accessTo: "16:00", dailyCapacity: 20 });
    expect(r.json().partner).toMatchObject({ accessFrom: "10:00", accessTo: "16:00", dailyCapacity: 20, status: "active" }); // no new review
  });

  it("outside the hours a scan is refused and costs nothing", async () => {
    await rules({ accessFrom: shift(2), accessTo: shift(3), dailyCapacity: null });
    expect((await scan(a)).json()).toMatchObject({ result: "outside_hours", id: null, creditsLeft: 1 });
    const g = (await call("GET", "/api/v1/pass", a)).json().gyms[0];
    expect(g).toMatchObject({ accessFrom: shift(2), accessTo: shift(3), closedToday: false, spotsLeftToday: null });
  });

  it("a closed date refuses scans until it's opened again", async () => {
    await rules({ accessFrom: null, accessTo: null, dailyCapacity: null });
    expect((await call("POST", `/api/v1/gyms/${gymId}/pass/blackouts`, owner, { date: addDays(today, -1) })).statusCode).toBe(400);
    const r = await call("POST", `/api/v1/gyms/${gymId}/pass/blackouts`, owner, { date: today, reason: "Eid" });
    expect(r.json().blackouts).toEqual([{ date: today, reason: "Eid" }]);
    expect((await scan(a)).json()).toMatchObject({ result: "closed_today", creditsLeft: 1 });
    expect((await call("GET", "/api/v1/pass", a)).json().gyms[0].closedToday).toBe(true);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/pass/blackouts/${today}`, owner)).json().blackouts).toEqual([]);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/pass/blackouts/${today}`, owner)).statusCode).toBe(404);
  });

  it("a full day turns away the next member, but a same-day rescan stays free", async () => {
    await rules({ accessFrom: null, accessTo: null, dailyCapacity: 1 });
    expect((await scan(a)).json()).toMatchObject({ result: "ok", creditsLeft: 0 });
    expect((await call("GET", "/api/v1/pass", b)).json().gyms[0].spotsLeftToday).toBe(0);
    expect((await scan(b)).json()).toMatchObject({ result: "full", creditsLeft: 1 });
    expect((await scan(a)).json()).toMatchObject({ result: "duplicate" });
    // Closing later doesn't undo today's visit either.
    await rules({ accessFrom: shift(2), accessTo: shift(3), dailyCapacity: 1 });
    expect((await scan(a)).json().result).toBe("duplicate");
    const audits = await db.selectFrom("audit_logs").select("action").where("action", "like", "pass.%").execute();
    expect(audits.map((x) => x.action)).toEqual(expect.arrayContaining(["pass.rules", "pass.blackout_add", "pass.blackout_remove"]));
  });
});
