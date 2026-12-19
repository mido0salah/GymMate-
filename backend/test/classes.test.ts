import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { weekdayOf } from "../src/services/classes.js";
import { runMembershipJobs } from "../src/jobs/scheduler.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, coach: TestUser, u1: TestUser, u2: TestUser, u3: TestUser;
let gymId: string, branchA: string, monthly: string;
const members: Record<string, { id: string; joinCode: string }> = {};
const today = localDate();
const tomorrow = addDays(today, 1);

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
const inbox = async (u: TestUser) => (await call("GET", "/api/v1/me/notifications?lang=en", u)).json().items as { type: string; title: string; body: string }[];

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, coach, u1, u2, u3] = (await Promise.all(["owner", "desk", "coach", "u1", "u2", "u3"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, coach, u1, u2, u3]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  expect((await call("POST", g("/staff"), owner, { email: coach.email, role: "gym_coach", branchId: branchA })).statusCode).toBe(201);
  monthly = (await call("POST", g("/plans"), owner, { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600 })).json().id;
  for (const [name, u] of [["Aya", u1], ["Badr", u2], ["Camelia", u3]] as const) {
    const m = (await call("POST", g("/members"), owner, { fullName: name, membership: { planId: monthly, amountPaid: 600 } })).json();
    await call("POST", "/api/v1/me/gyms/join", u, { code: m.joinCode });
    members[name] = m;
  }
  members.NoPlan = (await call("POST", g("/members"), owner, { fullName: "No Plan" })).json();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("class schedule and booking", () => {
  let classId: string, b1: string, b3: string;
  it("managers build the weekly schedule; the desk reads it", async () => {
    const body = { branchId: branchA, name: "HIIT", coachUserId: coach.id, weekdays: [weekdayOf(tomorrow), weekdayOf(addDays(today, 3))], startsAt: "18:00", capacity: 2 };
    expect((await call("POST", g("/classes"), desk, body)).statusCode).toBe(403);
    const r = await call("POST", g("/classes"), owner, body);
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json().items).toHaveLength(2);
    expect(r.json().items[0]).toMatchObject({ coachUserId: coach.id, startsAt: "18:00", capacity: 2 });
    classId = r.json().items.find((c: { weekday: number }) => c.weekday === weekdayOf(tomorrow)).id;
    const sched = (await call("GET", g("/classes/schedule"), desk)).json().items;
    expect(sched.find((o: { id: string }) => o.id === classId)).toMatchObject({ date: tomorrow, booked: 0, spotsLeft: 2 });
  });

  it("members book from the app; when full they join the waitlist", async () => {
    const list = (await call("GET", `/api/v1/me/gyms/${members.Aya!.id}/classes`, u1)).json().items;
    expect(list.find((o: { id: string }) => o.id === classId)).toMatchObject({ bookable: true, myStatus: null });
    let r = await call("POST", `/api/v1/me/gyms/${members.Aya!.id}/classes/${classId}/book`, u1, { date: tomorrow });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json().status).toBe("booked");
    b1 = r.json().bookingId;
    expect((await call("POST", `/api/v1/me/gyms/${members.Aya!.id}/classes/${classId}/book`, u1, { date: tomorrow })).statusCode).toBe(409);
    expect((await call("POST", `/api/v1/me/gyms/${members.Aya!.id}/classes/${classId}/book`, u1, { date: addDays(tomorrow, 1) })).json().error.message).toMatch(/doesn't run/);
    // Someone else's member id isn't mine.
    expect((await call("POST", `/api/v1/me/gyms/${members.Aya!.id}/classes/${classId}/book`, u2, { date: tomorrow })).statusCode).toBe(404);
    r = await call("POST", `/api/v1/me/gyms/${members.Badr!.id}/classes/${classId}/book`, u2, { date: tomorrow });
    expect(r.json().status).toBe("booked");
    r = await call("POST", `/api/v1/me/gyms/${members.Camelia!.id}/classes/${classId}/book`, u3, { date: tomorrow });
    expect(r.json().status).toBe("waitlist");
    b3 = r.json().bookingId;
    const mine = (await call("GET", `/api/v1/me/gyms/${members.Camelia!.id}/classes`, u3)).json().items.find((o: { id: string; date: string }) => o.id === classId && o.date === tomorrow);
    expect(mine).toMatchObject({ myStatus: "waitlist", waitlistPosition: 1, spotsLeft: 0, waitlist: 1 });
  });

  it("needs a membership", async () => {
    const r = await call("POST", g(`/classes/${classId}/bookings`), desk, { memberId: members.NoPlan!.id, date: tomorrow });
    expect(r.json().error.message).toMatch(/membership/);
  });

  it("a cancellation moves the waitlist up and tells them", async () => {
    const r = await call("POST", `/api/v1/me/class-bookings/${b1}/cancel`, u1);
    expect(r.statusCode, r.body).toBe(200);
    const roster = (await call("GET", g(`/classes/${classId}/roster?date=${tomorrow}`), coach)).json();
    expect(roster.items.filter((x: { status: string }) => x.status === "booked").map((x: { fullName: string }) => x.fullName).sort()).toEqual(["Badr", "Camelia"]);
    expect((await inbox(u3)).find((n) => n.type === "class.spot_open")?.title).toBe("You're in: HIIT");
    expect((await call("POST", `/api/v1/me/class-bookings/${b1}/cancel`, u1)).statusCode).toBe(409);
    void b3;
  });

  it("can't mark attendance before the class; can cancel a date and tell those booked", async () => {
    const roster = (await call("GET", g(`/classes/${classId}/roster?date=${tomorrow}`), desk)).json();
    const id = roster.items.find((x: { status: string }) => x.status === "booked").bookingId;
    expect((await call("POST", g(`/class-bookings/${id}/attendance`), desk, { status: "attended" })).statusCode).toBe(409);
    expect((await call("POST", g(`/classes/${classId}/cancel-date`), desk, { date: tomorrow })).statusCode).toBe(403);
    const c = await call("POST", g(`/classes/${classId}/cancel-date`), owner, { date: tomorrow, reason: "Coach is sick" });
    expect(c.json()).toEqual({ notified: 2 });
    expect((await inbox(u2)).find((n) => n.type === "class.cancelled")?.body).toContain("Coach is sick");
    const list = (await call("GET", `/api/v1/me/gyms/${members.Aya!.id}/classes`, u1)).json().items.find((o: { id: string; date: string }) => o.id === classId && o.date === tomorrow);
    expect(list).toMatchObject({ cancelled: true, bookable: false, booked: 0 });
    expect((await call("POST", `/api/v1/me/gyms/${members.Aya!.id}/classes/${classId}/book`, u1, { date: tomorrow })).json().error.message).toMatch(/cancelled/);
  });

  it("marks attendance for a class that happened", async () => {
    // A class that ran at midnight today, booked before it started.
    const early = (await call("POST", g("/classes"), owner, { branchId: branchA, name: "Morning Yoga", weekdays: [weekdayOf(today)], startsAt: "00:00", capacity: 5 })).json().items[0];
    expect((await call("POST", g(`/classes/${early.id}/bookings`), desk, { memberId: members.Aya!.id, date: today })).json().error.message).toMatch(/started/);
    const bk = await db.insertInto("gym_class_bookings").values({ gym_id: gymId, class_id: early.id, class_date: today, member_id: members.Aya!.id, status: "booked", booked_by: desk.id })
      .returning("id").executeTakeFirstOrThrow();
    const r = await call("POST", g(`/class-bookings/${bk.id}/attendance`), coach, { status: "attended" });
    expect(r.statusCode, r.body).toBe(200);
    expect(r.json().status).toBe("attended");
    const repR = await call("GET", g("/classes-pt/report"), owner);
    expect(repR.statusCode, repR.body).toBe(200);
    const rep = repR.json();
    expect(rep.classes.find((c: { name: string }) => c.name === "Morning Yoga")).toMatchObject({ attended: 1, runs: 1, fillRate: 0.2 });
  });
});

describe("personal training", () => {
  let pkg: string, sub: string;
  it("managers make packages; the desk sells one with a coach and a receipt", async () => {
    expect((await call("POST", g("/pt/packages"), desk, { nameEn: "PT 8", nameAr: "٨ سيشن", sessions: 2, price: 1600, validDays: 30 })).statusCode).toBe(403);
    pkg = (await call("POST", g("/pt/packages"), owner, { nameEn: "PT 2", nameAr: "سيشنين", sessions: 2, price: 1600, validDays: 30 })).json().id;
    const cr = await call("GET", g("/pt/coaches"), desk);
    expect(cr.statusCode, cr.body).toBe(200);
    const coaches = cr.json().items;
    expect(coaches[0]).toMatchObject({ userId: coach.id, role: "gym_coach" });
    expect((await call("POST", g(`/members/${members.Badr!.id}/pt`), desk, { packageId: pkg, coachUserId: desk.id, amountPaid: 0 })).statusCode).toBe(400);
    const r = await call("POST", g(`/members/${members.Badr!.id}/pt`), desk, { packageId: pkg, coachUserId: coach.id, amountPaid: 1000 });
    expect(r.statusCode, r.body).toBe(201);
    expect(r.json()).toMatchObject({ sessionsTotal: 2, sessionsLeft: 2, balance: 600, coachUserId: coach.id, endsOn: addDays(today, 29) });
    expect(r.json().paymentId).toBeTruthy();
    sub = r.json().id;
    const p = await call("POST", g(`/pt/subscriptions/${sub}/payments`), desk, { amount: 600, method: "card" });
    expect(p.json()).toMatchObject({ balance: 0 });
  });

  it("the coach schedules and marks sessions; the package finishes and the member is told", async () => {
    const at = new Date(Date.now() - 30 * 60_000).toISOString();
    const s1 = await call("POST", g(`/pt/subscriptions/${sub}/sessions`), coach, { scheduledAt: at });
    expect(s1.statusCode, s1.body).toBe(201);
    expect((await inbox(u2)).some((n) => n.type === "pt.session_booked")).toBe(true);
    const s2 = (await call("POST", g(`/pt/subscriptions/${sub}/sessions`), coach, { scheduledAt: at })).json();
    expect((await call("POST", g(`/pt/subscriptions/${sub}/sessions`), coach, { scheduledAt: at })).json().error.message).toMatch(/used or booked/);
    // Another coach can't touch it.
    expect((await call("POST", g(`/pt/sessions/${s2.id}/mark`), u1, { status: "done" })).statusCode).toBe(403);
    expect((await call("GET", g(`/pt/sessions?mine=true&from=${localDate("Africa/Cairo", new Date(at))}`), coach)).json().items).toHaveLength(2);
    expect((await call("POST", g(`/pt/sessions/${s1.json().id}/mark`), coach, { status: "done", note: "Legs" })).json()).toMatchObject({ status: "done" });
    expect((await inbox(u2)).find((n) => n.type === "pt.low")?.title).toBe("One PT session left");
    await call("POST", g(`/pt/sessions/${s2.id}/mark`), coach, { status: "no_show" });
    const after = (await call("GET", g(`/members/${members.Badr!.id}/pt`), desk)).json().items[0];
    expect(after).toMatchObject({ status: "finished", sessionsLeft: 0 });
    expect((await call("GET", `/api/v1/me/gyms/${members.Badr!.id}/pt`, u2)).json().items[0].sessions).toHaveLength(2);
    const rep = (await call("GET", g("/classes-pt/report"), owner)).json();
    expect(rep.coaches.find((c: { userId: string }) => c.userId === coach.id)).toMatchObject({ sessionsDone: 1, noShows: 1, sales: 1600 });
  });

  it("reminds the member the day before a session", async () => {
    const s = (await call("POST", g(`/members/${members.Camelia!.id}/pt`), desk, { packageId: pkg, coachUserId: coach.id, amountPaid: 0 })).json();
    const at = new Date(`${tomorrow}T10:00:00+02:00`).toISOString();
    expect((await call("POST", g(`/pt/subscriptions/${s.id}/sessions`), desk, { scheduledAt: at })).statusCode).toBe(201);
    await runMembershipJobs(db, today);
    expect((await inbox(u3)).some((n) => n.type === "pt.session_tomorrow")).toBe(true);
  });
});
