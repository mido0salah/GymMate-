import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { MemoryStorage } from "../src/lib/storage.js";
import { estimateOneRepMax, newRecords } from "../src/lib/records.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let storage: MemoryStorage;
let me: TestUser, other: TestUser;
const ex: Record<string, string> = {};

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  storage = new MemoryStorage();
  ({ app, db } = await setup({ storage }));
  [me, other] = (await Promise.all([newUser("me"), newUser("other")])) as [TestUser, TestUser];
  const lib = (await call("GET", "/api/v1/exercises", me)).json().items as { id: string; slug: string }[];
  for (const e of lib) ex[e.slug] = e.id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("records (unit)", () => {
  it("Epley estimate only up to 12 reps", () => {
    expect(estimateOneRepMax(100, 1)).toBe(100);
    expect(estimateOneRepMax(100, 10)).toBeCloseTo(133.33, 1);
    expect(estimateOneRepMax(100, 15)).toBeNull();
  });
  it("warm-ups don't count; first time is a baseline", () => {
    const sets = [
      { exerciseId: "b", reps: 5, weightKg: 100, isWarmup: false },
      { exerciseId: "b", reps: 3, weightKg: 140, isWarmup: true },
      { exerciseId: "p", reps: 20, weightKg: null, isWarmup: false },
    ];
    const first = newRecords(sets, new Map());
    expect(first.find((r) => r.kind === "max_weight")).toMatchObject({ value: 100, previous: null });
    expect(first.find((r) => r.kind === "max_reps")).toMatchObject({ exerciseId: "p", value: 20 });
    const again = newRecords(sets, new Map([["b|max_weight", 100], ["b|estimated_1rm", 200], ["b|max_volume", 400], ["p|max_reps", 25]]));
    expect(again.map((r) => r.kind)).toEqual(["max_volume"]);
  });
});

describe("exercise library", () => {
  it("has the app's exercises with camera tracking info, searchable in Arabic", async () => {
    expect(Object.keys(ex).length).toBeGreaterThanOrEqual(60);
    const tracked = (await call("GET", "/api/v1/exercises?tracked=true", me)).json().items;
    expect(tracked).toHaveLength(15);
    expect(tracked.find((e: { slug: string }) => e.slug === "squat")).toMatchObject({ trackedMovement: "squat", cameraView: "side" });
    const ar = (await call("GET", `/api/v1/exercises?q=${encodeURIComponent("بنش")}`, me)).json().items;
    expect(ar.map((e: { slug: string }) => e.slug)).toContain("bench_press");
  });
  it("custom exercises are private to their creator", async () => {
    const r = await call("POST", "/api/v1/exercises", me, { nameEn: "Sled Push", nameAr: "دفع زلاجة", primaryMuscle: "quads", equipment: "other" });
    expect(r.statusCode).toBe(201);
    ex.sled = r.json().id;
    expect((await call("GET", `/api/v1/exercises/${ex.sled}`, other)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/exercises/${ex.sled}`, me)).json().custom).toBe(true);
  });
});

describe("programs", () => {
  let programId: string;
  it("templates can be started; only one program is active", async () => {
    const templates = (await call("GET", "/api/v1/program-templates", me)).json().items;
    expect(templates.length).toBe(3);
    const ppl = templates.find((t: { titleEn: string }) => t.titleEn.startsWith("Push"));
    expect(ppl.days).toHaveLength(3);
    const a = await call("POST", `/api/v1/program-templates/${ppl.id}/copy`, me);
    expect(a.statusCode).toBe(201);
    expect(a.json()).toMatchObject({ isActive: true, source: "self" });
    const b = await call("POST", `/api/v1/program-templates/${templates[0].id}/copy`, me);
    programId = b.json().id;
    const list = (await call("GET", "/api/v1/me/programs", me)).json().items;
    expect(list.filter((p: { isActive: boolean }) => p.isActive)).toHaveLength(1);
    expect(list[0].id).toBe(programId);
  });
  it("custom program: validated, editable with version bump, private", async () => {
    const body = {
      titleEn: "My Plan", titleAr: "خطتي",
      days: [{ titleEn: "Day 1", titleAr: "يوم ١", exercises: [{ exerciseId: ex.bench_press, sets: 4, repsMin: 6, repsMax: 8, weightKg: 60 }] }],
    };
    expect((await call("POST", "/api/v1/me/programs", me, { ...body, days: [{ ...body.days[0], exercises: [{ exerciseId: ex.bench_press, sets: 4, repsMin: 10, repsMax: 6 }] }] })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/me/programs", other, { ...body, days: [{ ...body.days[0], exercises: [{ exerciseId: ex.sled, sets: 3, repsMin: 5, repsMax: 5 }] }] })).statusCode).toBe(400);
    const created = (await call("POST", "/api/v1/me/programs", me, body)).json();
    expect(created.days[0].exercises[0]).toMatchObject({ slug: "bench_press", weightKg: 60 });
    const updated = (await call("PUT", `/api/v1/me/programs/${created.id}`, me, { ...body, titleEn: "My Plan v2" })).json();
    expect(updated).toMatchObject({ version: 2, titleEn: "My Plan v2" });
    expect((await call("GET", `/api/v1/me/programs/${created.id}`, other)).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/me/programs/${created.id}/activate`, me)).statusCode).toBe(204);
    expect((await call("DELETE", `/api/v1/me/programs/${programId}`, other)).statusCode).toBe(404);
  });
});

