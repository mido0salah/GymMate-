import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import type { AiModel, JsonCall } from "../src/ai/model.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

// Gym equipment: the list per branch, reporting what's broken, service dates,
// and the AI program built with what the member's gym has.

let app: FastifyInstance;
let db: Db;
let owner: TestUser, desk: TestUser, mona: TestUser, stranger: TestUser;
let gymId: string, branchA: string, branchB: string, monaMemberId: string;
const today = localDate();
const calls: JsonCall<unknown>[] = [];
const fake: AiModel = {
  name: "fake-model",
  async json<T>(call: JsonCall<T>) {
    calls.push(call as JsonCall<unknown>);
    const data = call.parse({
      title_en: "Gym plan", title_ar: "برنامج الجيم",
      days: [{ title_en: "Day 1", title_ar: "يوم ١", exercises: [{ slug: "squat", sets: 3, reps_min: 8, reps_max: 10, rest_seconds: 90, notes: "" }] }],
      why_en: "Fits your gym.", why_ar: "على قد الجيم بتاعك.",
    });
    return { data, model: "fake-model", inputTokens: 10, outputTokens: 10 };
  },
};

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const g = (p: string) => `/api/v1/gyms/${gymId}${p}`;

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, ai: fake }));
  [owner, desk, mona, stranger] = (await Promise.all(["owner", "desk", "mona", "stranger"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, desk, mona, stranger]) await call("GET", "/api/v1/me", u);
  const gym = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json();
  gymId = gym.id;
  branchA = (await call("GET", g("/branches"), owner)).json().items[0].id;
  branchB = (await call("POST", g("/branches"), owner, { name: "Zamalek" })).json().id;
  expect((await call("POST", g("/staff"), owner, { email: desk.email, role: "receptionist", branchId: branchA })).statusCode).toBe(201);
  monaMemberId = (await db.insertInto("gym_members").values({ gym_id: gymId, user_id: mona.id, full_name: "Mona", join_code: "MONA2345", home_branch_id: branchA }).returning("id").executeTakeFirstOrThrow()).id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("gym equipment", () => {
  let rack: string, legPress: string;
  it("managers add equipment; the desk can't", async () => {
    expect((await call("POST", g("/equipment"), desk, { name: "Squat rack", kind: "barbell", branchId: branchA })).statusCode).toBe(403);
    const r = await call("POST", g("/equipment"), owner, { name: "Squat rack", kind: "barbell", branchId: branchA, quantity: 2, serviceEveryDays: 30, lastServicedOn: addDays(today, -25) });
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ name: "Squat rack", branchName: "Maadi", quantity: 2, status: "working", nextServiceOn: addDays(today, 5), serviceDue: true });
    rack = r.json().id;
    legPress = (await call("POST", g("/equipment"), owner, { name: "Leg press", kind: "machine", branchId: branchB })).json().id;
    await call("POST", g("/equipment"), owner, { name: "Dumbbells 2-40 kg", kind: "dumbbell" });
    expect((await call("POST", g("/equipment"), owner, { name: "Bike", kind: "cardio", lastServicedOn: addDays(today, 3) })).statusCode).toBe(400);
    expect((await call("POST", g("/equipment"), owner, { name: "Bike", kind: "cardio", branchId: "00000000-0000-4000-8000-000000000000" })).statusCode).toBe(400);
  });

  it("the desk sees its branch and reports broken equipment; managers are told", async () => {
    const list = (await call("GET", g("/equipment"), desk)).json();
    expect(list.items.map((i: { name: string }) => i.name).sort()).toEqual(["Dumbbells 2-40 kg", "Squat rack"]);
    expect(list.canManage).toBe(false);
    expect((await call("POST", g(`/equipment/${legPress}/report`), desk, { issue: "Cable snapped" })).statusCode).toBe(403);
    expect((await call("GET", g("/equipment"), stranger)).statusCode).toBe(403);
    const r = await call("POST", g(`/equipment/${rack}/report`), desk, { issue: "Safety pin missing" });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toMatchObject({ status: "out_of_order", issue: "Safety pin missing" });
    const notes = (await call("GET", "/api/v1/me/notifications", owner)).json().items;
    expect(notes.some((n: { type: string; body: string }) => n.type === "gym.equipment_broken" && n.body === "Safety pin missing")).toBe(true);
    expect((await call("GET", g("/equipment"), owner)).json()).toMatchObject({ outOfOrder: 1, serviceDue: 1, canManage: true });
  });

  it("members only see working equipment; the fix and the service clear the flags", async () => {
    let mine = (await call("GET", `/api/v1/me/gyms/${monaMemberId}/equipment`, mona)).json();
    expect(mine.items.map((i: { name: string }) => i.name)).toEqual(["Dumbbells 2-40 kg"]);
    expect((await call("GET", `/api/v1/me/gyms/${monaMemberId}/equipment`, stranger)).statusCode).toBe(404);
    const r = await call("PATCH", g(`/equipment/${rack}`), owner, { status: "working", serviced: true });
    expect(r.json()).toMatchObject({ status: "working", issue: "", lastServicedOn: today, nextServiceOn: addDays(today, 30), serviceDue: false });
    mine = (await call("GET", `/api/v1/me/gyms/${monaMemberId}/equipment`, mona)).json();
    expect(mine.items.map((i: { name: string }) => i.name)).toEqual(["Squat rack", "Dumbbells 2-40 kg"]);
    // Retired equipment leaves the list.
    await call("PATCH", g(`/equipment/${legPress}`), owner, { status: "retired" });
    expect((await call("GET", g("/equipment"), owner)).json().items.some((i: { id: string }) => i.id === legPress)).toBe(false);
    expect((await call("GET", g("/equipment?status=retired"), owner)).json().items).toHaveLength(1);
  });

  it("the AI program uses what the member's gym has", async () => {
    const r = await call("POST", "/api/v1/me/ai/program", mona, { daysPerWeek: 3, minutesPerSession: 45, goal: "build_muscle", level: "beginner", gymMemberId: monaMemberId });
    expect(r.statusCode).toBe(201);
    const sent = calls.at(-1)!;
    expect(sent.user).toContain("2x Squat rack (barbell)");
    expect(sent.user).toMatch(/\| barbell \|/);
    expect(sent.user).not.toMatch(/\| machine \|/);
    expect((await call("POST", "/api/v1/me/ai/program", stranger, { daysPerWeek: 3, minutesPerSession: 45, goal: "tone", level: "beginner", gymMemberId: monaMemberId })).statusCode).toBe(404);
    expect((await call("POST", "/api/v1/me/ai/program", mona, { daysPerWeek: 3, minutesPerSession: 45, goal: "tone", level: "beginner" })).statusCode).toBe(400);
  });
});
