import { randomUUID } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type Anthropic from "@anthropic-ai/sdk";
import type { Db } from "../src/db/database.js";
import { AiInvalidOutput, AiRefused, ClaudeModel, type AiModel, type JsonCall } from "../src/ai/model.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let me: TestUser, coach: TestUser;
const calls: JsonCall<unknown>[] = [];
let next: (call: JsonCall<unknown>) => unknown = () => ({});

const fake: AiModel = {
  name: "fake-model",
  async json<T>(call: JsonCall<T>) {
    calls.push(call as JsonCall<unknown>);
    const out = next(call as JsonCall<unknown>);
    if (out instanceof Error) throw out;
    let data: T;
    try {
      data = call.parse(out);
    } catch (e) {
      throw new AiInvalidOutput((e as Error).message);
    }
    return { data, model: "fake-model", inputTokens: 1000, outputTokens: 500 };
  },
};

const meal = (time: string, kcal: number) => ({
  time, name_ar: "فول وبيض", name_en: "Ful and eggs", items: [{ name_ar: "فول", name_en: "Ful", grams: 200 }, { name_ar: "عيش بلدي", name_en: "Baladi bread", grams: 90 }],
  calories: kcal, protein_g: 30, carbs_g: 60, fat_g: 15,
});
const plan = (days: number) => ({
  days: Array.from({ length: days }, (_, i) => ({ day: i + 1, meals: [meal("breakfast", 600), meal("lunch", 800), meal("dinner", 600), meal("snack", 200)] })),
  tips_ar: ["اشرب مية كتير"], tips_en: ["Drink plenty of water"],
});

const call = (method: "GET" | "POST" | "PATCH", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, ai: fake }));
  [me, coach] = (await Promise.all([newUser("me"), newUser("coach")])) as [TestUser, TestUser];
  for (const u of [me, coach]) await call("GET", "/api/v1/me", u);
  await call("PATCH", "/api/v1/me/profile", me, { sex: "male", heightCm: 178, weightKg: 82, goal: "lose_fat", birthDate: "1996-05-01" });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("Claude client (unit, SDK stubbed)", () => {
  const stub = (response: unknown, seen: unknown[] = []) =>
    ({ beta: { messages: { create: async (body: unknown) => (seen.push(body), response) } } }) as unknown as Anthropic;
  const base = { system: "s", user: "u", schema: { type: "object" }, parse: (v: unknown) => v as { a: number }, maxTokens: 1000, effort: "low" as const };

  it("asks for structured JSON with the refusal fallback and parses the answer", async () => {
    const seen: Record<string, unknown>[] = [];
    const m = new ClaudeModel("k".repeat(20), "claude-opus-5-5", stub({ stop_reason: "end_turn", model: "claude-opus-5-5", content: [{ type: "thinking", thinking: "" }, { type: "text", text: '{"a":1}' }], usage: { input_tokens: 10, output_tokens: 5 } }, seen));
    expect(await m.json(base)).toEqual({ data: { a: 1 }, model: "claude-opus-5-5", inputTokens: 10, outputTokens: 5 });
    expect(seen[0]).toMatchObject({
      model: "claude-opus-5-5", max_tokens: 1000, output_config: { effort: "low", format: { type: "json_schema", schema: { type: "object" } } },
      betas: ["server-side-fallback-2026-07-01"], fallbacks: "default",
    });
    expect(seen[0]).not.toHaveProperty("thinking");
  });

  it("maps refusals, cut-offs and bad JSON to typed errors", async () => {
    const usage = { input_tokens: 1, output_tokens: 1 };
    await expect(new ClaudeModel("k".repeat(20), "m", stub({ stop_reason: "refusal", stop_details: { category: "bio" }, content: [], usage })).json(base)).rejects.toBeInstanceOf(AiRefused);
    await expect(new ClaudeModel("k".repeat(20), "m", stub({ stop_reason: "max_tokens", content: [], usage })).json(base)).rejects.toBeInstanceOf(AiInvalidOutput);
    await expect(new ClaudeModel("k".repeat(20), "m", stub({ stop_reason: "end_turn", content: [{ type: "text", text: "nope" }], usage })).json(base)).rejects.toBeInstanceOf(AiInvalidOutput);
    const strict = { ...base, parse: () => { throw new Error("shape"); } };
    await expect(new ClaudeModel("k".repeat(20), "m", stub({ stop_reason: "end_turn", content: [{ type: "text", text: "{}" }], usage })).json(strict)).rejects.toBeInstanceOf(AiInvalidOutput);
  });
});

