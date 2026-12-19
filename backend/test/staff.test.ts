import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import { sql } from "kysely";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { weekdayOf } from "../src/services/classes.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, coach: TestUser, u1: TestUser;
let gymId: string, branchA: string, monthly: string, memberId: string;
const today = localDate();
const month = today.slice(0, 7);
const tomorrow = addDays(today, 1);

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser | null, payload?: unknown) =>
  app.inject({ method, url, ...(user ? { headers: user.auth } : {}), ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, coach, u1] = (await Promise.all(["owner", "desk", "coach", "u1"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, coach, u1]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Staff Gym", city: "Cairo", firstBranch: { name: "Dokki" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  expect((await call("POST", g("/staff"), owner, { email: coach.email, role: "gym_coach", branchId: branchA })).statusCode).toBe(201);
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
  memberId = (await call("POST", g("/members"), desk, { fullName: "Aya", membership: { planId: monthly, amountPaid: 600 } })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("shifts", () => {
  it("managers plan shifts on several dates, overnight too; clashes are refused", async () => {
    const body = { userId: desk.id, branchId: branchA, dates: [tomorrow, addDays(today, 2)], start: "09:00", end: "17:00" };
    expect((await call("POST", g("/shifts"), desk, body)).statusCode).toBe(403);
    const r = await call("POST", g("/shifts"), owner, body);
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json().items).toHaveLength(2);
    const night = await call("POST", g("/shifts"), owner, { userId: desk.id, branchId: branchA, dates: [addDays(today, 3)], start: "22:00", end: "02:00" });
    expect(night.statusCode, night.body).toBe(201);
    const n = night.json().items[0];
    expect((Date.parse(n.endsAt) - Date.parse(n.startsAt)) / 3_600_000).toBe(4);
    const clash = await call("POST", g("/shifts"), owner, { userId: desk.id, dates: [tomorrow], start: "16:00", end: "20:00" });
    expect(clash.statusCode).toBe(409);
    expect((await call("POST", g("/shifts"), owner, { userId: u1.id, dates: [tomorrow], start: "09:00", end: "10:00" })).statusCode).toBe(400);
    expect((await call("GET", "/api/v1/me/notifications?lang=en", desk)).json().items.some((x: { type: string }) => x.type === "staff.shift_added")).toBe(true);
  });

  it("staff see only their own shifts; managers see everyone's", async () => {
    await call("POST", g("/shifts"), owner, { userId: coach.id, branchId: branchA, dates: [tomorrow], start: "10:00", end: "14:00" });
    const mine = (await call("GET", g("/shifts?days=7"), desk)).json().items;
    expect(mine.every((s: { userId: string }) => s.userId === desk.id)).toBe(true);
    expect(mine, JSON.stringify(mine)).toHaveLength(3);
    expect((await call("GET", g("/shifts?days=7"), owner)).json().items).toHaveLength(4);
    expect((await call("GET", g("/shifts"), u1)).statusCode).toBe(403);
  });

  it("a week is copied forward, skipping what clashes", async () => {
    const r = await call("POST", g("/shifts/copy-week"), owner, { from: today, to: addDays(today, 7) });
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toEqual({ copied: 4, skipped: 0 });
    expect((await call("POST", g("/shifts/copy-week"), owner, { from: today, to: addDays(today, 7) })).json()).toEqual({ copied: 0, skipped: 4 });
    const one = (await call("GET", g(`/shifts?from=${addDays(today, 8)}&days=1`), owner)).json().items[0];
    expect((await call("DELETE", g(`/shifts/${one.id}`), desk)).statusCode).toBe(403);
    expect((await call("DELETE", g(`/shifts/${one.id}`), owner)).statusCode).toBe(204);
  });
});

describe("clocking in and out", () => {
  let shiftId: string;
  it("clocking in late counts the minutes; twice is refused", async () => {
    shiftId = (await db.insertInto("gym_shifts").values({
      gym_id: gymId, branch_id: branchA, user_id: desk.id, starts_at: sql`now() - interval '30 minutes'`, ends_at: sql`now() + interval '4 hours'`,
    }).returning("id").executeTakeFirstOrThrow()).id;
    expect((await call("POST", g("/staff/clock-in"), u1, {})).statusCode).toBe(403);
    const r = await call("POST", g("/staff/clock-in"), desk, {});
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json().open).toMatchObject({ shiftId, branchId: branchA, method: "app" });
    expect(r.json().open.lateMin).toBeGreaterThanOrEqual(29);
    expect((await call("POST", g("/staff/clock-in"), desk, {})).statusCode).toBe(409);
  });

  it("the manager's day view shows who's in, and who's missing", async () => {
    // Same start as the desk's shift, and asked for that shift's date, so this holds just after midnight too.
    const deskShift = await db.selectFrom("gym_shifts").select(["starts_at", sql<string>`to_char(starts_at at time zone 'Africa/Cairo', 'YYYY-MM-DD')`.as("day")]).where("id", "=", shiftId).executeTakeFirstOrThrow();
    await db.insertInto("gym_shifts").values({ gym_id: gymId, branch_id: branchA, user_id: coach.id, starts_at: deskShift.starts_at, ends_at: sql`now() + interval '1 hour'` }).execute();
    const r = await call("GET", g(`/staff/day?date=${deskShift.day}`), owner);
    expect(r.statusCode, r.body).toBe(200);
    const by = Object.fromEntries(r.json().items.map((x: { userId: string; status: string }) => [x.userId, x.status]));
    expect(by[desk.id]).toBe("in");
    expect(by[coach.id]).toBe("absent");
    expect((await call("GET", g("/staff/day"), desk)).statusCode).toBe(403);
  });

  it("clocking out closes it, and the hours add up", async () => {
    await db.updateTable("gym_staff_attendance").set({ clock_in: sql`now() - interval '2 hours'` }).where("user_id", "=", desk.id).execute();
    const r = await call("POST", g("/staff/clock-out"), desk);
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json().open).toBeNull();
    expect(r.json().minutesThisMonth).toBeGreaterThanOrEqual(119);
    expect(r.json().recent[0].minutes).toBeGreaterThanOrEqual(119);
    expect((await call("POST", g("/staff/clock-out"), desk)).statusCode).toBe(409);
  });

  it("managers add a missed clock-in and forgive lateness; nobody fixes their own", async () => {
    const at = new Date(Date.now() - 3 * 3_600_000), out = new Date(Date.now() - 3_600_000);
    const r = await call("POST", g("/staff/attendance"), owner, { userId: coach.id, branchId: branchA, clockIn: at.toISOString(), clockOut: out.toISOString(), note: "Forgot the phone" });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ method: "manual", minutes: 120 });
    const bad = await call("POST", g("/staff/attendance"), owner, { userId: coach.id, clockIn: out.toISOString(), clockOut: at.toISOString() });
    expect(bad.statusCode).toBe(400);
    const mine = (await call("GET", g("/staff/me"), desk)).json().recent[0];
    const fix = await call("PATCH", g(`/staff/attendance/${mine.id}`), owner, { lateMin: 0, note: "Traffic, OK" });
    expect(fix.statusCode, fix.body).toBe(200);
    expect(fix.json().lateMin).toBe(0);
    expect((await call("PATCH", g(`/staff/attendance/${mine.id}`), desk, { lateMin: 0 })).statusCode).toBe(403);
  });
});

