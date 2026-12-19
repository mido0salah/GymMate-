import { randomUUID } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { AiInvalidOutput, type AiModel, type JsonCall } from "../src/ai/model.js";
import { localDate, addDays } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

// Food diary, water, AI food estimate and "last time" sets.

let app: FastifyInstance;
let db: Db;
let me: TestUser, coach: TestUser, stranger: TestUser;
const ex: Record<string, string> = {};
let next: (call: JsonCall<unknown>) => unknown = () => ({});
const calls: JsonCall<unknown>[] = [];

const fake: AiModel = {
  name: "fake-model",
  async json<T>(call: JsonCall<T>) {
    calls.push(call as JsonCall<unknown>);
    let data: T;
    try {
      data = call.parse(next(call as JsonCall<unknown>));
    } catch (e) {
      throw new AiInvalidOutput((e as Error).message);
    }
    return { data, model: "fake-model", inputTokens: 100, outputTokens: 50 };
  },
};

const call = (method: "GET" | "POST" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, ai: fake }));
  [me, coach, stranger] = (await Promise.all([newUser("me"), newUser("coach"), newUser("stranger")])) as [TestUser, TestUser, TestUser];
  for (const u of [me, coach, stranger]) await call("GET", "/api/v1/me", u);
  await db.insertInto("coach_clients").values({ coach_user_id: coach.id, client_user_id: me.id, status: "active", mode: "online", source: "request", started_at: new Date() }).execute();
  const lib = (await call("GET", "/api/v1/exercises", me)).json().items as { id: string; slug: string }[];
  for (const e of lib) ex[e.slug] = e.id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("food diary", () => {
  const today = localDate();
  const ful = { clientId: randomUUID(), date: today, meal: "breakfast", name: "فول", foodId: "ful", grams: 200, calories: 220, proteinG: 15.2, carbsG: 30, fatG: 4, source: "list" };

  it("adds foods once per clientId and totals the day", async () => {
    const a = await call("POST", "/api/v1/me/food-log", me, ful);
    expect(a.statusCode).toBe(201);
    const again = await call("POST", "/api/v1/me/food-log", me, ful);
    expect(again.statusCode).toBe(200);
    expect(again.json().id).toBe(a.json().id);
    await call("POST", "/api/v1/me/food-log", me, { clientId: randomUUID(), date: today, meal: "lunch", name: "Koshari", calories: 700.4, proteinG: 20, carbsG: 120, fatG: 15, source: "ai" });
    const day = (await call("GET", `/api/v1/me/food-log?date=${today}`, me)).json();
    expect(day.entries).toHaveLength(2);
    expect(day.totals).toEqual({ calories: 920, proteinG: 35.2, carbsG: 150, fatG: 19 });
  });

  it("keeps water per day and the coach can read but not write", async () => {
    expect((await call("PUT", "/api/v1/me/water", me, { date: today, ml: 1500 })).json()).toEqual({ date: today, ml: 1500 });
    await call("PUT", "/api/v1/me/water", me, { date: today, ml: 2000 });
    const coachView = await call("GET", `/api/v1/coach/clients/${me.id}/food-log?date=${today}`, coach);
    expect(coachView.statusCode).toBe(200);
    expect(coachView.json()).toMatchObject({ waterMl: 2000, totals: { calories: 920 } });
    expect((await call("POST", `/api/v1/coach/clients/${me.id}/food-log`, coach, { ...ful, clientId: randomUUID() })).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/coach/clients/${me.id}/food-log`, stranger)).statusCode).toBe(404);
  });

  it("summarises the last days, with empty days as zero", async () => {
    const s = (await call("GET", "/api/v1/me/food-log/summary?days=3", me)).json();
    expect(s.items.map((x: { date: string }) => x.date)).toEqual([addDays(today, -2), addDays(today, -1), today]);
    expect(s.items[2]).toMatchObject({ entries: 2, calories: 920, waterMl: 2000 });
    expect(s.items[0]).toMatchObject({ entries: 0, calories: 0, waterMl: 0 });
  });

  it("rejects far-future dates and only deletes my own entries", async () => {
    expect((await call("POST", "/api/v1/me/food-log", me, { ...ful, clientId: randomUUID(), date: addDays(today, 5) })).statusCode).toBe(400);
    const id = (await call("GET", `/api/v1/me/food-log?date=${today}`, me)).json().entries[0].id;
    expect((await call("DELETE", `/api/v1/me/food-log/${id}`, stranger)).statusCode).toBe(404);
    expect((await call("DELETE", `/api/v1/me/food-log/${id}`, me)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/me/food-log?date=${today}`, me)).json().entries).toHaveLength(1);
  });

  it("is part of the data export", async () => {
    const data = (await call("GET", "/api/v1/me/export", me)).json();
    expect(data.foodLog).toHaveLength(1);
    expect(data.water).toHaveLength(1);
  });
});

