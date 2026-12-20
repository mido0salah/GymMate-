import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { TestProvider } from "../src/payments/test-provider.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

// Comparing coaches, and the gym's share when a coach it recommends sells to one of its members.

let app: FastifyInstance;
let db: Db;
let karim: TestUser, salma: TestUser, owner: TestUser, admin: TestUser, mona: TestUser, outsider: TestUser;
let gymId: string, karimPkg: string;
const provider = new TestProvider("t".repeat(64));

const call = (method: "GET" | "POST" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const pay = (orderId: string) => app.inject({ method: "POST", url: `/api/v1/payments/test/checkout/${orderId}`, payload: { orderId, sig: provider.sign(orderId), outcome: "pay" } });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, payments: provider }));
  [karim, salma, owner, admin, mona, outsider] = (await Promise.all(["karim", "salma", "owner", "admin", "mona", "outsider"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [karim, salma, owner, admin, mona, outsider]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  for (const [c, name] of [[karim, "Coach Karim"], [salma, "Coach Salma"]] as const) {
    await call("PUT", "/api/v1/coach/profile", c, { displayName: name, bio: "Years of online coaching for busy people in Cairo and Giza.", specialties: ["fat_loss"], modes: ["online"], maxClients: 10 });
    await call("POST", "/api/v1/coach/profile/publish", c, { published: true });
  }
  karimPkg = (await call("POST", "/api/v1/coach/packages", karim, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price: 1000 })).json().id;
  await call("POST", "/api/v1/coach/packages", karim, { titleEn: "Quarter", titleAr: "٣ شهور", durationDays: 90, price: 2400 });
  await call("POST", "/api/v1/coach/packages", salma, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price: 1500 });
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  expect((await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" })).statusCode).toBe(200);
  await db.insertInto("gym_members").values({ gym_id: gymId, user_id: mona.id, full_name: "Mona", join_code: "MONA2345" }).execute();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("comparing coaches", () => {
  it("shows prices per month, spots left and keeps the member's order", async () => {
    const r = await call("GET", `/api/v1/coaches/compare?ids=${salma.id},${karim.id}`, mona);
    expect(r.statusCode).toBe(200);
    const [s, k] = r.json().items;
    expect(s).toMatchObject({ displayName: "Coach Salma", fromPrice: 1500, monthlyFrom: 1500, spotsLeft: 10, activeClients: 0, recommendedBy: null });
    expect(k).toMatchObject({ displayName: "Coach Karim", fromPrice: 1000, monthlyFrom: 800, packages: [{ price: 1000 }, { price: 2400 }] });
    expect((await call("GET", `/api/v1/coaches/compare?ids=${karim.id}`, mona)).statusCode).toBe(400);
    expect((await call("GET", `/api/v1/coaches/compare?ids=${karim.id},${owner.id}`, mona)).statusCode).toBe(404);
  });
});

describe("gyms recommending coaches", () => {
  it("only the gym's managers can recommend, and the coach is told", async () => {
    expect((await call("PUT", `/api/v1/gyms/${gymId}/coach-partners/${karim.id}`, mona, {})).statusCode).toBe(403);
    expect((await call("PUT", `/api/v1/gyms/${gymId}/coach-partners/${owner.id}`, owner, {})).statusCode).toBe(404);
    expect((await call("PUT", `/api/v1/gyms/${gymId}/coach-partners/${karim.id}`, owner, { note: "Our fat-loss pick" })).statusCode).toBe(204);
    const notes = (await call("GET", "/api/v1/me/notifications", karim)).json().items;
    expect(notes.some((n: { type: string }) => n.type === "coach.gym_partner")).toBe(true);
    expect((await call("GET", "/api/v1/coach/gym-partners", karim)).json().items).toMatchObject([{ gymId, gymName: "Iron Temple", note: "Our fat-loss pick", clients: 0 }]);
  });

  it("members of the gym see the recommendation; others don't", async () => {
    expect((await call("GET", "/api/v1/me/recommended-coaches", mona)).json().items).toMatchObject([{ gymName: "Iron Temple", note: "Our fat-loss pick", fromPrice: 1000, coach: { userId: karim.id } }]);
    expect((await call("GET", "/api/v1/me/recommended-coaches", outsider)).json().items).toEqual([]);
    const cmp = (await call("GET", `/api/v1/coaches/compare?ids=${karim.id},${salma.id}`, mona)).json().items;
    expect(cmp[0].recommendedBy).toBe("Iron Temple");
    expect((await call("GET", `/api/v1/coaches/compare?ids=${karim.id},${salma.id}`, outsider)).json().items[0].recommendedBy).toBeNull();
  });

  it("a member's purchase gives the gym its share from GymMate's commission; the coach gets the same", async () => {
    const o = (await call("POST", "/api/v1/checkout", mona, { kind: "coach_package", itemId: karimPkg, idempotencyKey: "mona-karim-001" })).json();
    expect((await pay(o.id)).json().status).toBe("paid");
    const row = await db.selectFrom("orders").selectAll().where("id", "=", o.id).executeTakeFirstOrThrow();
    // 15% commission = 150: the gym gets 5% of the price (50), GymMate keeps 100, the coach 850 as always.
    expect({ payee: Number(row.payee_amount), commission: Number(row.commission_amount), partner: Number(row.partner_amount), gym: row.partner_gym_id })
      .toEqual({ payee: 850, commission: 100, partner: 50, gym: gymId });
    const gymLedger = await db.selectFrom("ledger_entries").select(["kind", "amount"]).where("account_type", "=", "gym").where("account_id", "=", gymId).execute();
    expect(gymLedger.map((l) => [l.kind, Number(l.amount)])).toEqual([["commission", 50]]);
    // Someone who isn't a member of the gym: no share.
    const o2 = (await call("POST", "/api/v1/checkout", outsider, { kind: "coach_package", itemId: karimPkg, idempotencyKey: "outsider-k-001" })).json();
    const row2 = await db.selectFrom("orders").selectAll().where("id", "=", o2.id).executeTakeFirstOrThrow();
    expect([Number(row2.commission_amount), Number(row2.partner_amount), row2.partner_gym_id]).toEqual([150, 0, null]);

    const list = (await call("GET", `/api/v1/gyms/${gymId}/coach-partners`, owner)).json();
    expect(list).toMatchObject({ sharePercent: 5, verified: true, items: [{ coach: { userId: karim.id }, membersReferred: 1, earned: 50, fromPrice: 1000 }] });
    expect((await call("GET", "/api/v1/coach/gym-partners", karim)).json().items[0].clients).toBe(1);
  });

  it("the coach can opt out, and the gym can't add them back", async () => {
    expect((await call("POST", `/api/v1/coach/gym-partners/${gymId}/leave`, karim)).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/me/recommended-coaches", mona)).json().items).toEqual([]);
    expect((await call("PUT", `/api/v1/gyms/${gymId}/coach-partners/${karim.id}`, owner, {})).statusCode).toBe(409);
    // Without a recommendation the gym gets nothing.
    const o = (await call("POST", "/api/v1/checkout", mona, { kind: "coach_package", itemId: karimPkg, idempotencyKey: "mona-karim-002" })).json();
    const row = await db.selectFrom("orders").selectAll().where("id", "=", o.id).executeTakeFirstOrThrow();
    expect(row.partner_gym_id).toBeNull();
    // The gym can recommend and stop recommending another coach.
    expect((await call("PUT", `/api/v1/gyms/${gymId}/coach-partners/${salma.id}`, owner, {})).statusCode).toBe(204);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/coach-partners/${salma.id}`, owner)).statusCode).toBe(204);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/coach-partners/${salma.id}`, owner)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/gyms/${gymId}/coach-partners`, owner)).json().items).toEqual([]);
  });
});
