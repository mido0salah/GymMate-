import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, sara: TestUser, omar: TestUser, stranger: TestUser;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url: `/api/v1${url}`, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

const item = (foodId: string, grams: number, kcal: number, protein: number, carbs: number, fat: number) => ({ foodId, nameEn: foodId, nameAr: foodId, grams, kcal, protein, carbs, fat });
const plan = (title = "Cut 1800") => ({
  title, kcal: 1800, proteinG: 160, carbsG: 150, fatG: 60, waterL: 3, notes: "No sugar",
  meals: [
    { name: "Breakfast", time: "09:00", items: [item("eggs", 100, 155, 13, 1.1, 11), item("baladi_bread", 90, 290, 8, 50, 1.4)] },
    { name: "Lunch", time: "15:00", items: [item("chicken_breast", 200, 330, 62, 0, 7.2), item("white_rice", 200, 250, 5.4, 56, 0.6)] },
    { name: "Dinner", items: [item("cottage", 150, 140, 16.5, 5.1, 6.5)] },
  ],
});

beforeAll(async () => {
  ({ app, db } = await setup());
  [coach, sara, omar, stranger] = (await Promise.all([newUser("coach"), newUser("sara"), newUser("omar"), newUser("stranger")])) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, sara, omar, stranger]) await call("GET", "/me", u);
  await call("PATCH", "/me/profile", sara, { displayName: "Sara", sex: "female", birthDate: "1998-03-10", heightCm: 165, weightKg: 70, goal: "lose_fat", activityLevel: "moderate" });
  await call("PUT", "/coach/profile", coach, { displayName: "Coach Mona", modes: ["online"] });
  for (const u of [sara, omar]) {
    const id = (await call("POST", "/coach/clients/invite", coach, { email: u.email, mode: "online" })).json().id;
    await call("POST", `/me/coaches/${id}/respond`, u, { accept: true });
  }
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("coach meal plans", () => {
  let planId: string;
  it("the coach sees the client's basics to set targets", async () => {
    const b = await call("GET", `/coach/clients/${sara.id}/basics`, coach);
    expect(b.json()).toMatchObject({ sex: "female", heightCm: 165, weightKg: 70, goal: "lose_fat", activityLevel: "moderate" });
    expect(b.json().age).toBeGreaterThan(20);
    expect((await call("GET", `/coach/clients/${sara.id}/basics`, stranger)).statusCode).toBe(404);
  });

  it("writes a plan, totals the meals, and the client sees it", async () => {
    expect((await call("GET", "/me/meal-plan", sara)).json().plan).toBeNull();
    const c = await call("POST", `/coach/clients/${sara.id}/meal-plans`, coach, plan());
    expect(c.statusCode).toBe(201);
    planId = c.json().id;
    expect(c.json().planned).toEqual({ kcal: 1165, protein: 104.9, carbs: 112.2, fat: 26.7 });
    expect((await call("POST", `/coach/clients/${stranger.id}/meal-plans`, coach, plan())).statusCode).toBe(404);
    expect((await call("POST", `/coach/clients/${sara.id}/meal-plans`, coach, { ...plan(), meals: [] })).statusCode).toBe(400);
    const mine = (await call("GET", "/me/meal-plan", sara)).json();
    expect(mine.plan).toMatchObject({ id: planId, title: "Cut 1800", kcal: 1800, waterL: 3, coachName: "Coach Mona" });
    expect(mine.plan.meals[0].items[0].foodId).toBe("eggs");
    expect(mine.eatenToday).toEqual([]);
  });

  it("the client ticks meals and the coach sees adherence", async () => {
    expect((await call("PUT", `/me/meal-plan/checks/${today}`, sara, { mealIndex: 0, eaten: true })).json().eaten).toEqual([0]);
    expect((await call("PUT", `/me/meal-plan/checks/${today}`, sara, { mealIndex: 1, eaten: true })).json().eaten).toEqual([0, 1]);
    expect((await call("PUT", `/me/meal-plan/checks/${today}`, sara, { mealIndex: 0, eaten: true })).json().eaten).toEqual([0, 1]);
    expect((await call("PUT", `/me/meal-plan/checks/${today}`, sara, { mealIndex: 5, eaten: true })).statusCode).toBe(400);
    expect((await call("PUT", `/me/meal-plan/checks/${addDays(today, 1)}`, sara, { mealIndex: 0, eaten: true })).statusCode).toBe(400);
    expect((await call("PUT", `/me/meal-plan/checks/${today}`, omar, { mealIndex: 0, eaten: true })).statusCode).toBe(404);
    const c = (await call("GET", `/coach/clients/${sara.id}/meal-plans`, coach)).json();
    expect(c.items).toHaveLength(1);
    expect(c.adherence).toMatchObject({ pct: 67 });
    expect(c.adherence.days[0]).toEqual({ date: today, eaten: 2, meals: 3 });
    const r = (await call("GET", "/coach/roster", coach)).json().items.find((x: { clientUserId: string }) => x.clientUserId === sara.id);
    expect(r).toMatchObject({ mealPlanTitle: "Cut 1800", nutritionPct: 67 });
  });

  it("updating bumps the version and drops ticks for removed meals", async () => {
    const two = { ...plan("Cut v2"), meals: plan().meals.slice(0, 1) };
    const u = await call("PUT", `/coach/clients/${sara.id}/meal-plans/${planId}`, coach, two);
    expect(u.json()).toMatchObject({ version: 2, title: "Cut v2" });
    expect((await call("GET", "/me/meal-plan", sara)).json().eatenToday).toEqual([0]);
    expect((await call("PUT", `/coach/clients/${sara.id}/meal-plans/${planId}`, stranger, two)).statusCode).toBe(404);
  });

  it("library: save, assign to many, a new plan replaces the old one", async () => {
    const s = await call("POST", `/coach/clients/${sara.id}/meal-plans/${planId}/save-to-library`, coach);
    expect(s.statusCode).toBe(201);
    const lib = (await call("POST", "/coach/meal-library", coach, plan("Bulk 2800"))).json();
    expect((await call("GET", "/coach/meal-library", coach)).json().items).toHaveLength(2);
    expect((await call("POST", `/coach/meal-library/${lib.id}/assign`, coach, { clientIds: [sara.id, stranger.id] })).statusCode).toBe(400);
    const a = await call("POST", `/coach/meal-library/${lib.id}/assign`, coach, { clientIds: [sara.id, omar.id] });
    expect(a.json().assigned).toHaveLength(2);
    expect((await call("GET", "/me/meal-plan", omar)).json().plan.title).toBe("Bulk 2800");
    const c = (await call("GET", `/coach/clients/${sara.id}/meal-plans`, coach)).json();
    expect(c.items.map((p: { title: string; isActive: boolean }) => [p.title, p.isActive])).toEqual([["Bulk 2800", true], ["Cut v2", false]]);
    expect((await call("GET", "/coach/meal-library", coach)).json().items.find((x: { id: string }) => x.id === lib.id).timesAssigned).toBe(2);
    expect((await call("DELETE", `/coach/meal-library/${lib.id}`, stranger)).statusCode).toBe(404);
    expect((await call("DELETE", `/coach/meal-library/${lib.id}`, coach)).statusCode).toBe(204);
  });

  it("ending the coaching hides the plan from the client", async () => {
    const link = (await call("GET", "/me/coaches", omar)).json().items[0].id;
    await call("POST", `/me/coaches/${link}/end`, omar);
    expect((await call("GET", "/me/meal-plan", omar)).json().plan).toBeNull();
    expect((await call("GET", `/coach/clients/${omar.id}/meal-plans`, coach)).statusCode).toBe(404);
    expect(JSON.stringify((await call("GET", "/me/export", sara)).json().coachMealPlans)).toContain("Bulk 2800");
  });
});