describe("AI food estimate", () => {
  it("splits an Egyptian meal into foods with macros", async () => {
    next = () => ({
      items: [
        { name_ar: "كشري", name_en: "Koshari", grams: 350, calories: 610.6, protein_g: 18.26, carbs_g: 110, fat_g: 11 },
        { name_ar: "عصير قصب", name_en: "Sugarcane juice", grams: 250, calories: 180, protein_g: 0, carbs_g: 45, fat_g: 0 },
      ],
      note_ar: "تقدير تقريبي", note_en: "A rough estimate",
    });
    const r = await call("POST", "/api/v1/me/ai/food-estimate", me, { text: "طبق كشري صغير وكوباية عصير قصب" });
    expect(r.statusCode).toBe(200);
    expect(r.json().items[0]).toEqual({ nameAr: "كشري", nameEn: "Koshari", grams: 350, calories: 611, proteinG: 18.3, carbsG: 110, fatG: 11 });
    expect(calls.at(-1)!.user).toContain("كشري");
  });

  it("reports an unusable answer", async () => {
    next = () => ({ items: [], note_ar: "", note_en: "" });
    expect((await call("POST", "/api/v1/me/ai/food-estimate", me, { text: "شاورما" })).statusCode).toBe(502);
  });
});

describe("last sets", () => {
  it("returns the working sets of the latest workout with each exercise", async () => {
    const put = (startedAt: string, sets: unknown[]) =>
      call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, { startedAt, endedAt: startedAt.replace("T17", "T18"), sets });
    await put("2026-12-01T17:00:00Z", [{ exerciseId: ex.bench_press, setIndex: 0, reps: 8, weightKg: 60 }]);
    await put("2026-12-04T17:00:00Z", [
      { exerciseId: ex.bench_press, setIndex: 0, reps: 10, weightKg: 40, isWarmup: true },
      { exerciseId: ex.bench_press, setIndex: 1, reps: 8, weightKg: 62.5 },
      { exerciseId: ex.bench_press, setIndex: 2, reps: 7, weightKg: 62.5 },
    ]);
    const r = await call("GET", `/api/v1/me/workouts/last-sets?exerciseIds=${ex.bench_press},${ex.squat}`, me);
    expect(r.statusCode).toBe(200);
    expect(r.json().items).toEqual([
      { exerciseId: ex.bench_press, date: "2026-12-04T17:00:00.000Z", sets: [{ reps: 8, weightKg: 62.5 }, { reps: 7, weightKg: 62.5 }] },
    ]);
    expect((await call("GET", `/api/v1/me/workouts/last-sets?exerciseIds=nope`, me)).statusCode).toBe(400);
  });
});

