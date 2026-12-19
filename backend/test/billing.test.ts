import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { tierFor } from "../src/routes/gym-billing.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, admin: TestUser;
let gymId: string;
const today = localDate();
const month = today.slice(0, 7);
const tiersMade: string[] = [];
// Sizes no other tier uses, so reruns against the same database don't clash.
const size = 900_000 + Math.floor(Math.random() * 50_000);

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, admin] = (await Promise.all(["owner", "desk", "admin"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser];
  for (const u of [owner, desk, admin]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Billing Gym", city: "Giza", firstBranch: { name: "Haram" } })).json().id;
  const branch = (await call("GET", g("/branches"), owner)).json().items[0].id;
  await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branch });
  const plan = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 400 })).json().id;
  for (const name of ["A1", "A2", "A3"]) await call("POST", g("/members"), desk, { fullName: name, membership: { planId: plan, amountPaid: 400 } });
  await call("POST", g("/members"), desk, { fullName: "No plan" });
});
afterAll(async () => {
  for (const id of tiersMade) await db.updateTable("billing_tiers").set({ status: "archived" }).where("id", "=", id).execute();
  await app.close();
  await db.destroy();
});

describe("tier picking", () => {
  it("takes the smallest tier that fits, and the open-ended one above all", () => {
    const tiers = [{ max_active_members: 100 }, { max_active_members: 300 }, { max_active_members: null }];
    expect(tierFor(tiers, 0)).toBe(tiers[0]);
    expect(tierFor(tiers, 100)).toBe(tiers[0]);
    expect(tierFor(tiers, 101)).toBe(tiers[1]);
    expect(tierFor(tiers, 5000)).toBe(tiers[2]);
    expect(tierFor([], 5)).toBeNull();
  });
});

describe("gym subscription", () => {
  it("a new gym is on a 30-day trial; only the owner sees billing", async () => {
    const d = await call("GET", g("/billing"), desk);
    expect(d.statusCode, d.body).toBe(403);
    const r = await call("GET", g("/billing"), owner);
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toMatchObject({ status: "trial", trialEndsOn: addDays(today, 30), activeMembers: 3, unpaid: 0, invoices: [] });
    expect(r.json().tier.maxActiveMembers).toBeGreaterThanOrEqual(3);
  });

  it("only platform admins set tiers; a size can't be used twice", async () => {
    const body = { nameEn: "Test", nameAr: "تجربة", maxActiveMembers: size, monthlyPrice: 750 };
    expect((await call("POST", "/api/v1/admin/billing/tiers", owner, body)).statusCode).toBe(403);
    const t = await call("POST", "/api/v1/admin/billing/tiers", admin, body);
    expect(t.statusCode, t.body).toBe(201);
    tiersMade.push(t.json().id);
    expect((await call("POST", "/api/v1/admin/billing/tiers", admin, body)).statusCode).toBe(409);
    const list = (await call("GET", "/api/v1/admin/billing/tiers", admin)).json().items;
    expect(list.some((x: { id: string }) => x.id === t.json().id)).toBe(true);
  });

  it("after the trial, the month's invoice follows the tier, once; free tiers get none", async () => {
    // The tier this gym falls in, priced for the test.
    const fit = (await call("GET", g("/billing"), owner)).json().tier;
    const oldPrice = fit.monthlyPrice;
    await call("PATCH", `/api/v1/admin/billing/tiers/${fit.id}`, admin, { monthlyPrice: 0 });
    expect((await call("PATCH", `/api/v1/admin/billing/gyms/${gymId}`, admin, { trialEndsOn: addDays(`${month}-01`, -1) })).statusCode).toBe(204);
    await call("POST", "/api/v1/admin/billing/run", admin, {});
    expect((await call("GET", g("/billing"), owner)).json().invoices).toEqual([]);

    await call("PATCH", `/api/v1/admin/billing/tiers/${fit.id}`, admin, { monthlyPrice: 499 });
    try {
      expect((await call("POST", "/api/v1/admin/billing/run", owner, {})).statusCode).toBe(403);
      expect((await call("POST", "/api/v1/admin/billing/run", admin, { month: "2999-01" })).statusCode).toBe(400);
      expect((await call("POST", "/api/v1/admin/billing/run", admin, {})).json().issued).toBeGreaterThanOrEqual(1);
      expect((await call("POST", "/api/v1/admin/billing/run", admin, {})).json().issued).toBe(0);
      const b = (await call("GET", g("/billing"), owner)).json();
      expect(b).toMatchObject({ status: "due", unpaid: 499 });
      expect(b.invoices).toHaveLength(1);
      expect(b.invoices[0]).toMatchObject({ month, activeMembers: 3, amount: 499, status: "due", overdue: false, tierNameEn: fit.nameEn });
      const notes = (await call("GET", "/api/v1/me/notifications", owner)).json().items as { type: string }[];
      expect(notes.some((n) => n.type === "billing.invoice")).toBe(true);
    } finally {
      await call("PATCH", `/api/v1/admin/billing/tiers/${fit.id}`, admin, { monthlyPrice: oldPrice });
    }
  });

  it("admins see what each gym owes and record the payment; the owner is thanked", async () => {
    const gyms = (await call("GET", "/api/v1/admin/billing/gyms", admin)).json().items;
    expect(gyms.find((x: { gymId: string }) => x.gymId === gymId)).toMatchObject({ activeMembers: 3, unpaid: 499, overdue: false, lastPaidMonth: null });
    const inv = (await call("GET", `/api/v1/admin/billing/invoices?gymId=${gymId}&status=due`, admin)).json().items[0];
    expect(inv.gymName).toBe("Billing Gym");
    expect((await call("POST", `/api/v1/admin/billing/invoices/${inv.id}/pay`, owner, { method: "instapay" })).statusCode).toBe(403);
    const paid = await call("POST", `/api/v1/admin/billing/invoices/${inv.id}/pay`, admin, { method: "instapay", reference: "IP-123" });
    expect(paid.statusCode, paid.body).toBe(200);
    expect(paid.json()).toMatchObject({ status: "paid", method: "instapay", reference: "IP-123" });
    expect((await call("POST", `/api/v1/admin/billing/invoices/${inv.id}/void`, admin, {})).statusCode).toBe(409);
    expect((await call("GET", g("/billing"), owner)).json()).toMatchObject({ status: "active", unpaid: 0 });
    const notes = (await call("GET", "/api/v1/me/notifications", owner)).json().items as { type: string }[];
    expect(notes.some((n) => n.type === "billing.paid")).toBe(true);
    expect((await call("GET", "/api/v1/admin/billing/gyms", admin)).json().items.find((x: { gymId: string }) => x.gymId === gymId).lastPaidMonth).toBe(month);
  });

  it("an unpaid invoice past its date shows as overdue", async () => {
    const next = { month: `${month}-01` };
    await db.deleteFrom("gym_invoices").where("gym_id", "=", gymId).execute();
    await db.insertInto("gym_invoices").values({
      gym_id: gymId, month: next.month, active_members: 3, tier_name_en: "X", tier_name_ar: "س", amount: 100, due_on: addDays(today, -1),
    }).execute();
    expect((await call("GET", g("/billing"), owner)).json()).toMatchObject({ status: "overdue", unpaid: 100 });
  });
});
