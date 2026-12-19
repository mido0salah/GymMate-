import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { MemoryStorage } from "../src/lib/storage.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { runCoachAutomations } from "../src/routes/coach-engagement.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let storage: MemoryStorage;
let coach: TestUser, sara: TestUser, stranger: TestUser;
let saraLink: string, convId: string;
const today = localDate();

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url: `/api/v1${url}`, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const messages = async (u: TestUser) => (await call("GET", `/conversations/${convId}/messages`, u)).json().items as { body: string; senderId: string; attachment: unknown }[];
// 12:00 in Cairo today, inside the sending hours.
const noon = (d = today) => new Date(`${d}T10:00:00Z`);

beforeAll(async () => {
  storage = new MemoryStorage();
  ({ app, db } = await setup({ jobs: false, storage }));
  [coach, sara, stranger] = (await Promise.all([newUser("coach"), newUser("sara"), newUser("stranger")])) as [TestUser, TestUser, TestUser];
  for (const u of [coach, sara, stranger]) await call("GET", "/me", u);
  await call("PATCH", "/me/profile", sara, { displayName: "Sara Adel" });
  await call("PUT", "/coach/profile", coach, { displayName: "Coach Mona", bio: "Ten years of coaching women in Cairo, fat loss and strength, online and in the gym.", specialties: ["women"], modes: ["online"] });
  saraLink = (await call("POST", "/coach/clients/invite", coach, { email: sara.email, mode: "online" })).json().id;
  await call("POST", `/me/coaches/${saraLink}/respond`, sara, { accept: true });
  convId = (await call("GET", "/conversations", sara)).json().items[0].id;
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("habits", () => {
  let water: string, walk: string;

  it("the coach gives habits; others can't", async () => {
    const w = await call("POST", `/coach/clients/${sara.id}/habits`, coach, { title: "Water", kind: "count", target: 8, unit: "cups" });
    expect(w.statusCode).toBe(201);
    water = w.json().id;
    walk = (await call("POST", `/coach/clients/${sara.id}/habits`, coach, { title: "Walk after lunch" })).json().id;
    expect((await call("POST", `/coach/clients/${sara.id}/habits`, stranger, { title: "Nope" })).statusCode).toBe(404);
    expect((await call("POST", `/coach/clients/${sara.id}/habits`, coach, { title: "x" })).statusCode).toBe(400);
  });

  it("the client logs habits and the coach sees adherence", async () => {
    const mine = (await call("GET", "/me/habits", sara)).json();
    expect(mine.items.map((h: { title: string }) => h.title)).toEqual(["Water", "Walk after lunch"]);
    expect(mine.items[0]).toMatchObject({ kind: "count", target: 8, unit: "cups", today: 0, coachName: "Coach Mona" });
    expect(mine.pct).toBeNull(); // nothing logged yet today

    expect((await call("PUT", `/me/habits/${water}/checks/${today}`, sara, { value: 5 })).json()).toEqual({ value: 5, done: false });
    expect((await call("PUT", `/me/habits/${walk}/checks/${today}`, sara, { value: 1 })).json()).toEqual({ value: 1, done: true });
    expect((await call("PUT", `/me/habits/${water}/checks/${addDays(today, 1)}`, sara, { value: 1 })).statusCode).toBe(400);
    expect((await call("PUT", `/me/habits/${water}/checks/${today}`, stranger, { value: 1 })).statusCode).toBe(404);

    const seen = (await call("GET", `/coach/clients/${sara.id}/habits`, coach)).json();
    expect(seen.pct).toBe(50);
    expect(seen.items[0].days[0]).toEqual({ date: today, value: 5, done: false });
    const roster = (await call("GET", "/coach/roster", coach)).json().items;
    expect(roster[0].habitsPct).toBe(50);

    expect((await call("PUT", `/me/habits/${water}/checks/${today}`, sara, { value: 8 })).json().done).toBe(true);
    expect((await call("GET", "/me/habits", sara)).json().pct).toBe(100);
    // 0 clears.
    expect((await call("PUT", `/me/habits/${walk}/checks/${today}`, sara, { value: 0 })).json()).toEqual({ value: 0, done: false });
  });

  it("the coach changes and stops habits", async () => {
    expect((await call("PATCH", `/coach/habits/${water}`, coach, { target: 10 })).statusCode).toBe(204);
    expect((await call("PATCH", `/coach/habits/${water}`, stranger, { target: 1 })).statusCode).toBe(404);
    expect((await call("GET", "/me/habits", sara)).json().items[0].target).toBe(10);
    expect((await call("POST", `/coach/habits/${walk}/archive`, coach)).statusCode).toBe(204);
    expect((await call("GET", "/me/habits", sara)).json().items).toHaveLength(1);
    expect((await call("PUT", `/me/habits/${walk}/checks/${today}`, sara, { value: 1 })).statusCode).toBe(404);
  });
});

describe("automatic messages", () => {
  it("lists defaults and saves rules", async () => {
    const list = (await call("GET", "/coach/automations", coach)).json().items;
    expect(list.map((a: { kind: string }) => a.kind)).toEqual(["welcome", "inactive", "checkin_day", "milestone"]);
    expect(list.every((a: { enabled: boolean }) => !a.enabled)).toBe(true);
    expect((await call("PUT", "/coach/automations/inactive", coach, { enabled: true, param: 1 })).statusCode).toBe(400);
    expect((await call("PUT", "/coach/automations/welcome", sara, { enabled: true })).statusCode).toBe(404);
    const w = await call("PUT", "/coach/automations/welcome", coach, { enabled: true, body: "Welcome {name}!" });
    expect(w.json()).toMatchObject({ kind: "welcome", enabled: true, body: "Welcome {name}!" });
    await call("PUT", "/coach/automations/inactive", coach, { enabled: true, param: 3, body: "Where are you {name}?" });
    await call("PUT", "/coach/automations/milestone", coach, { enabled: true, param: 5, body: "{count} workouts, {name}!" });
  });

  it("sends each message once, only in the day, as the coach", async () => {
    expect((await runCoachAutomations(db, new Date(`${today}T22:00:00Z`))).sent).toBe(0); // midnight in Cairo
    expect((await runCoachAutomations(db, noon())).sent).toBe(1);
    expect((await runCoachAutomations(db, noon())).sent).toBe(0);
    const m = await messages(sara);
    expect(m[0]).toMatchObject({ body: "Welcome Sara!", senderId: coach.id });

    // Four days without a workout: one nudge per quiet spell.
    const later = new Date(noon().getTime() + 4 * 86400_000);
    expect((await runCoachAutomations(db, later)).sent).toBe(1);
    expect((await runCoachAutomations(db, new Date(later.getTime() + 86400_000))).sent).toBe(0);
    expect((await messages(sara))[0]!.body).toBe("Where are you Sara?");

    // Five finished workouts: a milestone.
    for (let i = 0; i < 5; i++) {
      await db.insertInto("workout_sessions").values({ user_id: sara.id, client_id: crypto.randomUUID(), started_at: new Date(Date.now() + i * 1000), ended_at: new Date(Date.now() + i * 1000 + 600_000) }).execute();
    }
    expect((await runCoachAutomations(db, noon(addDays(today, 1)))).sent).toBe(1);
    expect((await messages(sara))[0]!.body).toBe("5 workouts, Sara!");
    expect((await call("GET", "/coach/automations", coach)).json().items.find((a: { kind: string }) => a.kind === "milestone").sentLast30d).toBe(1);
  });
});

describe("voice notes, photos and videos", () => {
  it("uploads a voice note and sends it", async () => {
    const up = await call("POST", `/conversations/${convId}/attachments`, sara, { contentType: "audio/mp4", bytes: 48000 });
    expect(up.statusCode).toBe(201);
    const { path } = up.json();
    expect(path.startsWith(`${convId}/${sara.id}/`)).toBe(true);
    const attachment = { path, contentType: "audio/mp4", bytes: 48000, durationS: 12 };
    // Not uploaded yet.
    expect((await call("POST", `/conversations/${convId}/messages`, sara, { clientId: crypto.randomUUID(), attachment })).statusCode).toBe(409);
    storage.objects.add(`chat-media/${path}`);
    const sent = await call("POST", `/conversations/${convId}/messages`, sara, { clientId: crypto.randomUUID(), attachment });
    expect(sent.statusCode).toBe(201);
    expect(sent.json()).toMatchObject({ body: "", attachment: { kind: "voice", durationS: 12, bytes: 48000 } });
    expect(sent.json().attachment.url).toContain("chat-media/");
    const seen = (await messages(coach))[0]!;
    expect(seen.attachment).toMatchObject({ kind: "voice" });
    const conv = (await call("GET", "/conversations", coach)).json().items[0];
    expect(conv.lastMessage).toBe("🎤 Voice note");
  });

  it("refuses files from elsewhere, empty messages and strangers", async () => {
    const other = `${convId}/${coach.id}/x.mp4`;
    storage.objects.add(`chat-media/${other}`);
    expect((await call("POST", `/conversations/${convId}/messages`, sara, { clientId: crypto.randomUUID(), attachment: { path: other, contentType: "video/mp4", bytes: 10 } })).statusCode).toBe(400);
    expect((await call("POST", `/conversations/${convId}/messages`, sara, { clientId: crypto.randomUUID(), body: "" })).statusCode).toBe(400);
    expect((await call("POST", `/conversations/${convId}/attachments`, stranger, { contentType: "video/mp4", bytes: 10 })).statusCode).toBe(404);
    expect((await call("POST", `/conversations/${convId}/attachments`, sara, { contentType: "application/pdf", bytes: 10 })).statusCode).toBe(400);
  });

  it("a form video with a caption", async () => {
    const { path } = (await call("POST", `/conversations/${convId}/attachments`, sara, { contentType: "video/mp4", bytes: 900000 })).json();
    storage.objects.add(`chat-media/${path}`);
    const r = await call("POST", `/conversations/${convId}/messages`, sara, { clientId: crypto.randomUUID(), body: "🎥 Form check: Squat", attachment: { path, contentType: "video/mp4", bytes: 900000, durationS: 20 } });
    expect(r.json()).toMatchObject({ body: "🎥 Form check: Squat", attachment: { kind: "video" } });
  });
});