describe("progress report", () => {
  it("sums training, new records, weight and food for the period, for me and my coach", async () => {
    const t = localDate();
    await call("PUT", `/api/v1/me/measurements/${addDays(t, -5)}`, me, { weightKg: 82 });
    await call("PUT", `/api/v1/me/measurements/${t}`, me, { weightKg: 80.5 });
    const start = new Date(Date.now() - 3 * 3600_000);
    await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, {
      startedAt: start.toISOString(), endedAt: new Date(start.getTime() + 50 * 60_000).toISOString(),
      sets: [{ exerciseId: ex.squat, setIndex: 0, reps: 5, weightKg: 100 }, { exerciseId: ex.squat, setIndex: 1, reps: 5, weightKg: 100 }],
    });
    const r = await call("GET", "/api/v1/me/report?days=7", me);
    expect(r.statusCode).toBe(200);
    const b = r.json();
    expect(b).toMatchObject({ days: 7, to: t, workouts: 1, minutes: 50, volumeKg: 1000, weight: { start: 82, end: 80.5, change: -1.5 } });
    expect(b.records.map((x: { nameEn: string }) => x.nameEn)).toContain("Squat");
    expect(b.food).toMatchObject({ loggedDays: 1, avgCalories: 700 });
    const c = await call("GET", `/api/v1/coach/clients/${me.id}/report?days=7`, coach);
    expect(c.json().workouts).toBe(1);
    expect((await call("GET", `/api/v1/coach/clients/${me.id}/report`, stranger)).statusCode).toBe(404);
  });
});

describe("coach AI program", () => {
  it("drafts a program for a client into the coach library", async () => {
    await call("PUT", "/api/v1/coach/profile", coach, { displayName: "Coach Karim", specialties: ["strength"], modes: ["online"] });
    next = (c) => {
      expect(c.user).toContain("Goal: build_muscle");
      return {
        title_en: "Upper Lower", title_ar: "علوي سفلي", why_en: "Balanced.", why_ar: "متوازن.",
        days: [{ title_en: "Lower", title_ar: "سفلي", exercises: [{ slug: "squat", sets: 3, reps_min: 6, reps_max: 8, rest_seconds: 120, notes: "" }, { slug: "made_up", sets: 3, reps_min: 6, reps_max: 8, rest_seconds: 120, notes: "" }] }],
      };
    };
    const body = { daysPerWeek: 2, minutesPerSession: 45, equipment: ["barbell", "dumbbell", "bodyweight", "machine"], goal: "build_muscle", level: "beginner", clientId: me.id };
    expect((await call("POST", "/api/v1/coach/ai/program", stranger, body)).statusCode).toBe(404);
    expect((await call("POST", "/api/v1/coach/ai/program", coach, { ...body, clientId: stranger.id })).statusCode).toBe(404);
    const r = await call("POST", "/api/v1/coach/ai/program", coach, body);
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ titleEn: "Upper Lower", dayCount: 1 });
    const lib = (await call("GET", `/api/v1/coach/library/${r.json().id}`, coach)).json();
    expect(lib.days[0].exercises).toHaveLength(1);
  });
});

describe("muscle map and food photos", () => {
  it("counts working sets per muscle in the window", async () => {
    const r = (await call("GET", "/api/v1/me/muscles?days=7", me)).json();
    const quads = r.items.find((x: { muscle: string }) => x.muscle === "quads");
    expect(quads.sets).toBeGreaterThanOrEqual(2);
    expect((await call("GET", `/api/v1/coach/clients/${me.id}/muscles`, coach)).statusCode).toBe(200);
  });

  it("sends the photo to the model and returns foods", async () => {
    next = (c) => {
      expect(c.image).toEqual({ mediaType: "image/jpeg", data: "A".repeat(200) });
      return { items: [{ name_ar: "كشري", name_en: "Koshari", grams: 400, calories: 700, protein_g: 20, carbs_g: 120, fat_g: 15 }], note_ar: "", note_en: "" };
    };
    const r = await call("POST", "/api/v1/me/ai/food-photo", me, { mediaType: "image/jpeg", imageBase64: "A".repeat(200) });
    expect(r.statusCode).toBe(200);
    expect(r.json().items[0]).toMatchObject({ nameEn: "Koshari", calories: 700 });
    expect((await call("POST", "/api/v1/me/ai/food-photo", me, { mediaType: "image/gif", imageBase64: "A".repeat(200) })).statusCode).toBe(400);
  });
});