describe("workout sync", () => {
  const clientId = randomUUID();
  const session = (sets: unknown[]) => ({ startedAt: "2026-12-01T17:00:00Z", endedAt: "2026-12-01T18:05:00Z", perceivedEffort: 8, sets });

  it("saves a workout and reports first PRs as baselines", async () => {
    const r = await call("PUT", `/api/v1/me/workouts/${clientId}`, me, session([
      { exerciseId: ex.bench_press, setIndex: 0, reps: 10, weightKg: 40, isWarmup: true },
      { exerciseId: ex.bench_press, setIndex: 1, reps: 8, weightKg: 70 },
      { exerciseId: ex.bench_press, setIndex: 2, reps: 6, weightKg: 75, ai: { reps: 6, badReps: 1, formScore: 82, confidence: 0.94, model: "mlkit-pose+rules-1" } },
      { exerciseId: ex.push_up, setIndex: 0, reps: 25 },
    ]));
    expect(r.statusCode).toBe(200);
    const body = r.json();
    expect(body.session.sets).toHaveLength(4);
    expect(body.session.sets.find((s: { setIndex: number; exerciseId: string }) => s.setIndex === 2 && s.exerciseId === ex.bench_press).ai).toMatchObject({ formScore: 82, confidence: 0.94 });
    expect(body.newRecords.every((x: { previous: null }) => x.previous === null)).toBe(true);
    expect(body.newRecords.find((x: { kind: string }) => x.kind === "max_weight").value).toBe(75);
  });

  it("re-sending the same session replaces it (no duplicates, PRs recomputed)", async () => {
    const r = await call("PUT", `/api/v1/me/workouts/${clientId}`, me, session([
      { exerciseId: ex.bench_press, setIndex: 1, reps: 8, weightKg: 70 },
      { exerciseId: ex.bench_press, setIndex: 2, reps: 5, weightKg: 80 },
    ]));
    expect(r.json().newRecords.find((x: { kind: string }) => x.kind === "max_weight").value).toBe(80);
    const list = (await call("GET", "/api/v1/me/workouts", me)).json().items;
    expect(list).toHaveLength(1);
    expect(list[0]).toMatchObject({ setCount: 2, volumeKg: 960 });
    const prs = (await call("GET", "/api/v1/me/personal-records", me)).json().items;
    expect(prs.filter((p: { kind: string; exerciseId: string }) => p.kind === "max_reps")).toHaveLength(0);
  });

  it("a later better session is a real PR with the previous value", async () => {
    const r = await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, {
      startedAt: "2026-12-04T17:00:00Z", endedAt: "2026-12-04T18:00:00Z",
      sets: [{ exerciseId: ex.bench_press, setIndex: 0, reps: 5, weightKg: 82.5 }],
    });
    expect(r.json().newRecords.find((x: { kind: string }) => x.kind === "max_weight")).toMatchObject({ value: 82.5, previous: 80 });
    const hist = (await call("GET", `/api/v1/me/progress/exercises/${ex.bench_press}?weeks=52`, me)).json().points;
    expect(hist.map((p: { topWeightKg: number }) => p.topWeightKg)).toEqual([80, 82.5]);
  });

  it("rejects bad input and other people's programs; data is private", async () => {
    expect((await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, session([{ exerciseId: ex.squat, setIndex: 0 }]))).statusCode).toBe(400);
    expect((await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, { ...session([]), endedAt: "2026-11-30T00:00:00Z" })).statusCode).toBe(400);
    expect((await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, me, session([{ exerciseId: ex.squat, setIndex: 0, reps: 5 }, { exerciseId: ex.squat, setIndex: 0, reps: 6 }]))).statusCode).toBe(400);
    const mine = (await call("GET", "/api/v1/me/programs", me)).json().items[0].id;
    expect((await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, other, { ...session([]), programId: mine })).statusCode).toBe(400);
    const id = (await call("GET", "/api/v1/me/workouts", me)).json().items[0].id;
    expect((await call("GET", `/api/v1/me/workouts/${id}`, other)).statusCode).toBe(404);
    expect((await call("DELETE", `/api/v1/me/workouts/${id}`, other)).statusCode).toBe(404);
  });

  it("weekly summary comes from real sessions", async () => {
    const r = (await call("GET", "/api/v1/me/progress/summary?weeks=52", me)).json();
    expect(r.totals.workouts).toBe(2);
    expect(r.totals.volumeKg).toBe(960 + 413);
    expect((await call("GET", "/api/v1/me/progress/summary", other)).json().totals.workouts).toBe(0);
  });
});

