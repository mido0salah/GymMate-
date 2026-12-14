import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { randomUUID } from "node:crypto";
import http from "node:http";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { weekStartSaturday } from "../src/services/coaching.js";
import { uuidv5 } from "../src/lib/uuid.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let coach: TestUser, client: TestUser, stranger: TestUser;
let linkId: string;
let bench: string;

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup());
  [coach, client, stranger] = (await Promise.all([newUser("coach"), newUser("client"), newUser("stranger")])) as [TestUser, TestUser, TestUser];
  for (const u of [coach, client, stranger]) await call("GET", "/api/v1/me", u);
  bench = (await call("GET", "/api/v1/exercises?q=bench", client)).json().items.find((e: { slug: string }) => e.slug === "bench_press").id;
  await call("PUT", `/api/v1/me/workouts/${randomUUID()}`, client, {
    startedAt: "2026-12-01T17:00:00Z", endedAt: "2026-12-01T18:00:00Z", sets: [{ exerciseId: bench, setIndex: 0, reps: 8, weightKg: 60 }],
  });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("helpers", () => {
  it("weeks start on Saturday", () => {
    expect(weekStartSaturday(new Date("2026-12-14T10:00:00Z"))).toBe("2026-12-12"); // Monday → Saturday before
    expect(weekStartSaturday(new Date("2026-12-12T10:00:00Z"))).toBe("2026-12-12");
    expect(weekStartSaturday(new Date("2026-12-11T10:00:00Z"))).toBe("2026-12-05");
  });
  it("dev sign-in ids are stable RFC 4122 v5", () => {
    expect(uuidv5("www.example.com", "6ba7b810-9dad-11d1-80b4-00c04fd430c8")).toBe("2ed6657d-e927-568b-95e1-2665a8aea6a2");
  });
});

