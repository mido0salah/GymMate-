import { randomUUID } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, mona: TestUser, omar: TestUser, owner: TestUser, stranger: TestUser;
let gymId: string, branchId: string;
const ex: Record<string, string> = {};
const today = localDate();

const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const workout = (u: TestUser, sets: { reps: number; weightKg?: number; isWarmup?: boolean }[], minutes = 60) => {
  const start = new Date(Date.now() - 2 * 3600_000);
  return call("PUT", `/api/v1/me/workouts/${randomUUID()}`, u, {
    startedAt: start.toISOString(), endedAt: new Date(start.getTime() + minutes * 60_000).toISOString(),
    sets: sets.map((s, i) => ({ exerciseId: ex.squat, setIndex: i, ...s })),
  });
};

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [coach, mona, omar, owner, stranger] = (await Promise.all(["coach", "mona", "omar", "owner", "stranger"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, mona, omar, owner, stranger]) await call("GET", "/api/v1/me", u);
  await call("PUT", "/api/v1/coach/profile", coach, { displayName: "Coach Karim", specialties: ["strength"], modes: ["online"] });
  for (const u of [mona, omar]) {
    await db.insertInto("coach_clients").values({ coach_user_id: coach.id, client_user_id: u.id, status: "active", mode: "online", source: "request", started_at: new Date() }).execute();
  }
  const lib = (await call("GET", "/api/v1/exercises", mona)).json().items as { id: string; slug: string }[];
  for (const e of lib) ex[e.slug] = e.id;
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  branchId = (await call("GET", `/api/v1/gyms/${gymId}/branches`, owner)).json().items[0].id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("coach challenges", () => {
  let id: string;
  // Starts yesterday so workouts logged "2 hours ago" count even just after midnight in Cairo.
  const body = { title: "December workouts", metric: "workouts", goal: 2, prize: "Free month", startsOn: addDays(today, -1), endsOn: addDays(today, 13) };

  it("a coach starts one and every active client is told", async () => {
    expect((await call("POST", "/api/v1/coach/challenges", stranger, body)).statusCode).toBe(404);
    expect((await call("POST", "/api/v1/coach/challenges", coach, { ...body, metric: "check_ins" })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/coach/challenges", coach, { ...body, endsOn: addDays(today, 120) })).statusCode).toBe(400);
    const r = await call("POST", "/api/v1/coach/challenges", coach, body);
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ reached: 2, phase: "live", participants: 0, ownerName: "Coach Karim" });
    id = r.json().id;
    const n = await db.selectFrom("notifications").select("user_id").where("type", "=", "challenge.new").execute();
    expect(n.map((x) => x.user_id).sort()).toEqual([mona.id, omar.id].sort());
  });

  it("clients see it, join, and are ranked by workouts with working sets", async () => {
    expect((await call("GET", "/api/v1/me/challenges", stranger)).json().items).toHaveLength(0);
    expect((await call("POST", `/api/v1/me/challenges/${id}/join`, stranger)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/challenges/${id}`, stranger)).statusCode).toBe(404);
    const list = (await call("GET", "/api/v1/me/challenges", mona)).json().items;
    expect(list).toHaveLength(1);
    expect(list[0].joined).toBe(false);
    for (const u of [mona, omar]) expect((await call("POST", `/api/v1/me/challenges/${id}/join`, u)).statusCode).toBe(200);
    await workout(mona, [{ reps: 8, weightKg: 60 }]);
    await workout(mona, [{ reps: 8, weightKg: 60 }]);
    await workout(omar, [{ reps: 8, weightKg: 100 }]);
    await workout(omar, [{ reps: 10, weightKg: 20, isWarmup: true }]); // warm-up only: doesn't count
    const board = (await call("GET", `/api/v1/challenges/${id}`, omar)).json();
    expect(board.top.map((r: { name: string; score: number; done: boolean }) => [r.score, r.done])).toEqual([[2, true], [1, false]]);
    expect(board.top[0].userId).toBe(mona.id);
    expect(board).toMatchObject({ joined: true, myRank: 2, myScore: 1, participants: 2 });
    // The coach sees the board too.
    expect((await call("GET", "/api/v1/coach/challenges", coach)).json().items[0].top).toHaveLength(2);
  });

  it("leaving and cancelling", async () => {
    expect((await call("POST", `/api/v1/me/challenges/${id}/leave`, omar)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/challenges/${id}`, coach)).json().participants).toBe(1);
    expect((await call("POST", `/api/v1/coach/challenges/${id}/cancel`, stranger)).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/coach/challenges/${id}/cancel`, coach)).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/me/challenges", omar)).json().items).toHaveLength(0);
    expect((await call("POST", `/api/v1/me/challenges/${id}/join`, omar)).statusCode).toBe(400);
  });
});

describe("gym challenges", () => {
  it("count visits at that gym for linked members", async () => {
    const m = await db.insertInto("gym_members").values({ gym_id: gymId, user_id: mona.id, full_name: "Mona", join_code: "MONA2345" }).returning("id").executeTakeFirstOrThrow();
    const body = { title: "Most visits", metric: "check_ins", startsOn: today, endsOn: addDays(today, 6) };
    expect((await call("POST", `/api/v1/gyms/${gymId}/challenges`, stranger, body)).statusCode).toBe(403);
    const r = await call("POST", `/api/v1/gyms/${gymId}/challenges`, owner, body);
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ reached: 1, ownerName: "Iron Temple" });
    expect((await call("GET", "/api/v1/me/challenges", omar)).json().items).toHaveLength(0);
    const id = r.json().id;
    expect((await call("POST", `/api/v1/me/challenges/${id}/join`, mona)).statusCode).toBe(200);
    await db.insertInto("check_ins").values([
      { gym_id: gymId, branch_id: branchId, member_id: m.id, method: "manual", result: "ok" },
      { gym_id: gymId, branch_id: branchId, member_id: m.id, method: "manual", result: "duplicate" },
    ]).execute();
    const items = (await call("GET", `/api/v1/gyms/${gymId}/challenges`, owner)).json().items;
    expect(items[0].top[0]).toMatchObject({ userId: mona.id, score: 1 });
  });
});

describe("admin metrics", () => {
  it("only platform staff see platform numbers", async () => {
    expect((await call("GET", "/api/v1/admin/metrics", owner)).statusCode).toBe(403);
    await db.insertInto("user_roles").values({ user_id: stranger.id, role_code: "support_admin" }).execute();
    const r = await call("GET", "/api/v1/admin/metrics", stranger);
    expect(r.statusCode).toBe(200);
    const b = r.json();
    expect(b.users.total).toBeGreaterThanOrEqual(5);
    expect(b.users.active7d).toBeGreaterThanOrEqual(2); // mona and omar trained
    expect(b.activity30d.checkIns).toBe(1);
    expect(b.gyms.active).toBe(1);
    expect(b.coaches.activeClients).toBe(2);
    expect(b.signupsByDay).toHaveLength(14);
  });
});
