import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { branchCode } from "../src/lib/qr.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { runCorporateJobs } from "../src/services/corporate.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let admin: TestUser, owner: TestUser, hr: TestUser, ali: TestUser, hoda: TestUser, outsider: TestUser;
let gymId: string, code: string, planId: string, companyId: string, contractId: string, challengeId: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const challenge = (metric: string) => ({ title: "Move more in January", metric, goal: 8, prize: "Gift card", startsOn: today, endsOn: addDays(today, 30) });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [admin, owner, hr, ali, hoda, outsider] = (await Promise.all(["admin", "owner", "hr", "ali", "hoda", "outsider"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [admin, owner, hr, ali, hoda, outsider]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" });
  await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { requestedPayout: 50 });
  await call("POST", `/api/v1/admin/pass/partners/${gymId}`, admin, { status: "active", creditsPerVisit: 2, payoutPerVisit: 50 });
  const b = await db.selectFrom("gym_branches").select(["id", "qr_secret"]).where("gym_id", "=", gymId).executeTakeFirstOrThrow();
  code = branchCode(b.id, b.qr_secret);
  planId = (await call("POST", "/api/v1/admin/pass/plans", admin, { nameEn: "Corporate", nameAr: "شركات", credits: 8, price: 400 })).json().id;
  companyId = (await call("POST", "/api/v1/admin/corporate", admin, { name: "Nile Bank" })).json().id;
  await call("POST", `/api/v1/admin/corporate/${companyId}/managers`, admin, { email: hr.email });
  contractId = (await call("POST", `/api/v1/admin/corporate/${companyId}/contracts`, admin, { passPlanId: planId, seats: 5, pricePerSeat: 300, startsOn: today, endsOn: addDays(today, 20) })).json().id;
  await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: [{ fullName: "Ali", email: ali.email }, { fullName: "Hoda", email: hoda.email }] });
  for (const u of [ali, hoda]) {
    const inv = (await call("GET", "/api/v1/me/corporate", u)).json().invitations[0].id;
    await call("POST", `/api/v1/me/corporate/invitations/${inv}`, u, { accept: true });
  }
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("company challenges", () => {
  it("a manager sponsors a challenge and active employees are told", async () => {
    expect((await call("POST", `/api/v1/corporate/${companyId}/challenges`, outsider, challenge("pass_visits"))).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/corporate/${companyId}/challenges`, hr, challenge("check_ins"))).statusCode).toBe(400);
    const r = await call("POST", `/api/v1/corporate/${companyId}/challenges`, hr, challenge("pass_visits"));
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ ownerKind: "corporate", ownerName: "Nile Bank", corporateId: companyId, reached: 2, participants: 0, phase: "live" });
    challengeId = r.json().id;
    const n = await db.selectFrom("notifications").select("type").where("user_id", "=", ali.id).where("type", "=", "challenge.new").execute();
    expect(n).toHaveLength(1);
    expect((await call("GET", `/api/v1/corporate/${companyId}/challenges`, hr)).json().items).toHaveLength(1);
    // Gyms can't count pass visits.
    expect((await call("POST", `/api/v1/gyms/${gymId}/challenges`, owner, challenge("pass_visits"))).statusCode).toBe(400);
  });

  it("only employees see and join it; the board counts pass visits of those who joined", async () => {
    expect((await call("GET", "/api/v1/me/challenges", ali)).json().items.map((c: { id: string }) => c.id)).toEqual([challengeId]);
    expect((await call("GET", "/api/v1/me/challenges", outsider)).json().items).toEqual([]);
    expect((await call("GET", `/api/v1/challenges/${challengeId}`, outsider)).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/me/challenges/${challengeId}/join`, outsider)).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/me/challenges/${challengeId}/join`, ali)).statusCode).toBe(200);
    expect((await call("POST", "/api/v1/me/pass/check-in", ali, { code })).json().result).toBe("ok");
    expect((await call("POST", "/api/v1/me/pass/check-in", hoda, { code })).json().result).toBe("ok"); // Hoda didn't join
    const board = (await call("GET", `/api/v1/challenges/${challengeId}`, hr)).json();
    expect(board.participants).toBe(1);
    expect(board.top).toEqual([expect.objectContaining({ name: expect.any(String), score: 1, rank: 1 })]);
    expect((await call("GET", `/api/v1/challenges/${challengeId}`, ali)).json()).toMatchObject({ joined: true, myScore: 1, myRank: 1 });
  });

  it("the manager can cancel it", async () => {
    expect((await call("POST", `/api/v1/corporate/${companyId}/challenges/${challengeId}/cancel`, outsider)).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/corporate/${companyId}/challenges/${challengeId}/cancel`, hr)).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/me/challenges", hoda)).json().items).toEqual([]);
  });
});

describe("contract renewal reminders", () => {
  const ending = async (u: TestUser) => (await db.selectFrom("notifications").select("type").where("user_id", "=", u.id).where("type", "=", "corporate.contract_ending").execute()).length;

  it("managers and billing admins hear 30 and 7 days before the end, once each", async () => {
    expect((await runCorporateJobs(db, addDays(today, -15))).reminded).toBe(0); // more than 30 days out
    expect((await runCorporateJobs(db, today)).reminded).toBe(2); // 20 days left: hr and the admin
    expect((await runCorporateJobs(db, addDays(today, 1))).reminded).toBe(0);
    expect((await runCorporateJobs(db, addDays(today, 15))).reminded).toBe(2); // 5 days left
    expect(await ending(hr)).toBe(2);
    expect(await ending(admin)).toBe(2);
    expect(await ending(ali)).toBe(0);
  });

  it("a renewal that follows the contract stops the reminders", async () => {
    await db.deleteFrom("notifications").where("type", "=", "corporate.contract_ending").execute();
    await call("POST", `/api/v1/admin/corporate/${companyId}/contracts`, admin, { passPlanId: planId, seats: 5, pricePerSeat: 300, startsOn: addDays(today, 21), endsOn: addDays(today, 400) });
    expect((await runCorporateJobs(db, addDays(today, 15))).reminded).toBe(0);
    expect(contractId).toBeDefined();
  });
});