describe("coach profile and invites", () => {
  it("a coach profile grants the coach role; publishing needs a real bio", async () => {
    expect((await call("GET", "/api/v1/coach/profile", coach)).statusCode).toBe(404);
    const p = await call("PUT", "/api/v1/coach/profile", coach, { displayName: "Coach Karim", specialties: ["strength"], modes: ["online", "in_gym"] });
    expect(p.statusCode).toBe(200);
    expect((await call("GET", "/api/v1/me", coach)).json().roles.map((r: { role: string }) => r.role)).toContain("online_coach");
    expect((await call("POST", "/api/v1/coach/profile/publish", coach, { published: true })).statusCode).toBe(400);
    await call("PUT", "/api/v1/coach/profile", coach, { displayName: "Coach Karim", bio: "Ten years of strength coaching in Cairo. Powerlifting and beginners welcome.", specialties: ["strength"], modes: ["online", "in_gym"] });
    expect((await call("POST", "/api/v1/coach/profile/publish", coach, { published: true })).json().status).toBe("published");
    expect((await call("GET", `/api/v1/coaches/${coach.id}`, stranger)).json()).toMatchObject({ displayName: "Coach Karim", certifications: [] });
  });

  it("invite → member accepts → chat opens", async () => {
    expect((await call("POST", "/api/v1/coach/clients/invite", coach, { email: "nobody@example.com", mode: "online" })).statusCode).toBe(404);
    const inv = await call("POST", "/api/v1/coach/clients/invite", coach, { email: client.email, mode: "online" });
    expect(inv.statusCode).toBe(201);
    linkId = inv.json().id;
    expect((await call("POST", "/api/v1/coach/clients/invite", coach, { email: client.email, mode: "online" })).statusCode).toBe(409);
    // Pending: no access yet.
    expect((await call("GET", `/api/v1/coach/clients/${client.id}/workouts`, coach)).statusCode).toBe(404);
    const mine = (await call("GET", "/api/v1/me/coaches", client)).json().items;
    expect(mine[0]).toMatchObject({ id: linkId, status: "pending", otherName: "Coach Karim" });
    expect((await call("POST", `/api/v1/me/coaches/${linkId}/respond`, stranger, { accept: true })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/me/coaches/${linkId}/respond`, client, { accept: true })).statusCode).toBe(204);
    const convs = (await call("GET", "/api/v1/conversations", client)).json().items;
    expect(convs).toHaveLength(1);
    expect(convs[0]).toMatchObject({ coachClientId: linkId, canWrite: true, unread: 0 });
  });
});

describe("coach access to client data", () => {
  it("reads workouts, records and summary; can't write or see other members", async () => {
    const w = await call("GET", `/api/v1/coach/clients/${client.id}/workouts`, coach);
    expect(w.statusCode).toBe(200);
    expect(w.json().items).toHaveLength(1);
    expect((await call("GET", `/api/v1/coach/clients/${client.id}/personal-records`, coach)).statusCode).toBe(200);
    expect((await call("GET", `/api/v1/coach/clients/${client.id}/progress/summary`, coach)).statusCode).toBe(200);
    expect((await call("PUT", `/api/v1/coach/clients/${client.id}/workouts/${randomUUID()}`, coach, { startedAt: "2026-12-02T10:00:00Z", sets: [] })).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/coach/clients/${stranger.id}/workouts`, coach)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/coach/clients/${client.id}/workouts`, stranger)).statusCode).toBe(404);
  });

  it("assigned programs become active and only the coach can change them", async () => {
    const body = { titleEn: "Strength block", titleAr: "بلوك قوة", days: [{ titleEn: "A", titleAr: "أ", exercises: [{ exerciseId: bench, sets: 5, repsMin: 5, repsMax: 5 }] }] };
    const a = await call("POST", `/api/v1/coach/clients/${client.id}/programs`, coach, body);
    expect(a.statusCode).toBe(201);
    const pid = a.json().id;
    const list = (await call("GET", "/api/v1/me/programs", client)).json().items;
    expect(list.find((p: { id: string }) => p.id === pid)).toMatchObject({ isActive: true, source: "coach" });
    expect((await call("PUT", `/api/v1/me/programs/${pid}`, client, body)).statusCode).toBe(403);
    expect((await call("DELETE", `/api/v1/me/programs/${pid}`, client)).statusCode).toBe(403);
    expect((await call("PUT", `/api/v1/coach/clients/${client.id}/programs/${pid}`, coach, { ...body, titleEn: "Strength block v2" })).json().version).toBe(2);
    expect((await call("PUT", `/api/v1/coach/clients/${client.id}/programs/${pid}`, stranger, body)).statusCode).toBe(404);
    const assigned = (await call("GET", `/api/v1/coach/clients/${client.id}/programs`, coach)).json().items;
    expect(assigned).toHaveLength(1);
    expect(assigned[0]).toMatchObject({ id: pid, version: 2, isActive: true, titleEn: "Strength block v2" });
    expect(assigned[0].days[0].exercises[0].slug).toBe("bench_press");
  });

  it("weekly check-ins: Saturday weeks, upserted, coach replies", async () => {
    const week = weekStartSaturday(new Date());
    expect((await call("PUT", `/api/v1/me/coaches/${linkId}/checkins/2026-12-14`, client, { weightKg: 80 })).statusCode).toBe(400);
    await call("PUT", `/api/v1/me/coaches/${linkId}/checkins/${week}`, client, { weightKg: 80, energy: 3 });
    const c = (await call("PUT", `/api/v1/me/coaches/${linkId}/checkins/${week}`, client, { weightKg: 79.5, energy: 4, notes: "Slept better" })).json();
    expect(c).toMatchObject({ weekStart: week, weightKg: 79.5, energy: 4 });
    const seen = (await call("GET", `/api/v1/coach/clients/${client.id}/checkins`, coach)).json().items;
    expect(seen).toHaveLength(1);
    expect((await call("POST", `/api/v1/coach/checkins/${c.id}/reply`, stranger, { reply: "hi" })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/coach/checkins/${c.id}/reply`, coach, { reply: "Great week" })).json().coachReply).toBe("Great week");
  });
});

