import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { branchCode, distanceM, memberToken, verifyMemberToken } from "../src/lib/qr.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { runMembershipJobs } from "../src/jobs/scheduler.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, memberUser: TestUser, stranger: TestUser;
let gymId: string, branchA: string, branchB: string, monthly: string, tenVisits: string;
let memberId: string, joinCodeValue: string, membershipId: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;
// Lets a test pretend earlier check-ins happened long ago (rows are append-only otherwise).
const ageCheckIns = async (id: string, hours: number) =>
  db.transaction().execute(async (tx) => {
    await sql`select set_config('gymmate.purge', 'on', true)`.execute(tx);
    await sql`update check_ins set created_at = created_at - make_interval(hours => ${hours}) where member_id = ${id}`.execute(tx);
  });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, memberUser, stranger] = (await Promise.all([newUser("owner"), newUser("desk"), newUser("member"), newUser("stranger")])) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, memberUser, stranger]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  const branches = (await call("GET", g("/branches"), owner)).json().items;
  branchA = branches[0].id;
  branchB = (await call("POST", g("/branches"), owner, { name: "Zamalek", latitude: 30.0626, longitude: 31.2197 })).json().id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("QR codes (unit)", () => {
  it("member tokens are signed and expire", () => {
    const id = "6f1c9a52-7f0e-4b7f-9a55-2b0f8d1d6a10";
    const { token } = memberToken("s".repeat(32), id, 1_800_000_000_000);
    expect(verifyMemberToken("s".repeat(32), token, 1_800_000_030_000)).toEqual({ ok: true, memberId: id });
    expect(verifyMemberToken("s".repeat(32), token, 1_800_000_200_000)).toEqual({ ok: false, reason: "expired" });
    expect(verifyMemberToken("x".repeat(32), token, 1_800_000_030_000)).toEqual({ ok: false, reason: "bad_signature" });
    const forged = token.replace(id, "00000000-0000-4000-8000-000000000000");
    expect(verifyMemberToken("s".repeat(32), forged, 1_800_000_030_000).ok).toBe(false);
  });
  it("distance", () => {
    expect(distanceM(30.0626, 31.2197, 30.0626, 31.2197)).toBe(0);
    expect(Math.round(distanceM(30.0, 31.0, 30.001, 31.0))).toBe(111);
  });
});

describe("plans and members", () => {
  it("only plan managers create plans; staff can read them", async () => {
    const body = { nameEn: "Monthly", nameAr: "شهري", durationDays: 30, price: 600, maxFreezeDays: 10 };
    expect((await call("POST", g("/plans"), desk, body)).statusCode).toBe(403);
    monthly = (await call("POST", g("/plans"), owner, body)).json().id;
    tenVisits = (await call("POST", g("/plans"), owner, { nameEn: "10 visits", nameAr: "١٠ زيارات", durationDays: 60, price: 400, visitLimit: 10 })).json().id;
    expect((await call("GET", g("/plans"), desk)).json().items).toHaveLength(2);
    expect((await call("GET", g("/plans"), stranger)).statusCode).toBe(403);
  });

  it("the desk adds a walk-in and sells a plan in one step", async () => {
    const r = await call("POST", g("/members"), desk, {
      fullName: "Hany Ramzy", phone: "+201011112222", homeBranchId: branchA, membership: { planId: monthly, amountPaid: 600, method: "cash" },
    });
    expect(r.statusCode).toBe(201);
    const m = r.json();
    memberId = m.id;
    joinCodeValue = m.joinCode;
    expect(m.joinCode).toMatch(/^[A-Z2-9]{8}$/);
    expect(m.current).toMatchObject({ status: "active", startsOn: today, endsOn: addDays(today, 29), daysLeft: 30, amountPaid: 600 });
    membershipId = m.current.id;
    // Same phone twice at one gym is refused.
    expect((await call("POST", g("/members"), desk, { fullName: "Hany Again", phone: "+201011112222" })).statusCode).toBe(409);
    // A partly paid sale stays pending until the rest is paid.
    const p = (await call("POST", g("/members"), desk, { fullName: "Sara Nabil", membership: { planId: monthly, amountPaid: 200 } })).json();
    expect(p.current.status).toBe("pending");
    const paid = await call("POST", g(`/memberships/${p.current.id}/payments`), desk, { amount: 400, method: "card" });
    expect(paid.json()).toMatchObject({ status: "active", amountPaid: 600 });
    expect((await call("POST", g(`/memberships/${p.current.id}/payments`), desk, { amount: 1, method: "card" })).statusCode).toBe(409);
  });

  it("search and filters", async () => {
    expect((await call("GET", g("/members?q=hany"), desk)).json().items).toHaveLength(1);
    expect((await call("GET", g(`/members?q=${joinCodeValue}`), desk)).json().items[0].id).toBe(memberId);
    expect((await call("GET", g("/members?filter=active"), desk)).json().items).toHaveLength(2);
    expect((await call("GET", g("/members?filter=expired"), desk)).json().items).toHaveLength(0);
  });

  it("renewal queues after the current one; only one queued", async () => {
    const r = await call("POST", g(`/members/${memberId}/memberships`), desk, { planId: monthly, amountPaid: 600 });
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ status: "pending", startsOn: addDays(today, 30), endsOn: addDays(today, 59) });
    expect((await call("POST", g(`/members/${memberId}/memberships`), desk, { planId: monthly, amountPaid: 600 })).statusCode).toBe(409);
    const detail = (await call("GET", g(`/members/${memberId}`), owner)).json();
    expect(detail.memberships).toHaveLength(2);
    expect(detail.payments).toHaveLength(2);
    // Receptionists don't see money.
    expect((await call("GET", g(`/members/${memberId}`), desk)).json().payments).toBeNull();
  });
});

