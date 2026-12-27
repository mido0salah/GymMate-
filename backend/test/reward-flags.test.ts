import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

// Alerts on referral and points patterns worth a second look. They never block anything.

let app: FastifyInstance;
let db: Db;
let owner: TestUser, cashier: TestUser, admin: TestUser, outsider: TestUser;
let gymId: string, otherGym: string;
const m: Record<string, string> = {};
const call = (method: "GET" | "POST", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const days = (n: number) => new Date(Date.now() - n * 86_400_000);
let n = 0;
const code = () => `TEST${"ABCDEFGHJK"[Math.floor(n / 10)]}${"ABCDEFGHJK"[n++ % 10]}`.padEnd(8, "Z");

async function member(gym: string, name: string, extra: { phone?: string; emergency_phone?: string; national_id?: string; user_id?: string } = {}) {
  const r = await db.insertInto("gym_members").values({ gym_id: gym, full_name: name, join_code: code(), ...extra }).returning("id").executeTakeFirstOrThrow();
  return (m[name] = r.id);
}
const refer = (gym: string, a: string, b: string, o: { at?: Date; by?: string; rewardedAt?: Date } = {}) =>
  db.insertInto("gym_referrals").values({
    gym_id: gym, referrer_member_id: m[a]!, friend_member_id: m[b]!, created_at: o.at ?? new Date(), created_by: o.by ?? null,
    ...(o.rewardedAt ? { status: "rewarded" as const, rewarded_at: o.rewardedAt } : {}),
  }).execute();

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [owner, cashier, admin, outsider] = (await Promise.all(["owner", "cashier", "admin", "outsider"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [owner, cashier, admin, outsider]) await call("GET", "/api/v1/me", u);
  await grantPlatformRole(db, admin.id, "super_admin");
  await db.updateTable("profiles").set({ display_name: "Cashier Khaled" }).where("user_id", "=", cashier.id).execute();
  gymId = (await call("POST", "/api/v1/gyms", owner, { name: "Iron Temple", city: "Cairo", firstBranch: { name: "Maadi" } })).json().id;
  otherGym = (await call("POST", "/api/v1/gyms", outsider, { name: "Other Gym", city: "Giza", firstBranch: { name: "Dokki" } })).json().id;

  // The friend's emergency phone is the referrer's own.
  await member(gymId, "Ali", { phone: "+201001234567" });
  await member(gymId, "Ali Again", { phone: "+201007654321", emergency_phone: "+201001234567" });
  await refer(gymId, "Ali", "Ali Again");
  // Referred each other.
  await member(gymId, "Basma");
  await member(gymId, "Dina");
  await refer(gymId, "Basma", "Dina");
  await refer(gymId, "Dina", "Basma");
  // Five referrals in one week.
  await member(gymId, "Hossam");
  for (let i = 0; i < 5; i++) {
    await member(gymId, `Friend ${i}`);
    await refer(gymId, "Hossam", `Friend ${i}`);
  }
  // Rewarded three weeks ago, never came in.
  await member(gymId, "Ghost");
  await member(gymId, "Ghost Referrer");
  await refer(gymId, "Ghost Referrer", "Ghost", { at: days(25), rewardedAt: days(21) });
  // The cashier is a member too, gives themselves points and links themselves as a referrer.
  await member(gymId, "Khaled", { user_id: cashier.id });
  await member(gymId, "Khaled Friend");
  await refer(gymId, "Khaled", "Khaled Friend", { by: cashier.id });
  await db.insertInto("gym_points").values([
    { gym_id: gymId, member_id: m["Khaled"]!, kind: "adjust", points: 200, note: "bonus", created_by: cashier.id },
    { gym_id: gymId, member_id: m["Friend 0"]!, kind: "adjust", points: 900, note: "promo", created_by: cashier.id },
  ]).execute();
  // Nothing odd: a normal referral.
  await member(gymId, "Normal");
  await member(gymId, "Normal Friend", { phone: "+201009999999" });
  await refer(gymId, "Normal", "Normal Friend");
  // Another gym's alert, which this gym's owner must not see.
  await member(otherGym, "Zed", { national_id: "29001011234567" });
  await member(otherGym, "Zed Too", { national_id: "29001011234567" });
  await refer(otherGym, "Zed", "Zed Too");
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

type Flag = { key: string; kind: string; severity: string; members: { name: string }[]; staff: { name: string } | null; count: number | null; points: number | null; review: unknown };

describe("reward alerts", () => {
  it("finds each pattern, and only for the gym asked", async () => {
    const r = await call("GET", `/api/v1/gyms/${gymId}/rewards/flags`, owner);
    expect(r.statusCode).toBe(200);
    const items: Flag[] = r.json().items;
    const kinds = items.map((f) => f.kind).sort();
    expect(kinds).toEqual(["burst", "ghost_friend", "mutual", "same_contact", "self_adjust", "self_referral", "staff_adjust"]);
    expect(items.slice(0, 4).every((f) => f.severity === "high")).toBe(true);
    const by = (k: string) => items.find((f) => f.kind === k)!;
    expect(by("same_contact").members.map((x) => x.name)).toEqual(["Ali", "Ali Again"]);
    expect(by("burst")).toMatchObject({ count: 5, members: [{ name: "Hossam" }] });
    expect(by("ghost_friend").members.map((x) => x.name)).toEqual(["Ghost Referrer", "Ghost"]);
    expect(by("self_adjust")).toMatchObject({ points: 200, staff: { name: "Cashier Khaled" } });
    expect(by("staff_adjust")).toMatchObject({ points: 1100, count: 2, staff: { name: "Cashier Khaled" } });
    expect(items.some((f) => f.members.some((x) => x.name.startsWith("Normal") || x.name.startsWith("Zed")))).toBe(false);
  });

  it("only rewards managers see them", async () => {
    expect((await call("GET", `/api/v1/gyms/${gymId}/rewards/flags`, outsider)).statusCode).toBe(403);
    expect((await call("GET", "/api/v1/admin/rewards/flags", owner)).statusCode).toBe(403);
  });

  it("can be marked as checked, which moves them to the end", async () => {
    const items: Flag[] = (await call("GET", `/api/v1/gyms/${gymId}/rewards/flags`, owner)).json().items;
    const first = items[0]!;
    expect((await call("POST", `/api/v1/gyms/${gymId}/rewards/flags/review`, owner, { key: "made-up:1", outcome: "ok" })).statusCode).toBe(404);
    expect((await call("POST", `/api/v1/gyms/${gymId}/rewards/flags/review`, owner, { key: first.key, outcome: "fraud", note: "Same person" })).statusCode).toBe(204);
    const after: Flag[] = (await call("GET", `/api/v1/gyms/${gymId}/rewards/flags`, owner)).json().items;
    expect(after.at(-1)).toMatchObject({ key: first.key, review: { outcome: "fraud", note: "Same person" } });
    expect(await db.selectFrom("audit_logs").select("action").where("action", "=", "reward_flag.reviewed").execute()).toHaveLength(1);
  });

  it("GymMate staff see every gym's open alerts", async () => {
    const r = await call("GET", "/api/v1/admin/rewards/flags", admin);
    expect(r.statusCode).toBe(200);
    const items: (Flag & { gymName: string })[] = r.json().items;
    expect(items.some((f) => f.gymName === "Other Gym" && f.kind === "same_contact")).toBe(true);
    expect(items.some((f) => f.review)).toBe(false);
    expect(items).toHaveLength(7); // 6 open at Iron Temple, 1 at Other Gym
    const zed = items.find((f) => f.gymName === "Other Gym")!;
    expect((await call("POST", "/api/v1/admin/rewards/flags/review", admin, { gymId: otherGym, key: zed.key, outcome: "ok" })).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/admin/rewards/flags?unreviewed=false", admin)).json().items).toHaveLength(8);
  });
});