describe("chat", () => {
  let conv: string;
  it("idempotent send, unread counts, members only", async () => {
    conv = (await call("GET", "/api/v1/conversations", coach)).json().items[0].id;
    const clientId = randomUUID();
    const a = await call("POST", `/api/v1/conversations/${conv}/messages`, coach, { clientId, body: "Welcome!" });
    expect(a.statusCode).toBe(201);
    const b = await call("POST", `/api/v1/conversations/${conv}/messages`, coach, { clientId, body: "Welcome!" });
    expect(b.statusCode).toBe(200);
    expect(b.json().id).toBe(a.json().id);
    expect((await call("GET", "/api/v1/conversations", client)).json().items[0]).toMatchObject({ unread: 1, lastMessage: "Welcome!", title: expect.any(String) });
    expect((await call("GET", "/api/v1/conversations", coach)).json().items[0].unread).toBe(0);
    expect((await call("POST", `/api/v1/conversations/${conv}/read`, client)).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/conversations", client)).json().items[0].unread).toBe(0);
    expect((await call("GET", `/api/v1/conversations/${conv}/messages`, stranger)).statusCode).toBe(404);
    const msgs = (await call("GET", `/api/v1/conversations/${conv}/messages?limit=1`, client)).json();
    expect(msgs.items).toHaveLength(1);
  });

  it("delivers messages in real time over server-sent events", async () => {
    await app.listen({ port: 0, host: "127.0.0.1" });
    const port = (app.server.address() as { port: number }).port;
    const got = new Promise<string>((resolve, reject) => {
      const req = http.get({ host: "127.0.0.1", port, path: "/api/v1/events", headers: client.auth }, (res) => {
        let buf = "";
        res.on("data", (chunk: Buffer) => {
          buf += chunk.toString();
          if (buf.includes("event: ready") && !buf.includes("sent")) {
            buf += "sent";
            void call("POST", `/api/v1/conversations/${conv}/messages`, coach, { clientId: randomUUID(), body: "Live?" });
          }
          const m = /event: message\.created\ndata: (.+)\n/.exec(buf);
          if (m) {
            req.destroy();
            resolve(m[1]!);
          }
        });
      });
      req.on("error", reject);
      setTimeout(() => reject(new Error("no event")), 5000);
    });
    const e = JSON.parse(await got);
    expect(e).toMatchObject({ conversationId: conv, senderId: coach.id });
    expect(e.userIds).toBeUndefined();
  });

  it("ending the coaching closes the chat and revokes data access", async () => {
    expect((await call("POST", `/api/v1/me/coaches/${linkId}/end`, client)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/coach/clients/${client.id}/workouts`, coach)).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/conversations/${conv}/messages`, coach, { clientId: randomUUID(), body: "?" })).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/conversations/${conv}/messages`, coach)).statusCode).toBe(200);
  });
});

describe("dev sign-in", () => {
  it("is off unless explicitly enabled", async () => {
    expect((await app.inject({ method: "POST", url: "/api/v1/dev/login", payload: { email: "a@b.co" } })).statusCode).toBe(404);
  });
});

describe("coach discovery and requests", () => {
  it("members find published coaches, request, and the coach answers", async () => {
    const res = await call("GET", "/api/v1/coaches?specialty=strength&mode=online", stranger);
    const found = res.json().items;
    expect(found.map((c: { userId: string }) => c.userId)).toContain(coach.id);
    expect((await call("GET", "/api/v1/coaches?specialty=rehab", stranger)).json().items).toHaveLength(0);
    const r = await call("POST", `/api/v1/coaches/${coach.id}/request`, stranger, { mode: "online" });
    expect(r.statusCode).toBe(201);
    const id = r.json().id;
    expect((await call("POST", `/api/v1/coaches/${coach.id}/request`, stranger, { mode: "online" })).statusCode).toBe(409);
    expect((await call("POST", `/api/v1/me/coaches/${id}/respond`, stranger, { accept: true })).statusCode).toBe(409);
    expect((await call("POST", `/api/v1/coach/requests/${id}/respond`, client, { accept: true })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/coach/requests/${id}/respond`, coach, { accept: true })).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/coach/clients/${stranger.id}/workouts`, coach)).statusCode).toBe(200);
  });
});