describe("check-in", () => {
  it("member links the app with the join code and gets a rotating QR", async () => {
    expect((await call("POST", "/api/v1/me/gyms/join", memberUser, { code: "ZZZZZZZZ" })).statusCode).toBe(404);
    const j = await call("POST", "/api/v1/me/gyms/join", memberUser, { code: joinCodeValue.toLowerCase() });
    expect(j.statusCode).toBe(200);
    expect(j.json()).toMatchObject({ memberId, gymName: "Iron Temple", current: { status: "active" }, upcoming: { status: "pending" } });
    expect((await call("POST", "/api/v1/me/gyms/join", stranger, { code: joinCodeValue })).statusCode).toBe(409);
    expect((await call("GET", `/api/v1/me/gyms/${memberId}/qr`, stranger)).statusCode).toBe(404);
  });

  it("desk scan: ok once, duplicate within 2 hours, branch scope enforced, forged codes refused", async () => {
    const { token } = (await call("GET", `/api/v1/me/gyms/${memberId}/qr`, memberUser)).json();
    const first = await call("POST", g("/check-ins"), desk, { branchId: branchA, code: token, device: { platform: "android" } });
    expect(first.json()).toMatchObject({ result: "ok", memberName: "Hany Ramzy", membership: { status: "active", daysLeft: 29 } });
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchA, code: token })).json().result).toBe("duplicate");
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchB, code: token })).statusCode).toBe(403);
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchA, code: token.slice(0, -2) + "AA" })).json().result).toBe("invalid_code");
    // The join code works at the desk too (e.g. phone is dead).
    await ageCheckIns(memberId, 3);
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchA, code: joinCodeValue })).json().result).toBe("ok");
    const log = (await call("GET", g("/check-ins"), desk)).json().items;
    expect(log.map((x: { result: string }) => x.result).sort()).toEqual(["duplicate", "invalid_code", "ok", "ok"]);
    expect((await call("GET", g("/check-ins"), stranger)).statusCode).toBe(403);
  });

  it("member scans the branch poster; location is checked when the branch has one", async () => {
    await ageCheckIns(memberId, 3);
    const poster = (await call("GET", g(`/branches/${branchB}/checkin-code`), owner)).json().code;
    expect((await call("GET", g(`/branches/${branchB}/checkin-code`), desk)).statusCode).toBe(403);
    expect((await call("POST", "/api/v1/me/check-in", memberUser, { code: poster })).json().result).toBe("too_far");
    expect((await call("POST", "/api/v1/me/check-in", memberUser, { code: poster, latitude: 30.08, longitude: 31.25, accuracyM: 20 })).json().result).toBe("too_far");
    const ok = await call("POST", "/api/v1/me/check-in", memberUser, { code: poster, latitude: 30.0627, longitude: 31.2198, accuracyM: 15 });
    expect(ok.json()).toMatchObject({ result: "ok", gymName: "Iron Temple" });
    // A rotated poster stops working.
    await call("POST", g(`/branches/${branchB}/checkin-code/rotate`), owner);
    expect((await call("POST", "/api/v1/me/check-in", memberUser, { code: poster, latitude: 30.0627, longitude: 31.2198 })).statusCode).toBe(404);
    expect((await call("POST", "/api/v1/me/check-in", stranger, { code: branchCode(branchA, "0".repeat(32)) })).statusCode).toBe(404);
  });

  it("visit-limited plans stop at the limit", async () => {
    const m = (await call("POST", g("/members"), desk, { fullName: "Visit Plan", membership: { planId: tenVisits, amountPaid: 400 } })).json();
    await db.updateTable("memberships").set({ visits_used: 10 }).where("id", "=", m.current.id).execute();
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchA, code: m.joinCode })).json().result).toBe("visit_limit");
  });
});

