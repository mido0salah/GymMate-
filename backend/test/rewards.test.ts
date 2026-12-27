import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { newUser, setup, type TestUser } from "./helpers.js";

// Points for visits and for bringing a friend, spent as a discount at renewal.

let app: FastifyInstance;
let db: Db;
let owner: TestUser, hany: TestUser, sara: TestUser;
let gymId: string, branchId: string, monthly: string, hanyId: string, saraId: string, code: string;

const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (p: string) => `/api/v1/gyms/${gymId}${p}`;
const settings = { enabled: true, pointsPerVisit: 10, referrerPoints: 300, friendPoints: 100, pointValue: 0.5, maxRedeemPct: 20, minRedeem: 50 };

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, hany, sara] = (await Promise.all(["owner", "hany", "sara"].map(newUser))) as [TestUser, TestUser, TestUser];
  for (const u of [owner, hany, sara]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  branchId = (await call("GET", g("/branches"), owner)).json().items[0].id;
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
  const h = (await call("POST", g("/members"), owner, { fullName: "Hany Ramzy", phone: "+201001112223", membership: { planId: monthly, amountPaid: 600 } })).json();
  hanyId = h.id;
  await db.updateTable("gym_members").set({ user_id: hany.id }).where("id", "=", hanyId).execute();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("rewards", () => {
  it("are off until the gym turns them on; only managers can", async () => {
    const me = (await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, hany)).json();
    expect(me).toMatchObject({ enabled: false, balance: 0, code: null });
    expect((await call("PUT", g("/rewards"), hany, settings)).statusCode).toBe(403);
    expect((await call("PUT", g("/rewards"), owner, settings)).statusCode).toBe(204);
    expect((await call("GET", g("/rewards"), owner)).json()).toMatchObject({ ...settings, last30d: { pointsEarned: 0 } });
  });

  it("a visit earns points once a day", async () => {
    const { token } = (await call("GET", `/api/v1/me/gyms/${hanyId}/qr`, hany)).json();
    expect((await call("POST", g("/check-ins"), owner, { branchId, code: token })).json().result).toBe("ok");
    await db.transaction().execute(async (tx) => {
      await sql`select set_config('gymmate.purge', 'on', true)`.execute(tx);
      await tx.updateTable("check_ins").set({ created_at: new Date(Date.now() - 3 * 3600_000) }).where("member_id", "=", hanyId).execute();
    });
    // A second visit the same day counts as a visit but earns nothing more.
    expect((await call("POST", g("/check-ins"), owner, { branchId, code: token })).json().result).toBe("ok");
    const me = (await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, hany)).json();
    expect(me).toMatchObject({ enabled: true, balance: 10, worth: 5, rules: { pointsPerVisit: 10 } });
    expect(me.code).toMatch(/^[A-Z2-9]{6}$/);
    code = me.code;
    expect((await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, hany)).json().code).toBe(code);
    expect((await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, sara)).statusCode).toBe(404);
  });

  it("a friend with the code: both earn when the friend first pays", async () => {
    expect((await call("POST", g("/members"), owner, { fullName: "Bad Code", referralCode: "ZZZZZZ" })).statusCode).toBe(409);
    const s = await call("POST", g("/members"), owner, { fullName: "Sara Adel", phone: "+201005556667", referralCode: code.toLowerCase() });
    expect(s.statusCode).toBe(201);
    saraId = s.json().id;
    await db.updateTable("gym_members").set({ user_id: sara.id }).where("id", "=", saraId).execute();
    expect((await call("GET", g(`/members/${saraId}/points`), owner)).json()).toMatchObject({ balance: 0, referredBy: "Hany Ramzy" });
    expect((await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, hany)).json().friends).toEqual({ joined: 0, waiting: 1 });
    // Can't be referred twice, and an existing paying member can't be referred.
    expect((await call("POST", g(`/members/${saraId}/referrer`), owner, { code })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${hanyId}/referrer`), owner, { code })).statusCode).toBe(409);

    expect((await call("POST", g(`/members/${saraId}/memberships`), owner, { planId: monthly, amountPaid: 600 })).statusCode).toBe(201);
    const h = (await call("GET", `/api/v1/me/gyms/${hanyId}/rewards`, hany)).json();
    expect(h).toMatchObject({ balance: 310, friends: { joined: 1, waiting: 0 } });
    expect((await call("GET", `/api/v1/me/gyms/${saraId}/rewards`, sara)).json().balance).toBe(100);
    const notes = (await call("GET", "/api/v1/me/notifications", hany)).json().items;
    expect(notes.some((n: { type: string }) => n.type === "gym.referral_rewarded")).toBe(true);
  });

  it("points come off a renewal, capped at the gym's share of the price", async () => {
    // 310 points × 0.5 = 155, but at most 20% of 600 = 120, i.e. 240 points.
    expect((await call("POST", g(`/members/${hanyId}/memberships`), owner, { planId: monthly, amountPaid: 600, redeemPoints: 310 })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${hanyId}/memberships`), owner, { planId: monthly, amountPaid: 480, redeemPoints: 400 })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${hanyId}/memberships`), owner, { planId: monthly, amountPaid: 480, redeemPoints: 20 })).statusCode).toBe(409);
    const r = await call("POST", g(`/members/${hanyId}/memberships`), owner, { planId: monthly, amountPaid: 480, redeemPoints: 310 });
    expect(r.statusCode).toBe(201);
    expect(Number(r.json().price)).toBe(480);
    const p = (await call("GET", g(`/members/${hanyId}/points`), owner)).json();
    expect(p.balance).toBe(70);
    expect(p.history[0]).toMatchObject({ kind: "redeem", points: -240 });
    expect((await call("GET", g("/rewards"), owner)).json().last30d).toMatchObject({ pointsSpent: 240, discountGiven: 120, referralsJoined: 1 });
  });

  it("managers adjust points with a reason, never below zero", async () => {
    expect((await call("POST", g(`/members/${hanyId}/points/adjust`), owner, { points: -100, note: "Mistake" })).statusCode).toBe(409);
    expect((await call("POST", g(`/members/${hanyId}/points/adjust`), owner, { points: 50, note: "Birthday gift" })).json().balance).toBe(120);
    expect((await call("POST", g(`/members/${hanyId}/points/adjust`), hany, { points: 50, note: "Free points" })).statusCode).toBe(403);
  });
});
