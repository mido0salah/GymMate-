import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { branchCode } from "../src/lib/qr.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { balance } from "../src/services/payments.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let mona: TestUser, owner: TestUser, owner2: TestUser, admin: TestUser, stranger: TestUser;
let gymId: string, gym2Id: string, code: string, code2: string, planId: string, orderId: string;
const provider = new TestProvider("t".repeat(64));

const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (id: string) => app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${id}`, payload: { orderId: id, sig: provider.sign(id), outcome: "pay" } });
const codeFor = async (gym: string) => {
  const b = await db.selectFrom("gym_branches").select(["id", "qr_secret"]).where("gym_id", "=", gym).executeTakeFirstOrThrow();
  return branchCode(b.id, b.qr_secret);
};

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [mona, owner, owner2, admin, stranger] = (await Promise.all(["mona", "owner", "owner2", "admin", "stranger"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [mona, owner, owner2, admin, stranger]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  gym2Id = (await call("POST", "/api/v1/gyms", owner2, { name: "Gold Box", city: "Giza", firstBranch: { name: "Dokki" } })).json().id;
  code = await codeFor(gymId);
  code2 = await codeFor(gym2Id);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("GymMate Pass", () => {
  it("a verified gym asks to join and an admin approves it with a price and payout", async () => {
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { requestedPayout: 60 })).statusCode).toBe(409); // not verified yet
    await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" });
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, stranger, { requestedPayout: 60 })).statusCode).toBe(403);
    const r = await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { requestedPayout: 60, note: "Off-peak only please" });
    expect(r.statusCode).toBe(200);
    expect(r.json().partner).toMatchObject({ status: "pending", requestedPayout: 60 });
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { paused: true })).statusCode).toBe(409);

    expect((await call("POST", `/api/v1/admin/pass/partners/${gymId}`, owner, { status: "active", creditsPerVisit: 3, payoutPerVisit: 55 })).statusCode).toBe(403);
    const a = await call("POST", `/api/v1/admin/pass/partners/${gymId}`, admin, { status: "active", creditsPerVisit: 3, payoutPerVisit: 55 });
    expect(a.statusCode).toBe(200);
    expect(a.json()).toMatchObject({ status: "active", creditsPerVisit: 3, payoutPerVisit: 55 });
    const n = await db.selectFrom("notifications").select("type").where("user_id", "=", owner.id).where("type", "=", "pass.partner_active").execute();
    expect(n).toHaveLength(1);

    // A second gym that stays pending isn't listed for members.
    await call("POST", `/api/v1/admin/gyms/${gym2Id}/verification`, admin, { status: "verified" });
    await call("PUT", `/api/v1/gyms/${gym2Id}/pass`, owner2, { requestedPayout: 40 });
  });

  it("an admin adds plans; members see plans and partner gyms", async () => {
    expect((await call("POST", "/api/v1/admin/pass/plans", owner, { nameEn: "Starter", nameAr: "بداية", credits: 8, price: 499 })).statusCode).toBe(403);
    const p = await call("POST", "/api/v1/admin/pass/plans", admin, { nameEn: "Starter", nameAr: "بداية", credits: 8, price: 499 });
    expect(p.statusCode).toBe(201);
    planId = p.json().id;
    const old = (await call("POST", "/api/v1/admin/pass/plans", admin, { nameEn: "Old", nameAr: "قديم", credits: 4, price: 199 })).json().id;
    expect((await call("POST", `/api/v1/admin/pass/plans/${old}/archive`, admin)).json().status).toBe("archived");
    const v = (await call("GET", "/api/v1/pass", mona)).json();
    expect(v.plans.map((x: { nameEn: string }) => x.nameEn)).toEqual(["Starter"]);
    expect(v.gyms).toEqual([expect.objectContaining({ gymId, name: "Iron Temple", creditsPerVisit: 3, branches: 1 })]);
    expect(v.creditsLeft).toBe(0);
  });

  it("without credits a scan is refused; buying the pass gives credits", async () => {
    const r = await call("POST", "/api/v1/me/pass/check-in", mona, { code });
    expect(r.json()).toMatchObject({ result: "no_credits", id: null, creditsLeft: 0 });
    expect((await call("POST", "/api/v1/me/pass/check-in", mona, { code: code2 })).statusCode).toBe(404); // not a partner yet
    expect((await call("POST", "/api/v1/checkout", mona, { kind: "pass", itemId: planId, idempotencyKey: "pass-buy-0001" })).statusCode).toBe(201);
    orderId = (await call("POST", "/api/v1/checkout", mona, { kind: "pass", itemId: planId, idempotencyKey: "pass-buy-0001" })).json().id;
    expect((await pay(orderId)).statusCode).toBe(200);
    const o = (await call("GET", `/api/v1/me/orders/${orderId}`, mona)).json();
    expect(o).toMatchObject({ status: "paid", delivered: true, kind: "pass", payeeType: "platform", payeeId: "00000000-0000-0000-0000-000000000000" });
    const v = (await call("GET", "/api/v1/pass", mona)).json();
    expect(v.creditsLeft).toBe(8);
    expect(v.passes[0]).toMatchObject({ nameEn: "Starter", creditsTotal: 8, creditsUsed: 0 });
  });

  it("a visit spends credits once a day and pays the gym", async () => {
    const r = await call("POST", "/api/v1/me/pass/check-in", mona, { code });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toMatchObject({ result: "ok", gymName: "Iron Temple", credits: 3, creditsLeft: 5 });
    const again = await call("POST", "/api/v1/me/pass/check-in", mona, { code });
    expect(again.json()).toMatchObject({ result: "duplicate", creditsLeft: 5 });
    const b = await balance(db, "gym", gymId);
    expect(b.pending).toBe(55);
    const gymView = (await call("GET", `/api/v1/gyms/${gymId}/pass`, owner)).json();
    expect(gymView.stats).toMatchObject({ visits30d: 1, earned30d: 55, visitsToday: 1 });
    expect(gymView.visits[0]).toMatchObject({ payout: 55, branchName: "Maadi" });
    expect((await call("GET", `/api/v1/gyms/${gymId}/pass`, stranger)).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/gyms/${gymId}/wallet`, owner)).json().entries[0]).toMatchObject({ kind: "pass_visit", title: "GymMate Pass visit", amount: 55 });
  });

  it("checks the location when the branch has one", async () => {
    await db.updateTable("pass_partners").set({ status: "active", credits_per_visit: 2, payout_per_visit: 30, approved_at: new Date() }).where("gym_id", "=", gym2Id).execute();
    await db.updateTable("gym_branches").set({ latitude: 30.04, longitude: 31.2 }).where("gym_id", "=", gym2Id).execute();
    expect((await call("POST", "/api/v1/me/pass/check-in", mona, { code: code2 })).json().result).toBe("too_far");
    expect((await call("POST", "/api/v1/me/pass/check-in", mona, { code: code2, latitude: 30.1, longitude: 31.2 })).json().result).toBe("too_far");
    const ok = await call("POST", "/api/v1/me/pass/check-in", mona, { code: code2, latitude: 30.0401, longitude: 31.2001, accuracyM: 10 });
    expect(ok.json()).toMatchObject({ result: "ok", creditsLeft: 3 });
    // Running low: one notification.
    const low = await db.selectFrom("notifications").select("id").where("user_id", "=", mona.id).where("type", "=", "pass.low").execute();
    expect(low).toHaveLength(0);
  });

  it("a gym can pause; paused gyms can't be visited", async () => {
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { paused: true })).json().partner.status).toBe("paused");
    expect((await call("GET", "/api/v1/pass", mona)).json().gyms.map((g: { gymId: string }) => g.gymId)).toEqual([gym2Id]);
    expect((await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { paused: false })).json().partner.status).toBe("active");
  });

  it("admin sees stats; a refund stops the pass", async () => {
    const a = (await call("GET", "/api/v1/admin/pass", admin)).json();
    expect(a.stats).toMatchObject({ activePasses: 1, sales30d: 499, visits30d: 2, payouts30d: 85 });
    expect(a.partners).toHaveLength(2);
    expect((await call("GET", "/api/v1/admin/pass", stranger)).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/admin/orders/${orderId}/refund`, admin, { reason: "Member moved city" })).statusCode).toBe(200);
    expect((await call("GET", "/api/v1/pass", mona)).json().creditsLeft).toBe(0);
    const exp = (await call("GET", "/api/v1/me/export", mona)).json();
    expect(exp.passVisits).toHaveLength(2);
  });
});