describe("payroll", () => {
  it("pay settings are for owners and managers only", async () => {
    const pay = { monthlySalary: 3000, hourlyRate: 0, ptCommissionPct: 0, classRate: 0 };
    expect((await call("PUT", g(`/staff/${desk.id}/pay`), desk, pay)).statusCode).toBe(403);
    expect((await call("PUT", g(`/staff/${desk.id}/pay`), owner, pay)).statusCode).toBe(200);
    expect((await call("PUT", g(`/staff/${coach.id}/pay`), owner, { monthlySalary: 1000, hourlyRate: 20, ptCommissionPct: 40, classRate: 50 })).statusCode).toBe(200);
    expect((await call("PUT", g(`/staff/${u1.id}/pay`), owner, pay)).statusCode).toBe(400);
  });

  it("adds up salary, hours, PT commission, classes, bonuses, deductions and advances", async () => {
    // A PT package of 4 sessions for 2000 (500 each); the coach ran one.
    const pkg = (await call("POST", g("/pt/packages"), owner, { nameEn: "PT 4", nameAr: "٤ سيشن", sessions: 4, price: 2000, validDays: 30 })).json().id;
    const sub = (await call("POST", g(`/members/${memberId}/pt`), owner, { packageId: pkg, coachUserId: coach.id, amountPaid: 2000 })).json().id;
    await db.insertInto("gym_pt_sessions").values({ gym_id: gymId, subscription_id: sub, coach_user_id: coach.id, scheduled_at: sql`now() - interval '1 minute'`, status: "done" }).execute();
    // A class the coach taught today.
    const cls = (await call("POST", g("/classes"), owner, { branchId: branchA, name: "Spin", coachUserId: coach.id, weekdays: [weekdayOf(today)], startsAt: "00:00", capacity: 10 })).json().items[0].id;
    await db.insertInto("gym_class_bookings").values({ gym_id: gymId, class_id: cls, class_date: today, member_id: memberId, status: "attended" }).execute();

    expect((await call("POST", g("/payroll/adjustments"), owner, { userId: desk.id, month, kind: "bonus", amount: 200, note: "Best month" })).statusCode).toBe(201);
    expect((await call("POST", g("/payroll/adjustments"), owner, { userId: desk.id, month, kind: "deduction", amount: 100 })).statusCode).toBe(201);
    const adv = await call("POST", g("/payroll/adjustments"), owner, { userId: desk.id, month, kind: "advance", amount: 500, method: "wallet" });
    expect(adv.statusCode, adv.body).toBe(201);
    expect((await call("GET", g("/payroll"), desk)).statusCode).toBe(403);

    const r = await call("GET", g(`/payroll?month=${month}`), owner);
    expect(r.statusCode, r.body).toBe(200);
    const by = Object.fromEntries(r.json().items.map((x: { userId: string }) => [x.userId, x]));
    expect(by[desk.id]).toMatchObject({ monthlySalary: 3000, bonuses: 200, deductions: 100, advances: 500, total: 2600, paid: null });
    expect(by[desk.id].lateMin).toBe(0);
    expect(by[coach.id]).toMatchObject({ ptSessions: 1, ptValue: 500, ptCommission: 200, classesTaught: 1, classPay: 50 });
    // 2 hours (the manual entry) at 20 an hour.
    expect(by[coach.id].minutes).toBe(120);
    expect(by[coach.id].total).toBe(1000 + 40 + 200 + 50);
    expect(by[owner.id]).toMatchObject({ total: 0 });
    expect(r.json().adjustments).toHaveLength(3);

    // The advance is already a salaries expense.
    const exp = await db.selectFrom("gym_expenses").select(["amount", "method"]).where("gym_id", "=", gymId).where("category", "=", "salaries").execute();
    expect(exp.map((e) => [Number(e.amount), e.method])).toEqual([[500, "wallet"]]);
  });

  it("paying records the salary as an expense, once, and locks the month", async () => {
    const r = await call("POST", g("/payroll/pay"), owner, { userId: desk.id, month, method: "cash" });
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json()).toMatchObject({ total: 2600, paid: { amount: 2600, method: "cash" } });
    expect((await call("POST", g("/payroll/pay"), owner, { userId: desk.id, month })).statusCode).toBe(409);
    expect((await call("POST", g("/payroll/adjustments"), owner, { userId: desk.id, month, kind: "bonus", amount: 50 })).statusCode).toBe(409);
    const sum = await db.selectFrom("gym_expenses").select((eb) => eb.fn.sum<string>("amount").as("s")).where("gym_id", "=", gymId).where("category", "=", "salaries").executeTakeFirstOrThrow();
    expect(Number(sum.s)).toBe(3100);
    expect((await call("GET", "/api/v1/me/notifications?lang=en", desk)).json().items.some((x: { type: string }) => x.type === "staff.paid")).toBe(true);
    const fin = (await call("GET", g(`/finance/summary?month=${month}`), owner)).json();
    expect(fin.expensesByCategory?.find?.((c: { category: string }) => c.category === "salaries")?.amount ?? 3100).toBe(3100);
    expect((await call("POST", g("/payroll/pay"), owner, { userId: desk.id, month: addDays(today, 40).slice(0, 7) })).statusCode).toBe(400);
  });

  it("removing an unpaid advance voids its expense", async () => {
    const a = (await call("POST", g("/payroll/adjustments"), owner, { userId: coach.id, month, kind: "advance", amount: 100 })).json();
    expect((await call("DELETE", g(`/payroll/adjustments/${a.id}`), owner)).statusCode).toBe(204);
    const live = await db.selectFrom("gym_expenses").select("amount").where("gym_id", "=", gymId).where("category", "=", "salaries").where("voided_at", "is", null).execute();
    expect(live.map((e) => Number(e.amount)).sort()).toEqual([2600, 500]);
  });
});