describe("AI meal plan", () => {
  it("builds a plan for my targets, with my profile, and keeps the latest", async () => {
    next = () => plan(3);
    const r = await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70, avoid: "fish" });
    expect(r.statusCode).toBe(201);
    const body = r.json();
    expect(body.plan.days).toHaveLength(3);
    expect(body.dayTotals[0]).toEqual({ day: 1, calories: 2200, proteinG: 120, carbsG: 240, fatG: 60 });
    const sent = calls.at(-1)!;
    expect(sent.user).toContain("2200 kcal");
    expect(sent.user).toContain("Avoid: fish");
    expect(sent.user).toContain("goal: lose_fat");
    expect(sent.user).toContain("<user_input>");
    expect(sent.system).toMatch(/not medical care/);
    expect(sent.effort).toBe("low");
    expect((await call("GET", "/api/v1/me/ai/meal-plans/latest", me)).json().plan.id).toBe(body.id);
    expect((await call("GET", "/api/v1/me/ai/meal-plans/latest", coach)).json().plan).toBeNull();
  });

  it("rejects unsafe targets before calling the model", async () => {
    const n = calls.length;
    expect((await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 800, proteinG: 60, carbsG: 50, fatG: 20 })).statusCode).toBe(400);
    expect(calls.length).toBe(n);
  });

  it("a wrong number of days is an unusable answer (502), logged", async () => {
    next = () => plan(2);
    const r = await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70, days: 3 });
    expect(r.statusCode).toBe(502);
    expect(r.json().error.code).toBe("ai_failed");
  });

  it("refusals are a clear 422; the daily limit is a 429", async () => {
    next = () => new AiRefused("bio");
    expect((await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70 })).json().error.code).toBe("ai_refused");
    next = () => plan(3);
    // ok + invalid count; refused doesn't. Limit in tests is 10 (config default).
    for (let i = 0; i < 8; i++) expect((await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70 })).statusCode).toBe(201);
    const limited = await call("POST", "/api/v1/me/ai/meal-plan", me, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70 });
    expect(limited.statusCode).toBe(429);
    expect(limited.json().error.code).toBe("ai_limit");
    const usage = (await call("GET", "/api/v1/me/ai/usage", me)).json();
    expect(usage).toMatchObject({ limit: 10, available: true, used: { meal_plan: 10 } });
    const logged = await db.selectFrom("ai_requests").select(["status"]).where("user_id", "=", me.id).execute();
    expect(logged.map((l) => l.status).sort()).toEqual(["invalid", "limited", "ok", "ok", "ok", "ok", "ok", "ok", "ok", "ok", "ok", "refused"]);
  });

  it("an admin can switch the feature off with its flag", async () => {
    await db.updateTable("feature_flags").set({ enabled: false }).where("key", "=", "ai.nutrition").execute();
    expect((await call("POST", "/api/v1/me/ai/meal-plan", coach, { calories: 2200, proteinG: 160, carbsG: 220, fatG: 70 })).statusCode).toBe(403);
    await db.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "ai.nutrition").execute();
  });
});