describe("status changes and jobs", () => {
  it("freeze uses allowed days and moves the end date; history is recorded", async () => {
    expect((await call("POST", g(`/memberships/${membershipId}/freeze`), desk, { days: 30 })).statusCode).toBe(409);
    const f = await call("POST", g(`/memberships/${membershipId}/freeze`), desk, { days: 5, reason: "travel" });
    expect(f.json()).toMatchObject({ status: "frozen", frozenOn: today, freezeUntil: addDays(today, 5) });
    await ageCheckIns(memberId, 3);
    const { token } = (await call("GET", `/api/v1/me/gyms/${memberId}/qr`, memberUser)).json();
    expect((await call("POST", g("/check-ins"), desk, { branchId: branchA, code: token })).json().result).toBe("frozen");
    // Five days later the job resumes it and pushes the end date by five days.
    const r = await runMembershipJobs(db, addDays(today, 5));
    expect(r).toMatchObject({ unfrozen: 1 });
    const m = (await call("GET", g(`/members/${memberId}`), owner)).json();
    expect(m.current).toMatchObject({ status: "active", endsOn: addDays(today, 34), freezeDaysUsed: 5 });
    // The queued renewal shifts? It keeps its date; it starts when this one ends.
    const events = await db.selectFrom("membership_events").select(["from_status", "to_status", "actor_user_id"]).where("membership_id", "=", membershipId).orderBy("id").execute();
    expect(events.map((e) => e.to_status)).toEqual(["active", "frozen", "active"]);
    expect(events[1]!.actor_user_id).toBe(desk.id);
    expect(events[2]!.actor_user_id).toBeNull();
  });

  it("expiry, queued start, and a 3-day reminder (once)", async () => {
    const r1 = await runMembershipJobs(db, addDays(today, 32));
    expect(r1!.reminded).toBe(0); // a renewal is queued, so no reminder
    const r2 = await runMembershipJobs(db, addDays(today, 35));
    expect(r2).toMatchObject({ expired: expect.any(Number), activated: expect.any(Number) });
    const mine = (await call("GET", "/api/v1/me/gyms", memberUser)).json().items[0];
    expect(mine.current).toMatchObject({ status: "active", startsOn: addDays(today, 30) });
    expect(mine.upcoming).toBeNull();
    // Now nothing is queued: a reminder goes out 3 days before the end, once.
    const end = mine.current.endsOn as string;
    expect((await runMembershipJobs(db, addDays(end, -3)))!.reminded).toBe(1);
    expect((await runMembershipJobs(db, addDays(end, -2)))!.reminded).toBe(0);
    const n = (await call("GET", "/api/v1/me/notifications?lang=ar", memberUser)).json();
    expect(n.unread).toBe(2); // the welcome on linking, and this reminder
    expect(n.items[0].title).toBe("اشتراكك قرب يخلص");
    await call("POST", "/api/v1/me/notifications/read", memberUser);
    expect((await call("GET", "/api/v1/me/notifications", memberUser)).json().unread).toBe(0);
  });

  it("suspend, reactivate, cancel; payments and check-ins are append-only", async () => {
    const m = (await call("POST", g("/members"), desk, { fullName: "Status Test", membership: { planId: monthly, amountPaid: 600 } })).json();
    expect((await call("POST", g(`/memberships/${m.current.id}/suspend`), desk, { reason: "unpaid locker" })).json().status).toBe("suspended");
    expect((await call("POST", g(`/memberships/${m.current.id}/reactivate`), desk, { reason: "" })).json().status).toBe("active");
    expect((await call("POST", g(`/memberships/${m.current.id}/cancel`), desk, { reason: "moved away" })).json().status).toBe("cancelled");
    expect((await call("POST", g(`/memberships/${m.current.id}/cancel`), desk, { reason: "again" })).statusCode).toBe(409);
    await expect(db.updateTable("gym_payments").set({ amount: 1 }).where("gym_id", "=", gymId).execute()).rejects.toThrow(/append-only/);
    await expect(db.deleteFrom("check_ins").where("gym_id", "=", gymId).execute()).rejects.toThrow(/append-only/);
  });

  it("reports: counts, revenue for owners only, peak hours, members at risk", async () => {
    await call("POST", g("/members"), desk, { fullName: "Never Came", membership: { planId: monthly, amountPaid: 600 } });
    const r = (await call("GET", g("/reports/overview"), owner)).json();
    expect(r.members.active).toBeGreaterThanOrEqual(1);
    expect(r.revenue.thisMonth).toBeGreaterThan(0);
    expect(r.peakHours.length).toBeGreaterThan(0);
    expect(r.atRisk.find((x: { fullName: string }) => x.fullName === "Never Came")).toMatchObject({ reasons: expect.arrayContaining(["never_visited"]) });
    expect((await call("GET", g("/reports/overview"), desk)).statusCode).toBe(403);
    expect((await call("GET", g("/reports/overview"), stranger)).statusCode).toBe(403);
  });
});

