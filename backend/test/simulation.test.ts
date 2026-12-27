import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { simulate, type SimulationInput } from "../src/services/simulation.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let admin: TestUser, owner: TestUser, member: TestUser;

const base: SimulationInput = {
  gyms: 10, membersPerGym: 300, activationRate: 0.5, saasPricePerGym: 1000,
  premiumConversion: 0.1, premiumPrice: 100,
  coachingConversion: 0.02, avgCoachingValue: 1000, coachCommission: 0.15, coachGymShare: 0.05, coachReferredShare: 0.5,
  marketplaceBuyerRate: 0.1, avgOrderValue: 500, shopCommission: 0.1, pickupShare: 0.04, pickupRate: 0.5,
  passSubscribers: 100, passPrice: 400, passVisitsPerSubscriber: 4, passPayoutPerVisit: 50,
  aiCostPerActiveMember: 2, paymentFeeRate: 0.025, supportCostPerGym: 200, infraCostMonthly: 5000,
};

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [admin, owner, member] = (await Promise.all(["admin", "owner", "member"].map(newUser))) as [TestUser, TestUser, TestUser];
  for (const u of [admin, owner, member]) await app.inject({ method: "GET", url: "/api/v1/me", headers: u.auth });
  await grantPlatformRole(db, admin.id, "super_admin");
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("simulate", () => {
  it("splits GMV from GymMate revenue and pays partners out of the commission", () => {
    const r = simulate(base);
    expect(r.activeMembers).toBe(1500);
    expect(r.revenueBySource).toEqual({
      saas: 10_000, premium: 15_000,
      coaching: 30_000 * 0.15 - 30_000 * 0.5 * 0.05, // 3,750
      marketplace: 75_000 * 0.1 - 75_000 * 0.5 * 0.04, // 6,000
      pass: 40_000 - 100 * 4 * 50, // 20,000
    });
    expect(r.gmv).toBe(10_000 + 15_000 + 30_000 + 75_000 + 40_000);
    expect(r.revenue).toBe(54_750);
    expect(r.costs).toEqual({ paymentFees: (15_000 + 30_000 + 75_000 + 40_000) * 0.025, ai: 3000, support: 2000, infrastructure: 5000 });
    expect(r.grossProfit).toBe(54_750 - 4000 - 3000 - 5000);
    expect(r.contribution).toBe(42_750 - 2000);
    expect(r.contributionMarginPct).toBe(74.4);
    expect(r.partners).toMatchObject({ coachReferrals: 750, pickups: 1500, passVisits: 20_000, gymsTotal: 22_250, perGym: 2225, coachesNet: 25_500, merchantsNet: 67_500 });
    expect(r.annualRevenue).toBe(54_750 * 12);
  });

  it("caps a gym's share at GymMate's commission and handles an empty network", () => {
    const r = simulate({ ...base, coachGymShare: 0.3, coachReferredShare: 1 });
    expect(r.revenueBySource.coaching).toBe(0);
    const empty = simulate({ ...base, gyms: 0, passSubscribers: 0, infraCostMonthly: 0 });
    expect(empty).toMatchObject({ activeMembers: 0, revenue: 0, grossMarginPct: null, revenuePerActiveMember: 0, partners: expect.objectContaining({ perGym: 0 }) });
  });
});

describe("simulation API", () => {
  it("only platform admins can use it", async () => {
    expect((await app.inject({ method: "GET", url: "/api/v1/admin/simulation", headers: owner.auth })).statusCode).toBe(403);
    expect((await app.inject({ method: "POST", url: "/api/v1/admin/simulation/run", headers: owner.auth, payload: base })).statusCode).toBe(403);
  });

  it("starts from the real platform and leaves unknown costs at zero", async () => {
    const gymId = (await app.inject({ method: "POST", url: "/api/v1/gyms", headers: owner.auth, payload: { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } } })).json().id;
    await db.insertInto("gym_members").values([
      { gym_id: gymId, full_name: "With app", user_id: member.id, join_code: "SIMABCD2" },
      { gym_id: gymId, full_name: "Desk only", join_code: "SIMABCD3" },
    ]).execute();
    const r = (await app.inject({ method: "GET", url: "/api/v1/admin/simulation", headers: admin.auth })).json();
    expect(r.defaults).toMatchObject({ gyms: 1, membersPerGym: 2, activationRate: 0.5, coachCommission: 0.15, shopCommission: 0.1, pickupShare: 0.04, coachGymShare: 0.05 });
    expect(r.defaults).toMatchObject({ aiCostPerActiveMember: 0, paymentFeeRate: 0, supportCostPerGym: 0, infraCostMonthly: 0, premiumPrice: 0 });
    expect(r.last30Days).toMatchObject({ activeGyms: 1, activeMembers: 2, membersWithApp: 1 });
    expect(r.result).toMatchObject({ activeMembers: 1, revenue: 0 });
  });

  it("runs, saves and deletes scenarios", async () => {
    expect((await app.inject({ method: "POST", url: "/api/v1/admin/simulation/run", headers: admin.auth, payload: { ...base, activationRate: 2 } })).statusCode).toBe(400);
    const run = await app.inject({ method: "POST", url: "/api/v1/admin/simulation/run", headers: admin.auth, payload: base });
    expect(run.json().revenue).toBe(54_750);
    const s = await app.inject({ method: "POST", url: "/api/v1/admin/simulation/scenarios", headers: admin.auth, payload: { name: "Pilot: 10 gyms", inputs: base } });
    expect(s.statusCode).toBe(201);
    const list = (await app.inject({ method: "GET", url: "/api/v1/admin/simulation", headers: admin.auth })).json().scenarios;
    expect(list).toEqual([expect.objectContaining({ name: "Pilot: 10 gyms", inputs: base })]);
    expect((await app.inject({ method: "DELETE", url: `/api/v1/admin/simulation/scenarios/${s.json().id}`, headers: admin.auth })).statusCode).toBe(204);
    expect((await app.inject({ method: "DELETE", url: `/api/v1/admin/simulation/scenarios/${s.json().id}`, headers: admin.auth })).statusCode).toBe(404);
  });
});