describe("AI program", () => {
  it("creates a program from library exercises only, clamping numbers", async () => {
    next = () => ({
      title_en: "Fat loss 3-day", title_ar: "تخسيس ٣ أيام",
      days: [
        { title_en: "Full body A", title_ar: "جسم كامل أ", exercises: [
          { slug: "squat", sets: 3, reps_min: 8, reps_max: 12, rest_seconds: 90, notes: "Slow down" },
          { slug: "made_up_move", sets: 3, reps_min: 8, reps_max: 12, rest_seconds: 90, notes: "" },
          { slug: "push_up", sets: 40, reps_min: 15, reps_max: 5, rest_seconds: 5, notes: "" },
        ] },
        { title_en: "Nothing real", title_ar: "مفيش", exercises: [{ slug: "nope", sets: 3, reps_min: 8, reps_max: 12, rest_seconds: 90, notes: "" }] },
      ],
      why_en: "Simple full-body work.", why_ar: "تمارين بسيطة للجسم كله.",
    });
    const r = await call("POST", "/api/v1/me/ai/program", me, { daysPerWeek: 3, minutesPerSession: 45, equipment: ["bodyweight", "barbell", "dumbbell"], goal: "lose_fat", level: "beginner" });
    expect(r.statusCode).toBe(201);
    const p = r.json();
    expect(p).toMatchObject({ source: "ai", titleEn: "Fat loss 3-day", level: "beginner", goal: "lose_fat", whyAr: "تمارين بسيطة للجسم كله." });
    expect(p.days).toHaveLength(1);
    expect(p.days[0].exercises.map((e: { slug: string }) => e.slug)).toEqual(["squat", "push_up"]);
    expect(p.days[0].exercises[1]).toMatchObject({ sets: 8, repsMin: 15, repsMax: 15, restSeconds: 30 });
    const sent = calls.at(-1)!;
    expect(sent.user).toMatch(/squat \| /);
    expect(sent.user).not.toMatch(/\| machine \|/);
    expect((await call("GET", "/api/v1/me/programs", me)).json().items.some((x: { id: string }) => x.id === p.id)).toBe(true);
  });

  it("all-unknown exercises is an unusable answer", async () => {
    next = () => ({ title_en: "x x", title_ar: "x x", days: [{ title_en: "a", title_ar: "a", exercises: [{ slug: "nope", sets: 3, reps_min: 8, reps_max: 12, rest_seconds: 90, notes: "" }] }], why_en: "", why_ar: "" });
    expect((await call("POST", "/api/v1/me/ai/program", me, { daysPerWeek: 2, minutesPerSession: 30, equipment: ["bodyweight"], goal: "tone", level: "beginner" })).statusCode).toBe(502);
  });
});

describe("AI questions", () => {
  it("answers in the user's language and says when to see a professional", async () => {
    next = () => ({ answer: "ابدأ بأوزان خفيفة وزوّد تدريجي.", see_professional: false });
    const r = await call("POST", "/api/v1/me/ai/ask", coach, { question: "ازاي ابدأ سكوات؟", lang: "ar" });
    expect(r.json()).toEqual({ answer: "ابدأ بأوزان خفيفة وزوّد تدريجي.", seeProfessional: false });
    expect(calls.at(-1)!.system).toContain("Egyptian Arabic");
  });

  it("without a model the features answer 503", async () => {
    const off = await setup({ jobs: false, ai: null });
    const u = await newUser("x");
    const r = await off.app.inject({ method: "POST", url: "/api/v1/me/ai/ask", headers: u.auth, payload: { question: "hello there" } });
    expect(r.statusCode).toBe(503);
    expect(r.json().error.code).toBe("ai_unavailable");
    await off.app.close();
    await off.db.destroy();
    // setup() reset the shared test database; rebuild ours for the next tests.
    ({ app, db } = await setup({ jobs: false, ai: fake }));
    [me, coach] = (await Promise.all([newUser("me"), newUser("coach")])) as [TestUser, TestUser];
    for (const u2 of [me, coach]) await call("GET", "/api/v1/me", u2);
  });
});

describe("camera form sessions", () => {
  it("saves summaries idempotently; coaches with an active link can read them", async () => {
    const body = { clientId: randomUUID(), movement: "squat", reps: 12, badReps: 3, avgConfidence: 0.87, durationS: 95, issues: [{ code: "knees_in", count: 2 }, { code: "not_deep", count: 1 }], model: "mlkit-pose+rules-1" };
    const r = await call("POST", "/api/v1/me/form-sessions", me, body);
    expect(r.statusCode).toBe(201);
    expect((await call("POST", "/api/v1/me/form-sessions", me, body)).statusCode).toBe(200);
    expect((await call("POST", "/api/v1/me/form-sessions", me, { ...body, clientId: randomUUID(), badReps: 20 })).statusCode).toBe(400);
    const list = (await call("GET", "/api/v1/me/form-sessions", me)).json().items;
    expect(list).toHaveLength(1);
    expect(list[0]).toMatchObject({ reps: 12, badReps: 3, avgConfidence: 0.87, issues: [{ code: "knees_in", count: 2 }, { code: "not_deep", count: 1 }] });
    expect((await call("GET", `/api/v1/coach/clients/${me.id}/form-sessions`, coach)).statusCode).toBe(404);
  });
});
