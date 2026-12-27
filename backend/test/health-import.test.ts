import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { addDays, localDate } from "../src/services/memberships.js";
import { newUser, setup, type TestUser } from "./helpers.js";

// Weight and body fat from Health Connect or Apple Health, without overwriting what was typed.

let app: FastifyInstance;
let db: Db;
let mona: TestUser, coach: TestUser;
const call = (method: "GET" | "POST" | "PUT", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const today = localDate("Africa/Cairo");
const d = (n: number) => addDays(today, -n);

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [mona, coach] = (await Promise.all(["mona", "coach"].map(newUser))) as [TestUser, TestUser];
  for (const u of [mona, coach]) await call("GET", "/api/v1/me", u);
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("importing from a health app", () => {
  it("adds new days, fills empty values and never overwrites typed ones", async () => {
    expect((await call("PUT", `/api/v1/me/measurements/${d(2)}`, mona, { weightKg: 80, waistCm: 90 })).statusCode).toBe(200);
    expect((await call("PUT", `/api/v1/me/measurements/${d(1)}`, mona, { waistCm: 89 })).statusCode).toBe(200);
    const r = await call("POST", "/api/v1/me/measurements/import", mona, {
      source: "health_connect",
      items: [
        { date: d(3), weightKg: 81.2, bodyFatPct: 24 },
        { date: d(2), weightKg: 79.5, bodyFatPct: 23.5 },
        { date: d(1), weightKg: 79.8 },
        { date: d(1), weightKg: 79.6 },
      ],
    });
    expect(r.statusCode).toBe(200);
    expect(r.json()).toEqual({ added: 1, filled: 2, skipped: 0 });
    const items = (await call("GET", "/api/v1/me/measurements", mona)).json().items;
    const by = (date: string) => items.find((m: { date: string }) => m.date === date);
    expect(by(d(3))).toMatchObject({ weightKg: 81.2, bodyFatPct: 24, notes: "Health Connect" });
    expect(by(d(2))).toMatchObject({ weightKg: 80, bodyFatPct: 23.5, waistCm: 90 });
    expect(by(d(1))).toMatchObject({ weightKg: 79.6, waistCm: 89 });
  });

  it("does nothing the second time", async () => {
    const r = await call("POST", "/api/v1/me/measurements/import", mona, { source: "health_connect", items: [{ date: d(3), weightKg: 81.2, bodyFatPct: 24 }] });
    expect(r.json()).toEqual({ added: 0, filled: 0, skipped: 1 });
  });

  it("refuses future dates, empty items and coaches", async () => {
    expect((await call("POST", "/api/v1/me/measurements/import", mona, { source: "health_connect", items: [{ date: addDays(today, 3), weightKg: 80 }] })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/me/measurements/import", mona, { source: "health_connect", items: [{ date: d(5) }] })).statusCode).toBe(400);
    expect((await call("POST", "/api/v1/me/measurements/import", mona, { source: "fitbit", items: [{ date: d(5), weightKg: 80 }] })).statusCode).toBe(400);
    expect((await call("POST", `/api/v1/coach/clients/${mona.id}/measurements/import`, coach, { source: "health_connect", items: [{ date: d(5), weightKg: 80 }] })).statusCode).toBe(403);
  });
});
