import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

// The digital PT client file and the coach's desk.

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, coach: TestUser, otherCoach: TestUser, member: TestUser;
let gymId: string, branch: string, memberId: string, otherMemberId: string, pkg: string, sub: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (path: string) => `/api/v1/gyms/${gymId}${path}`;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, desk, coach, otherCoach, member] = (await Promise.all(["owner", "desk", "coach", "coach2", "member"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, coach, otherCoach, member]) await call("GET", "/api/v1/me", u);
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "File Gym", city: "Cairo", firstBranch: { name: "Dokki" } })).json().id;
  branch = (await call("GET", g("/branches"), owner)).json().items[0].id;
  for (const [u, role] of [[desk, "receptionist"], [coach, "gym_coach"], [otherCoach, "gym_coach"]] as const) {
    expect((await call("POST", g("/staff"), owner, { email: u.email, role, branchId: branch })).statusCode).toBe(201);
  }
  const m = (await call("POST", g("/members"), desk, { fullName: "Karim Adel", phone: "+201234567890" })).json();
  memberId = m.id;
  await call("POST", "/api/v1/me/gyms/join", member, { code: m.joinCode });
  otherMemberId = (await call("POST", g("/members"), desk, { fullName: "Hany Samir" })).json().id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("coach share on packages", () => {
  it("packages carry the coach's percent, and each sale keeps it", async () => {
    const p = await call("POST", g("/pt/packages"), owner, { nameEn: "PT 4", nameAr: "٤ سيشن", sessions: 4, price: 2000, validDays: 30, coachSharePct: 40 });
    expect(p.statusCode, p.body).toBe(201);
    expect(p.json().coachSharePct).toBe(40);
    pkg = p.json().id;
    expect((await call("POST", g("/pt/packages"), owner, { nameEn: "Bad", nameAr: "غلط", sessions: 4, price: 1, validDays: 30, coachSharePct: 120 })).statusCode).toBe(400);
    const s = await call("POST", g(`/members/${memberId}/pt`), desk, { packageId: pkg, coachUserId: coach.id, amountPaid: 2000 });
    expect(s.statusCode, s.body).toBe(201);
    sub = s.json().id;
    await call("PATCH", g(`/pt/packages/${pkg}`), owner, { coachSharePct: 10 });
    const row = await db.selectFrom("gym_pt_subscriptions").select("coach_share_pct").where("id", "=", sub).executeTakeFirstOrThrow();
    expect(row.coach_share_pct).toBe("40.00");
  });
});

describe("the client file", () => {
  it("only managers and the member's own coach can open it", async () => {
    expect((await call("GET", g(`/members/${memberId}/pt-file`), owner)).statusCode).toBe(200);
    expect((await call("GET", g(`/members/${memberId}/pt-file`), coach)).statusCode).toBe(200);
    expect((await call("GET", g(`/members/${memberId}/pt-file`), otherCoach)).statusCode).toBe(403);
    expect((await call("GET", g(`/members/${otherMemberId}/pt-file`), coach)).statusCode).toBe(403);
    expect((await call("GET", g(`/members/${memberId}/pt-file`), desk)).statusCode).toBe(403);
    expect((await call("GET", g(`/members/${memberId}/pt-file`), member)).statusCode).toBe(403);
  });

  it("the coach records the first assessment and a check a month later", async () => {
    expect((await call("POST", g(`/members/${memberId}/pt-file/assessments`), coach, {})).statusCode).toBe(400);
    expect((await call("POST", g(`/members/${memberId}/pt-file/assessments`), coach, { weightKg: 500 })).statusCode).toBe(400);
    expect((await call("POST", g(`/members/${memberId}/pt-file/assessments`), otherCoach, { weightKg: 90 })).statusCode).toBe(403);
    const first = await call("POST", g(`/members/${memberId}/pt-file/assessments`), coach, {
      kind: "initial", takenOn: addDays(today, -30), weightKg: 92, bodyFatPct: 28, muscleKg: 34.5, waistCm: 101, restingHr: 78,
      goals: "Lose 10 kg before summer", injuries: "Old left knee pain", notes: "No deep squats for now",
    });
    expect(first.statusCode, first.body).toBe(201);
    expect(first.json()).toMatchObject({ kind: "initial", weightKg: 92, muscleKg: 34.5, goals: "Lose 10 kg before summer" });
    expect((await call("POST", g(`/members/${memberId}/pt-file/assessments`), coach, { weightKg: 88.5, bodyFatPct: 25.5, muscleKg: 35, waistCm: 96 })).statusCode).toBe(201);
  });

  it("the file brings it together: change since the start, packages, sessions, payments", async () => {
    const at = new Date(Date.now() - 60 * 60_000).toISOString();
    const s1 = (await call("POST", g(`/pt/subscriptions/${sub}/sessions`), coach, { scheduledAt: at })).json();
    await call("POST", g(`/pt/sessions/${s1.id}/mark`), coach, { status: "done", note: "Upper body, knee fine" });

    const f = (await call("GET", g(`/members/${memberId}/pt-file`), owner)).json();
    expect(f.member).toMatchObject({ name: "Karim Adel", usesApp: true, appWorkouts30d: 0 });
    expect(f).toMatchObject({ goals: "Lose 10 kg before summer", injuries: "Old left knee pain", seesMoney: true });
    expect(f.initial.weightKg).toBe(92);
    expect(f.latest.weightKg).toBe(88.5);
    expect(f.change).toEqual({ weightKg: -3.5, bodyFatPct: -2.5, muscleKg: 0.5, waistCm: -5 });
    expect(f.packages).toHaveLength(1);
    expect(f.packages[0]).toMatchObject({ sessionsUsed: 1, sessionsLeft: 3, price: 2000, amountPaid: 2000, balance: 0, coachEarned: 200 });
    expect(f.packages[0].sessions[0]).toMatchObject({ status: "done", note: "Upper body, knee fine" });
    expect(f.payments).toEqual([expect.objectContaining({ amount: 2000 })]);
    expect(f.renewal).toMatchObject({ sessionsLeft: 3, due: false });

    // The coach sees their own pay but not the gym's money.
    const c = (await call("GET", g(`/members/${memberId}/pt-file`), coach)).json();
    expect(c).toMatchObject({ seesMoney: false, payments: null });
    expect(c.packages[0]).toMatchObject({ price: null, amountPaid: null, coachEarned: 200 });
  });
});

describe("the coach's desk", () => {
  it("lists active clients with what each needs, and this month's pay", async () => {
    const r = await call("GET", g("/pt/my-desk"), coach);
    expect(r.statusCode, r.body).toBe(200);
    const d = r.json();
    expect(d).toMatchObject({ activeClients: 1, doneThisMonth: 1, earnedThisMonth: 200 });
    expect(d.clients[0]).toMatchObject({ memberId, name: "Karim Adel", sessionsLeft: 3, lastAssessment: today });
    expect(d.clients[0].needs).toEqual(["no_upcoming"]);
    expect((await call("GET", g("/pt/my-desk"), otherCoach)).json()).toMatchObject({ activeClients: 0, earnedThisMonth: 0 });
    expect((await call("GET", g(`/pt/my-desk?coachUserId=${coach.id}`), otherCoach)).statusCode).toBe(403);
    expect((await call("GET", g(`/pt/my-desk?coachUserId=${coach.id}`), owner)).json().activeClients).toBe(1);
    expect((await call("GET", g("/pt/my-desk"), desk)).statusCode).toBe(403);
  });
});