describe("gym discovery and owner numbers", () => {
  it("owners set capacity and photo links; only https photos", async () => {
    const ok = await call("PATCH", g(`/branches/${branchA}`), owner, { capacity: 2, photoUrls: ["https://example.com/a.jpg"] });
    expect(ok.statusCode).toBe(200);
    expect(ok.json()).toMatchObject({ capacity: 2, photoUrls: ["https://example.com/a.jpg"] });
    expect((await call("PATCH", g(`/branches/${branchA}`), owner, { photoUrls: ["http://example.com/a.jpg"] })).statusCode).toBe(400);
    expect((await call("PATCH", g(`/branches/${branchA}`), desk, { capacity: 50 })).statusCode).toBe(403);
  });

  it("a new gym stays out of the directory until GymMate verifies it", async () => {
    const admin = await newUser("admin");
    await call("GET", "/api/v1/me", admin);
    await grantPlatformRole(db, admin.id, "support_admin");
    expect((await call("GET", "/api/v1/discover/gyms?q=Iron", stranger)).json().items).toEqual([]);
    expect((await call("GET", `/api/v1/gyms/${gymId}`, owner)).json().verificationStatus).toBe("pending");

    expect((await call("GET", "/api/v1/admin/gyms", owner)).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, owner, { status: "verified" })).statusCode).toBe(403);
    const pending = (await call("GET", "/api/v1/admin/gyms?status=pending", admin)).json().items as { id: string; branches: number }[];
    expect(pending.find((x) => x.id === gymId)?.branches).toBe(2);
    expect((await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "rejected" })).statusCode).toBe(400);

    const ok = await call("POST", `/api/v1/admin/gyms/${gymId}/verification`, admin, { status: "verified" });
    expect(ok.statusCode).toBe(200);
    expect(ok.json().verificationStatus).toBe("verified");
    const inbox = (await call("GET", "/api/v1/me/notifications?lang=en", owner)).json().items as { type: string; title: string }[];
    expect(inbox.find((n) => n.type === "gym.verified")?.title).toBe("Iron Temple is verified");
  });

  it("members find gyms nearest first with prices and how busy they are", async () => {
    await db.insertInto("check_ins").values({ gym_id: gymId, branch_id: branchA, method: "manual", result: "ok" }).execute();
    const res = await call("GET", "/api/v1/discover/gyms?lat=30.06&lng=31.22&q=Iron", stranger);
    expect(res.statusCode).toBe(200);
    const items = res.json().items as { branchId: string; distanceM: number | null; crowd: { level: string; inside: number }; plans: unknown[]; photoUrls: string[] }[];
    expect(items.map((i) => i.branchId)).toEqual([branchB, branchA]); // Zamalek has coordinates, Maadi doesn't
    expect(items[0]!.distanceM).toBeLessThan(1000);
    expect(items[1]!.distanceM).toBeNull();
    expect(items[1]!.crowd.inside).toBeGreaterThanOrEqual(1);
    expect(items[1]!.crowd.level).not.toBe("quiet");
    expect(items[1]!.photoUrls).toEqual(["https://example.com/a.jpg"]);
    expect(items[0]!.plans.length).toBeGreaterThan(0);
  });

  it("the overview has the renewal rate and people inside now", async () => {
    const o = (await call("GET", g("/reports/overview"), owner)).json();
    expect(o.crowd.inside).toBeGreaterThanOrEqual(1);
    expect(o).toHaveProperty("renewalRate");
  });

  it("an unlisted gym leaves the directory", async () => {
    expect((await call("PATCH", `/api/v1/gyms/${gymId}`, owner, { listed: false })).json().listed).toBe(false);
    expect((await call("GET", "/api/v1/discover/gyms?q=Iron", stranger)).json().items).toEqual([]);
    await call("PATCH", `/api/v1/gyms/${gymId}`, owner, { listed: true });
  });
});