describe("measurements and photos", () => {
  it("one entry per day, upserted, validated", async () => {
    expect((await call("PUT", "/api/v1/me/measurements/2026-12-01", me, { weightKg: 82.4, waistCm: 88 })).statusCode).toBe(200);
    expect((await call("PUT", "/api/v1/me/measurements/2026-12-01", me, { weightKg: 82.0 })).json()).toMatchObject({ weightKg: 82, waistCm: null });
    expect((await call("PUT", "/api/v1/me/measurements/2026-12-02", me, { notes: "nothing" })).statusCode).toBe(400);
    expect((await call("PUT", "/api/v1/me/measurements/2099-01-01", me, { weightKg: 80 })).statusCode).toBe(400);
    expect((await call("GET", "/api/v1/me/measurements", me)).json().items).toHaveLength(1);
    expect((await call("GET", "/api/v1/me/measurements", other)).json().items).toHaveLength(0);
  });

  it("photo upload flow: private by default, must actually be uploaded, owner-only", async () => {
    expect((await call("POST", "/api/v1/me/progress-photos", me, { contentType: "application/pdf", bytes: 100, takenOn: "2026-12-01" })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/me/progress-photos", me, { contentType: "image/jpeg", bytes: 50_000_000, takenOn: "2026-12-01" })).statusCode).toBe(400);
    const start = (await call("POST", "/api/v1/me/progress-photos", me, { contentType: "image/jpeg", bytes: 200_000, takenOn: "2026-12-01", pose: "side" })).json();
    expect(start.uploadUrl).toContain(`progress-photos/${me.id}/`);
    expect((await call("POST", `/api/v1/me/progress-photos/${start.id}/complete`, me)).statusCode).toBe(409);
    storage.objects.add(`progress-photos/${me.id}/${start.id}.jpg`);
    const done = (await call("POST", `/api/v1/me/progress-photos/${start.id}/complete`, me)).json();
    expect(done).toMatchObject({ visibility: "private", pose: "side" });
    expect(done.thumbnailUrl).toContain("w=320");
    expect((await call("POST", `/api/v1/me/progress-photos/${start.id}/complete`, other)).statusCode).toBe(404);
    expect((await call("PATCH", `/api/v1/me/progress-photos/${start.id}`, other, { visibility: "public" })).statusCode).toBe(404);
    expect((await call("PATCH", `/api/v1/me/progress-photos/${start.id}`, me, { visibility: "coaches" })).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/me/progress-photos", other)).json().items).toHaveLength(0);
    expect((await call("DELETE", `/api/v1/me/progress-photos/${start.id}`, me)).statusCode).toBe(204);
    expect(storage.objects.size).toBe(0);
  });
});