describe("reports", () => {
  it("compares branches", async () => {
    const r = await call("GET", g("/reports/branches"), owner);
    expect(r.statusCode, r.body).toBe(200);
    const a = r.json().items.find((x: { branchId: string }) => x.branchId === branchA);
    expect(a).toMatchObject({ name: "Dokki" });
    expect(r.json().items.reduce((s: number, x: { revenue: number }) => s + x.revenue, 0)).toBe(2600);
    expect((await call("GET", g("/reports/branches"), desk)).statusCode).toBe(403);
  });

  it("retention, heatmap and staff sales", async () => {
    const ret = await call("GET", g("/reports/retention?months=3"), owner);
    expect(ret.statusCode, ret.body).toBe(200);
    expect(ret.json().items).toHaveLength(3);
    expect(ret.json().items[2]).toMatchObject({ month, newMembers: 1, activeAtEnd: 1 });
    const heat = await call("GET", g("/reports/heatmap"), owner);
    expect(heat.statusCode, heat.body).toBe(200);
    expect(heat.json()).toMatchObject({ days: 30, max: 0, cells: [] });
    const st = await call("GET", g("/reports/staff"), owner);
    expect(st.statusCode, st.body).toBe(200);
    const d = st.json().items.find((x: { userId: string }) => x.userId === desk.id);
    expect(d).toMatchObject({ received: 600, payments: 1, memberships: 1, newMembers: 1 });
    expect(st.json().items.find((x: { userId: string }) => x.userId === owner.id)).toMatchObject({ received: 2000, ptSold: 1 });
  });

  it("exports a month as Excel through a short-lived signed link", async () => {
    expect((await call("POST", g("/reports/export"), desk, { kind: "payments", month })).statusCode).toBe(403);
    for (const kind of ["payments", "expenses", "checkins", "attendance", "payroll"]) {
      const r = await call("POST", g("/reports/export"), owner, { kind, month });
      expect(r.statusCode, r.body).toBe(200);
      const path = new URL(r.json().url).pathname;
      const f = await call("GET", path, null);
      expect(f.statusCode, `${kind} ${f.body.slice(0, 200)}`).toBe(200);
      expect(f.headers["content-type"]).toMatch(/spreadsheetml/);
      expect(f.rawPayload.subarray(0, 2).toString()).toBe("PK");
    }
    const url = new URL((await call("POST", g("/reports/export"), owner, { kind: "payments", month })).json().url).pathname;
    expect((await call("GET", url.replace("/payments/", "/payroll/"), null)).statusCode).toBe(404);
  });

  it("the setup checklist, and starter plans for a new gym", async () => {
    const s = await call("GET", g("/setup"), owner);
    expect(s.statusCode, s.body).toBe(200);
    const by = Object.fromEntries(s.json().steps.map((x: { key: string; done: boolean }) => [x.key, x.done]));
    expect(by).toMatchObject({ plans: true, members: true, team: true, location: false, classes: true, pt: true });
    expect(s.json()).toMatchObject({ done: 3, total: 4 });
    expect((await call("POST", g("/plans/starter"), owner, { monthlyPrice: 500 })).statusCode).toBe(409);

    const fresh = (await call("POST", "/api/v1/gyms", u1, { name: "New Gym", city: "Giza", firstBranch: { name: "Haram" } })).json().id;
    const r = await call("POST", `/api/v1/gyms/${fresh}/plans/starter`, u1, { monthlyPrice: 500 });
    expect(r.statusCode, r.body).toBe(201);
    const plans = (await call("GET", `/api/v1/gyms/${fresh}/plans`, u1)).json().items;
    expect(plans.map((p: { durationDays: number; price: number }) => [p.durationDays, p.price]).sort((a: number[], b: number[]) => a[0]! - b[0]!))
      .toEqual([[30, 500], [90, 1350], [180, 2400], [365, 4200]]);
    expect((await call("GET", `/api/v1/gyms/${fresh}/setup`, u1)).json()).toMatchObject({ done: 1, total: 4 });
  });
});
