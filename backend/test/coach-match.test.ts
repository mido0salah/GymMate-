import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { scoreCoach } from "../src/services/coach-match.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

// Coach matching with reasons, and sponsored listings that stay apart from it.

let app: FastifyInstance;
let db: Db;
let fatCoach: TestUser, muscleCoach: TestUser, womenCoach: TestUser, fullCoach: TestUser, nour: TestUser, admin: TestUser, plain: TestUser;
const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const today = localDate("Africa/Cairo");

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [fatCoach, muscleCoach, womenCoach, fullCoach, nour, admin, plain] = (await Promise.all(["fat", "muscle", "women", "full", "nour", "admin", "plain"].map(newUser))) as TestUser[] as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [fatCoach, muscleCoach, womenCoach, fullCoach, nour, admin, plain]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  const coaches: [TestUser, string, string[], string[], number, number][] = [
    [fatCoach, "Fat Loss Fady", ["fat_loss", "nutrition", "beginners"], ["ar"], 1, 800],
    [muscleCoach, "Muscle Mido", ["muscle_gain", "bodybuilding"], ["ar", "en"], 10, 1200],
    [womenCoach, "Coach Hana", ["women", "fat_loss"], ["en"], 10, 2500],
    [fullCoach, "Full Farid", ["fat_loss", "nutrition", "beginners"], ["ar"], 1, 500],
  ];
  for (const [c, name, specialties, languages, maxClients, price] of coaches) {
    expect((await call("PUT", "/api/v1/coach/profile", c, { displayName: name, bio: "Years of online coaching for busy people in Cairo and Giza.", specialties, languages, modes: ["online"], maxClients })).statusCode).toBe(200);
    await call("POST", "/api/v1/coach/profile/publish", c, { published: true });
    await call("POST", "/api/v1/coach/packages", c, { titleEn: "Monthly", titleAr: "شهري", durationDays: 30, price });
  }
  await db.updateTable("coach_profiles").set({ verified_at: new Date() }).where("user_id", "=", fatCoach.id).execute();
  // Farid is full: one active client and a limit of one.
  await db.insertInto("coach_clients").values({ coach_user_id: fullCoach.id, client_user_id: plain.id, mode: "online", source: "request", status: "active", started_at: new Date() }).execute();
  await db.updateTable("profiles").set({ goal: "lose_fat", experience: "beginner", sex: "female", language: "ar" }).where("user_id", "=", nour.id).execute();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("scoring", () => {
  it("gives points only with a reason, and never for being sponsored", () => {
    const m = { goal: "build_muscle" as const, experience: "advanced" as const, sex: "male" as const, language: "en" as const, city: "Cairo" };
    const r = scoreCoach(m, { specialties: ["strength", "powerlifting"], languages: ["en"], modes: ["in_gym"], city: "cairo", verified: true, ratingAvg: 4.6, ratingCount: 12, yearsExperience: 8, fromPrice: 900 }, { maxPrice: 1000 });
    expect(r.reasons.map((x) => x.code)).toEqual(["goal", "advanced", "language", "city", "verified", "rating", "experience", "budget"]);
    expect(r.score).toBeLessThanOrEqual(100);
    const none = scoreCoach({ goal: null, experience: null, sex: null, language: "ar", city: null }, { specialties: [], languages: ["en"], modes: ["online"], city: "", verified: false, ratingAvg: 5, ratingCount: 1, yearsExperience: 0, fromPrice: null });
    expect(none).toEqual({ score: 0, reasons: [] });
  });
});

describe("matching", () => {
  it("ranks by the member's goal and says why, leaving out full coaches", async () => {
    const r = await call("GET", "/api/v1/coaches/match", nour);
    expect(r.statusCode).toBe(200);
    const b = r.json();
    expect(b.basedOn).toMatchObject({ goal: "lose_fat", experience: "beginner", language: "ar" });
    expect(b.missing).toEqual([]);
    const names = b.items.map((x: { coach: { displayName: string } }) => x.coach.displayName);
    expect(names[0]).toBe("Fat Loss Fady");
    expect(names).not.toContain("Full Farid");
    expect(b.items[0].reasons.map((x: { code: string }) => x.code)).toEqual(["goal", "beginners", "language", "verified"]);
    expect(b.items[0].fromPrice).toBe(800);
    expect(names.indexOf("Coach Hana")).toBeLessThan(names.indexOf("Muscle Mido"));
    expect(b.sponsored).toEqual([]);
  });

  it("keeps to the budget, and says what the profile is missing", async () => {
    const r = (await call("GET", "/api/v1/coaches/match?maxPrice=1000", nour)).json();
    expect(r.items.map((x: { coach: { displayName: string } }) => x.coach.displayName)).toEqual(["Fat Loss Fady"]);
    expect(r.items[0].reasons.at(-1)).toEqual({ code: "budget", price: 800 });
    expect((await call("GET", "/api/v1/coaches/match", plain)).json().missing).toEqual(["goal", "experience"]);
  });

  it("leaves out coaches the member already has", async () => {
    await call("POST", `/api/v1/coaches/${fatCoach.id}/request`, nour, { mode: "online" });
    const names = (await call("GET", "/api/v1/coaches/match", nour)).json().items.map((x: { coach: { displayName: string } }) => x.coach.displayName);
    expect(names).not.toContain("Fat Loss Fady");
  });
});

describe("sponsored listings", () => {
  it("only admins sell them, with checks", async () => {
    const body = { coachUserId: muscleCoach.id, startsOn: today, endsOn: addDays(today, 30), amount: 1500, note: "January promo" };
    expect((await call("POST", "/api/v1/admin/featured-coaches", nour, body)).statusCode).toBe(403);
    expect((await call("POST", "/api/v1/admin/featured-coaches", admin, { ...body, endsOn: addDays(today, -1) })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/admin/featured-coaches", admin, { ...body, endsOn: addDays(today, 400) })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/admin/featured-coaches", admin, { ...body, coachUserId: nour.id })).statusCode).toBe(404);
    const r = await call("POST", "/api/v1/admin/featured-coaches", admin, body);
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ coachName: "Muscle Mido", amount: 1500, live: true, status: "active" });
    const audit = await db.selectFrom("audit_logs").select("action").where("action", "=", "featured_coach.created").execute();
    expect(audit).toHaveLength(1);
  });

  it("show apart from the matches and don't change their order", async () => {
    const before = (await call("GET", "/api/v1/coaches/match", plain)).json();
    expect(before.sponsored.map((x: { coach: { displayName: string } }) => x.coach.displayName)).toEqual(["Muscle Mido"]);
    expect(before.items.find((x: { coach: { displayName: string } }) => x.coach.displayName === "Muscle Mido").reasons.some((x: { code: string }) => x.code === "sponsored")).toBe(false);
    // Mido can't see his own ad.
    expect((await call("GET", "/api/v1/coaches/match", muscleCoach)).json().sponsored).toEqual([]);
  });

  it("can be ended early, and then stop showing", async () => {
    const [l] = (await call("GET", "/api/v1/admin/featured-coaches", admin)).json().items;
    expect((await call("POST", `/api/v1/admin/featured-coaches/${l.id}/end`, admin)).json()).toMatchObject({ status: "ended", live: false });
    expect((await call("GET", "/api/v1/coaches/match", plain)).json().sponsored).toEqual([]);
  });
});
