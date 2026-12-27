import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { branchCode } from "../src/lib/qr.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { periodOf } from "../src/services/corporate.js";
import { balance } from "../src/services/payments.js";
import { randomUUID } from "node:crypto";
import { grantPlatformRole, newUser, setup, tokenFor, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let admin: TestUser, owner: TestUser, hr: TestUser, stranger: TestUser;
let staff: TestUser[];
let gymId: string, code: string, planId: string, companyId: string, contractId: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const invitationFor = async (u: TestUser) => (await call("GET", "/api/v1/me/corporate", u)).json().invitations[0]?.id as string | undefined;
const report = async () => (await call("GET", `/api/v1/corporate/${companyId}`, hr)).json();

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [admin, owner, hr, stranger] = (await Promise.all(["admin", "owner", "hr", "stranger"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  staff = await Promise.all(["s1", "s2", "s3", "s4", "s5", "s6"].map(newUser));
  // s6 signed up with a phone number.
  const s6 = randomUUID();
  staff[5] = { id: s6, email: "", auth: { authorization: `Bearer ${await tokenFor({ id: s6, phone: "+201000000006" })}` } };
  for (const u of [admin, owner, hr, stranger, ...staff]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");

  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" });
  await call("PUT", `/api/v1/gyms/${gymId}/pass`, owner, { requestedPayout: 50 });
  await call("POST", `/api/v1/admin/pass/partners/${gymId}`, admin, { status: "active", creditsPerVisit: 2, payoutPerVisit: 50 });
  const b = await db.selectFrom("gym_branches").select(["id", "qr_secret"]).where("gym_id", "=", gymId).executeTakeFirstOrThrow();
  code = branchCode(b.id, b.qr_secret);
  planId = (await call("POST", "/api/v1/admin/pass/plans", admin, { nameEn: "Corporate", nameAr: "شركات", credits: 8, price: 400 })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("corporate periods", () => {
  it("periods run the plan's length from the start and the last one stops at the contract end", () => {
    const c = { starts_on: "2027-01-01", ends_on: "2027-02-15" };
    expect(periodOf(c, 30, "2026-12-31")).toBeNull();
    expect(periodOf(c, 30, "2027-01-01")).toEqual({ start: "2027-01-01", end: "2027-01-30" });
    expect(periodOf(c, 30, "2027-01-31")).toEqual({ start: "2027-01-31", end: "2027-02-15" });
    expect(periodOf(c, 30, "2027-02-16")).toBeNull();
  });
});

describe("corporate wellness", () => {
  it("only billing admins set up a company, its manager and contract", async () => {
    expect((await call("POST", "/api/v1/admin/corporate", stranger, { name: "Nile Bank" })).statusCode).toBe(403);
    const a = await call("POST", "/api/v1/admin/corporate", admin, { name: "Nile Bank", contactName: "Sara", contactEmail: "HR@nilebank.example" });
    expect(a.statusCode).toBe(201);
    expect(a.json()).toMatchObject({ name: "Nile Bank", contactEmail: "hr@nilebank.example", status: "active" });
    companyId = a.json().id;
    expect((await call("POST", `/api/v1/admin/corporate/${companyId}/managers`, admin, { email: "nobody@example.com" })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/admin/corporate/${companyId}/managers`, admin, { email: hr.email })).statusCode).toBe(201);
    expect((await call("GET", "/api/v1/me/corporate", hr)).json().manages).toEqual([{ id: companyId, name: "Nile Bank" }]);
    expect((await call("GET", `/api/v1/corporate/${companyId}`, stranger)).statusCode).toBe(403);

    // Inviting before any contract runs is refused.
    expect((await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: [{ fullName: "Ali", email: staff[0]!.email }] })).statusCode).toBe(409);
    const bad = await call("POST", `/api/v1/admin/corporate/${companyId}/contracts`, admin, { passPlanId: planId, seats: 6, pricePerSeat: 300, startsOn: today, endsOn: addDays(today, -1) });
    expect(bad.statusCode).toBe(400);
    const c = await call("POST", `/api/v1/admin/corporate/${companyId}/contracts`, admin, { passPlanId: planId, seats: 6, pricePerSeat: 300, startsOn: today, endsOn: addDays(today, 89) });
    expect(c.statusCode).toBe(201);
    contractId = c.json().id;
    expect((await report()).seats).toEqual({ total: 6, taken: 0 });
  });

  it("a manager invites employees up to the seats", async () => {
    const list = [
      ...staff.slice(0, 5).map((u, i) => ({ fullName: `Employee ${i + 1}`, email: u.email.toUpperCase() })),
      { fullName: "Phone Person", phone: "+201000000006" },
      { fullName: "Too Many", email: "extra@example.com" },
    ];
    expect((await call("POST", `/api/v1/corporate/${companyId}/employees`, stranger, { employees: list })).statusCode).toBe(403);
    const r = await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: list });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toEqual({ added: 6, skipped: [{ row: 7, reason: "No seats left" }] });
    const again = await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: [{ fullName: "Dup", email: staff[0]!.email }] });
    expect(again.json().skipped).toEqual([{ row: 1, reason: "Already invited" }]);
    const n = await db.selectFrom("notifications").select("type").where("user_id", "=", staff[5]!.id).where("type", "=", "corporate.invited").execute();
    expect(n).toHaveLength(1);
    expect((await report()).employees).toMatchObject({ invited: 6, active: 0 });
  });

  it("an employee accepts and gets the company's credits; others can't take the invitation", async () => {
    const inv = await invitationFor(staff[0]!);
    expect(inv).toBeDefined();
    expect((await call("GET", "/api/v1/me/corporate", staff[0]!)).json().invitations[0]).toMatchObject({ companyName: "Nile Bank", creditsPerPeriod: 8, periodDays: 30 });
    expect((await call("POST", `/api/v1/me/corporate/invitations/${inv}`, stranger, { accept: true })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/me/corporate/invitations/${inv}`, staff[0]!, { accept: true })).json()).toEqual({ status: "active" });
    expect((await call("POST", `/api/v1/me/corporate/invitations/${inv}`, staff[0]!, { accept: true })).statusCode).toBe(409);
    const v = (await call("GET", "/api/v1/pass", staff[0]!)).json();
    expect(v.creditsLeft).toBe(8);
    expect(v.passes).toEqual([expect.objectContaining({ nameEn: "Corporate", creditsTotal: 8, companyName: "Nile Bank", startsOn: today })]);
    await call("GET", "/api/v1/pass", staff[0]!);
    const subs = await db.selectFrom("pass_subscriptions").select("id").where("user_id", "=", staff[0]!.id).execute();
    expect(subs).toHaveLength(1); // granted once per period

    // The phone invite reaches the account with that phone.
    const pinv = await invitationFor(staff[5]!);
    expect((await call("POST", `/api/v1/me/corporate/invitations/${pinv}`, staff[5]!, { accept: false })).json()).toEqual({ status: "declined" });
    expect((await call("GET", "/api/v1/pass", staff[5]!)).json().creditsLeft).toBe(0);
  });

  it("the company sees no usage while fewer than five employees are active", async () => {
    await call("POST", "/api/v1/me/pass/check-in", staff[0]!, { code });
    const r = await report();
    expect(r.usage).toMatchObject({ hidden: true, visits: null, employeesVisited: null, byGym: [] });
  });

  it("with five active employees it sees totals only", async () => {
    for (const u of staff.slice(1, 5)) await call("POST", `/api/v1/me/corporate/invitations/${await invitationFor(u)}`, u, { accept: true });
    const v = await call("POST", "/api/v1/me/pass/check-in", staff[1]!, { code });
    expect(v.json()).toMatchObject({ result: "ok", creditsLeft: 6 });
    expect((await balance(db, "gym", gymId)).pending).toBe(100);
    const r = await report();
    expect(r.employees).toMatchObject({ invited: 0, active: 5 });
    expect(r.seats).toEqual({ total: 6, taken: 5 });
    expect(r.usage).toMatchObject({ hidden: false, periodStart: today, visits: 2, employeesVisited: 2, creditsUsed: 4, allTimeVisits: 2, byGym: [{ gymName: "Iron Temple", visits: 2 }] });
    expect(r.usage.creditsGiven).toBe(8 * 5); // accepting gives this period's credits
    expect(Object.keys(r.employees.items[0]).sort()).toEqual(["createdAt", "email", "fullName", "id", "joinedAt", "phone", "status"]);
  });

  it("admins invoice the period, void and reissue, and record payment", async () => {
    expect((await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/invoices`, hr, {})).statusCode).toBe(403);
    const i = await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/invoices`, admin, {});
    expect(i.statusCode).toBe(201);
    expect(i.json()).toMatchObject({ periodStart: today, periodEnd: addDays(today, 29), seats: 6, amount: 1800, status: "due", dueOn: addDays(today, 14) });
    expect((await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/invoices`, admin, {})).statusCode).toBe(409);
    expect((await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/invoices`, admin, { periodStart: addDays(today, 1) })).statusCode).toBe(400);
    const n = await db.selectFrom("notifications").select("type").where("user_id", "=", hr.id).where("type", "=", "corporate.invoice").execute();
    expect(n).toHaveLength(1);
    await call("POST", `/api/v1/admin/corporate/invoices/${i.json().id}/void`, admin, { reason: "wrong seats" });
    const i2 = (await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/invoices`, admin, { periodStart: today })).json();
    const paid = await call("POST", `/api/v1/admin/corporate/invoices/${i2.id}/pay`, admin, { method: "bank_transfer", reference: "TRX-1" });
    expect(paid.json()).toMatchObject({ status: "paid", method: "bank_transfer", reference: "TRX-1" });
    expect((await call("POST", `/api/v1/admin/corporate/invoices/${i2.id}/pay`, admin, { method: "cash" })).statusCode).toBe(404);
    expect((await report()).invoices).toEqual([expect.objectContaining({ id: i2.id, status: "paid" })]);
    const list = (await call("GET", "/api/v1/admin/corporate", admin)).json().items;
    expect(list).toEqual([expect.objectContaining({ id: companyId, seats: 6, activeEmployees: 5, invited: 0, unpaid: 0, overdue: false })]);
  });

  it("removing an employee stops their company credits; visits stay paid", async () => {
    const e = (await report()).employees.items.find((x: { email: string | null }) => x.email === staff[1]!.email);
    const r = await call("POST", `/api/v1/corporate/${companyId}/employees/${e.id}/remove`, hr);
    expect(r.json()).toMatchObject({ status: "removed" });
    expect((await call("GET", "/api/v1/pass", staff[1]!)).json().creditsLeft).toBe(0);
    expect((await balance(db, "gym", gymId)).pending).toBe(100);
    // The freed seat can be given to someone else.
    expect((await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: [{ fullName: "New", email: "new@example.com" }] })).json().added).toBe(1);
  });

  it("cancelling the contract stops running credits, and the data export lists the employee row", async () => {
    expect((await call("POST", `/api/v1/admin/corporate/contracts/${contractId}/cancel`, admin, { reason: "company left" })).statusCode).toBe(200);
    expect((await call("GET", "/api/v1/pass", staff[0]!)).json().creditsLeft).toBe(0);
    expect((await call("POST", `/api/v1/corporate/${companyId}/employees`, hr, { employees: [{ fullName: "Late", email: "late@example.com" }] })).statusCode).toBe(409);
    const x = (await call("GET", "/api/v1/me/export", staff[0]!)).json();
    expect(JSON.stringify(x)).toContain("corporateEmployees");
    const audits = await db.selectFrom("audit_logs").select("action").where("action", "like", "corporate.%").execute();
    expect(new Set(audits.map((a) => a.action))).toEqual(new Set([
      "corporate.account_created", "corporate.manager_added", "corporate.contract_created", "corporate.employees_invited", "corporate.employee_joined",
      "corporate.employee_declined", "corporate.invoice_issued", "corporate.invoice_voided", "corporate.invoice_paid", "corporate.employee_removed", "corporate.contract_cancelled",
    ]));
  });
});
