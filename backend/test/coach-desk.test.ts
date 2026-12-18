import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { randomUUID } from "node:crypto";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { weekStartSaturday } from "../src/services/coaching.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, sara: TestUser, omar: TestUser, stranger: TestUser;
let bench: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url: `/api/v1${url}`, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

const program = (title: string) => ({
  titleEn: title, titleAr: title, days: [
    { titleEn: "A", titleAr: "أ", exercises: [{ exerciseId: bench, sets: 4, repsMin: 6, repsMax: 8 }] },
    { titleEn: "B", titleAr: "ب", exercises: [{ exerciseId: bench, sets: 3, repsMin: 10, repsMax: 12 }] },
  ],
});

beforeAll(async () => {
  ({ app, db } = await setup());
  [coach, sara, omar, stranger] = (await Promise.all([newUser("coach"), newUser("sara"), newUser("omar"), newUser("stranger")])) as TestUser[] as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [coach, sara, omar, stranger]) await call("GET", "/me", u);
  await call("PATCH", "/me/profile", sara, { displayName: "Sara" });
  await call("PATCH", "/me/profile", omar, { displayName: "Omar" });
  bench = (await call("GET", "/exercises?q=bench", sara)).json().items.find((e: { slug: string }) => e.slug === "bench_press").id;
  await call("PUT", "/coach/profile", coach, { displayName: "Coach Mona", modes: ["online"], maxClients: 20 });
  for (const u of [sara, omar]) {
    const id = (await call("POST", "/coach/clients/invite", coach, { email: u.email, mode: "online" })).json().id;
    await call("POST", `/me/coaches/${id}/respond`, u, { accept: true });
  }
  // Both started coaching two weeks ago.
  await db.updateTable("coach_clients").set({ started_at: new Date(Date.now() - 14 * 86_400_000) }).where("coach_user_id", "=", coach.id).execute();
  // Sara trained twice this week; Omar hasn't trained.
  for (const d of [1, 3]) {
    const at = new Date(Date.now() - d * 86_400_000).toISOString();
    await call("PUT", `/me/workouts/${randomUUID()}`, sara, { startedAt: at, sets: [{ exerciseId: bench, setIndex: 0, reps: 8, weightKg: 50 }] });
  }
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("program library", () => {
  let libId: string;
  it("saves, lists, edits and assigns to several clients at once", async () => {
    const c = await call("POST", "/coach/library", coach, program("Upper / lower"));
    expect(c.statusCode).toBe(201);
    libId = c.json().id;
    expect(c.json().days[0].exercises[0]).toMatchObject({ slug: "bench_press", sets: 4 });
    expect((await call("GET", "/coach/library", coach)).json().items[0]).toMatchObject({ id: libId, dayCount: 2, timesAssigned: 0 });
    expect((await call("GET", `/coach/library/${libId}`, stranger)).statusCode).toBe(404);
    expect((await call("PUT", `/coach/library/${libId}`, coach, program("Upper / lower v2"))).json().titleEn).toBe("Upper / lower v2");
    expect((await call("POST", `/coach/library/${libId}/assign`, coach, { clientIds: [sara.id, stranger.id] })).statusCode).toBe(400);
    const a = await call("POST", `/coach/library/${libId}/assign`, coach, { clientIds: [sara.id, omar.id] });
    expect(a.statusCode).toBe(200);
    expect(a.json().assigned).toHaveLength(2);
    const mine = (await call("GET", "/me/programs", omar)).json().items;
    expect(mine.find((p: { isActive: boolean }) => p.isActive)).toMatchObject({ source: "coach", titleEn: "Upper / lower v2" });
    expect((await call("GET", `/coach/library/${libId}`, coach)).json().timesAssigned).toBe(2);
  });

  it("copies a client's program into the library", async () => {
    const pid = (await call("GET", `/coach/clients/${sara.id}/programs`, coach)).json().items[0].id;
    const s = await call("POST", `/coach/clients/${sara.id}/programs/${pid}/save-to-library`, coach);
    expect(s.statusCode).toBe(201);
    expect(s.json().days).toHaveLength(2);
    expect((await call("POST", `/coach/clients/${omar.id}/programs/${pid}/save-to-library`, coach)).statusCode).toBe(404);
  });
});

describe("roster and dashboard", () => {
  it("shows compliance, waiting check-ins, inactivity and paid-until", async () => {
    const links = (await call("GET", "/me/coaches", sara)).json().items;
    const week = weekStartSaturday(new Date());
    await call("PUT", `/me/coaches/${links[0].id}/checkins/${week}`, sara, { weightKg: 64.5 });
    await call("PUT", `/me/measurements/${addDays(today, -35)}`, sara, { weightKg: 67 });

    const r = await call("GET", "/coach/roster", coach);
    expect(r.statusCode).toBe(200);
    const s = r.json().items.find((x: { clientUserId: string }) => x.clientUserId === sara.id);
    const o = r.json().items.find((x: { clientUserId: string }) => x.clientUserId === omar.id);
    expect(s).toMatchObject({ name: "Sara", workouts7d: 2, plannedPerWeek: 2, compliancePct: 100, weightKg: 64.5, weightChange30d: -2.5, paidUntil: null });
    expect(s.checkinWaitingId).toEqual(expect.any(String));
    expect(s.reasons).toContain("checkin_waiting");
    expect(s.reasons).not.toContain("inactive");
    expect(o).toMatchObject({ workouts7d: 0, compliancePct: 0 });
    expect(o.reasons).toEqual(expect.arrayContaining(["inactive", "missed_checkin"]));

    expect((await call("GET", "/coach/roster?filter=inactive", coach)).json().items.map((x: { name: string }) => x.name)).toEqual(["Omar"]);
    expect((await call("GET", "/coach/roster?q=sar", coach)).json().items).toHaveLength(1);
    expect((await call("GET", "/coach/roster", stranger)).statusCode).toBe(404);
  });

  it("payments outside the app extend paid-until and count as income", async () => {
    expect((await call("POST", `/coach/clients/${omar.id}/payments`, coach, { amount: 800, method: "instapay" })).statusCode).toBe(400);
    const p1 = await call("POST", `/coach/clients/${omar.id}/payments`, coach, { amount: 800, method: "instapay", days: 5 });
    expect(p1.statusCode).toBe(201);
    expect(p1.json()).toMatchObject({ coversFrom: today, coversTo: addDays(today, 4), amount: 800 });
    // The next one starts the day after the current period.
    const p2 = await call("POST", `/coach/clients/${sara.id}/payments`, coach, { amount: 1500, method: "cash", days: 30 });
    const p3 = await call("POST", `/coach/clients/${sara.id}/payments`, coach, { amount: 1500, method: "cash", days: 30 });
    expect(p3.json().coversFrom).toBe(addDays(p2.json().coversTo, 1));
    expect((await call("POST", `/coach/payments/${p3.json().id}/void`, stranger, { reason: "oops" })).statusCode).toBe(404);
    expect((await call("POST", `/coach/payments/${p3.json().id}/void`, coach, { reason: "typed twice" })).json().voided).toBe(true);
    expect((await call("POST", `/coach/payments/${p3.json().id}/void`, coach, { reason: "again" })).statusCode).toBe(409);
    expect((await call("POST", `/coach/clients/${stranger.id}/payments`, coach, { amount: 100, method: "cash", days: 30 })).statusCode).toBe(404);

    const o = (await call("GET", "/coach/roster", coach)).json().items.find((x: { clientUserId: string }) => x.clientUserId === omar.id);
    expect(o).toMatchObject({ paidUntil: addDays(today, 4), daysLeft: 4 });
    expect(o.reasons).toContain("ending_soon");
    expect((await call("GET", "/coach/roster?filter=ending", coach)).json().items.map((x: { name: string }) => x.name)).toEqual(["Omar"]);

    const inc = (await call("GET", "/coach/income", coach)).json();
    expect(inc).toMatchObject({ offApp: 2300, app: 0, total: 2300, byMethod: { cash: 1500, instapay: 800 } });
    expect(inc.payments).toHaveLength(3);
  });

  it("the dashboard puts the most urgent first", async () => {
    const d = await call("GET", "/coach/dashboard", coach);
    expect(d.statusCode).toBe(200);
    expect(d.json()).toMatchObject({ activeClients: 2, maxClients: 20, checkinsToReply: 1, endingSoon: 1, inactive: 1, incomeOffApp: 2300, incomeTotal: 2300, workoutsThisWeek: 2 });
    expect(d.json().attention.map((x: { name: string }) => x.name)).toEqual(["Sara", "Omar"]);
  });
});

describe("tags, notes and group messages", () => {
  it("tags filter the roster", async () => {
    expect((await call("PUT", `/coach/clients/${sara.id}/tags`, coach, { tags: ["cutting", "VIP", "cutting"] })).json().tags).toEqual(["cutting", "VIP"]);
    expect((await call("PUT", `/coach/clients/${stranger.id}/tags`, coach, { tags: ["x"] })).statusCode).toBe(404);
    const r = (await call("GET", "/coach/roster?tag=VIP", coach)).json();
    expect(r.items.map((x: { name: string }) => x.name)).toEqual(["Sara"]);
    expect(r.tags).toEqual(["VIP", "cutting"]);
  });

  it("notes are private, pinned first, and survive a pause", async () => {
    const a = (await call("POST", `/coach/clients/${sara.id}/notes`, coach, { body: "Knee pain on deep squats" })).json();
    await call("POST", `/coach/clients/${sara.id}/notes`, coach, { body: "Prefers morning sessions" });
    await call("PATCH", `/coach/notes/${a.id}`, coach, { pinned: true });
    expect((await call("PATCH", `/coach/notes/${a.id}`, stranger, { pinned: false })).statusCode).toBe(404);
    await call("POST", `/coach/clients/${sara.id}/status`, coach, { status: "paused" });
    const notes = (await call("GET", `/coach/clients/${sara.id}/notes`, coach)).json().items;
    expect(notes.map((n: { body: string }) => n.body)).toEqual(["Knee pain on deep squats", "Prefers morning sessions"]);
    expect((await call("GET", `/coach/clients/${sara.id}/notes`, stranger)).statusCode).toBe(404);
    expect((await call("DELETE", `/coach/notes/${notes[1].id}`, coach)).statusCode).toBe(204);
    await call("POST", `/coach/clients/${sara.id}/status`, coach, { status: "active" });
  });

  it("one message lands in each client's chat", async () => {
    const b = await call("POST", "/coach/broadcast", coach, { body: "Gym closed Friday, train at home!" });
    expect(b.json().sent).toBe(2);
    for (const u of [sara, omar]) {
      const c = (await call("GET", "/conversations", u)).json().items[0];
      expect(c).toMatchObject({ lastMessage: "Gym closed Friday, train at home!", unread: 1 });
    }
    expect((await call("POST", "/coach/broadcast", coach, { body: "VIP only", tag: "VIP" })).json().sent).toBe(1);
    expect((await call("POST", "/coach/broadcast", coach, { body: "x", tag: "nobody" })).statusCode).toBe(400);
    expect((await call("GET", "/coach/dashboard", coach)).json().unreadMessages).toBe(0);
  });
});
