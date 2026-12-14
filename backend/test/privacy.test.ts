import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { MemoryStorage } from "../src/lib/storage.js";
import { runRetentionJobs } from "../src/jobs/scheduler.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let mona: TestUser, coach: TestUser, owner: TestUser, friend: TestUser;
const storage = new MemoryStorage();
const deletedAuth: string[] = [];

const call = (method: "GET" | "POST", url: string, user: TestUser, payload?: unknown, headers: Record<string, string> = {}) =>
  app.inject({ method, url, headers: { ...user.auth, ...headers }, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, storage, authAdmin: { deleteUser: async (id) => void deletedAuth.push(id) } }, { MIN_APP_VERSION: "1.2.0" }));
  [mona, coach, owner, friend] = (await Promise.all(["mona", "coach", "owner", "friend"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser];
  for (const u of [mona, coach, owner, friend]) await call("GET", "/api/v1/me", u);
  await db.updateTable("profiles").set({ display_name: "Mona Adel", weight_kg: 64 }).where("user_id", "=", mona.id).execute();
  const gym = await db.insertInto("gyms").values({ name: "Iron House", slug: "iron-house", owner_user_id: owner.id }).returning("id").executeTakeFirstOrThrow();
  await db.insertInto("gym_members").values({ gym_id: gym.id, user_id: mona.id, full_name: "Mona Adel", join_code: "MONAMONA" }).execute();
  await db.insertInto("measurements").values({ user_id: mona.id, measured_on: "2026-12-01", weight_kg: 64 }).execute();
  await db.insertInto("progress_photos").values({ user_id: mona.id, storage_path: `${mona.id}/front.jpg`, content_type: "image/jpeg", bytes: 1000, taken_on: "2026-12-01" }).execute();
  storage.objects.add(`progress-photos/${mona.id}/front.jpg`);
  const post = await db.insertInto("posts").values({ author_user_id: mona.id, body: "Leg day" }).returning("id").executeTakeFirstOrThrow();
  await db.insertInto("post_comments").values({ post_id: post.id, author_user_id: friend.id, body: "Nice" }).execute();
  await db.insertInto("follows").values([{ follower_id: friend.id, followee_id: mona.id }, { follower_id: mona.id, followee_id: friend.id }]).execute();
  await db.insertInto("push_devices").values({ user_id: mona.id, token: "secret-token", platform: "android" }).execute();
  await db.insertInto("coach_clients").values({ coach_user_id: coach.id, client_user_id: mona.id, status: "active", mode: "online", source: "request", started_at: new Date() }).execute();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("old app versions", () => {
  it("must update; requests without a version (web, tools) pass", async () => {
    const old = await call("GET", "/api/v1/me", mona, undefined, { "x-app-version": "1.1.9" });
    expect(old.statusCode).toBe(426);
    expect(old.json().error.code).toBe("update_required");
    expect((await call("GET", "/api/v1/me", mona, undefined, { "x-app-version": "1.2.0+14" })).statusCode).toBe(200);
    expect((await call("GET", "/api/v1/me", mona)).statusCode).toBe(200);
    expect((await app.inject({ method: "GET", url: "/health", headers: { "x-app-version": "0.1.0" } })).statusCode).toBe(200);
  });
});

describe("export", () => {
  it("returns my data and nothing secret", async () => {
    const r = await call("GET", "/api/v1/me/export", mona);
    expect(r.statusCode).toBe(200);
    expect(r.headers["content-disposition"]).toContain("attachment");
    const d = r.json();
    expect(d.profile.display_name).toBe("Mona Adel");
    expect(d.measurements).toHaveLength(1);
    expect(d.posts.map((p: { body: string }) => p.body)).toEqual(["Leg day"]);
    expect(d.gymMemberships[0].gym).toBe("Iron House");
    expect(d.following).toEqual([friend.id]);
    expect(JSON.stringify(d)).not.toContain("secret-token");
    expect(JSON.stringify(d)).not.toContain("front.jpg");
  });
});

describe("account deletion", () => {
  it("is blocked while I own a gym or have earnings", async () => {
    const o = (await call("GET", "/api/v1/me/deletion-check", owner)).json();
    expect(o).toMatchObject({ canDelete: false, blockers: [{ code: "owns_gym" }] });
    const r = await call("POST", "/api/v1/me/delete", owner, { confirm: "DELETE" });
    expect(r.statusCode).toBe(409);
    expect(r.json().error.code).toBe("cannot_delete_yet");
    await db.insertInto("ledger_entries").values({ account_type: "coach", account_id: coach.id, kind: "sale", amount: 500 }).execute();
    expect((await call("GET", "/api/v1/me/deletion-check", coach)).json().blockers.map((b: { code: string }) => b.code)).toEqual(["unpaid_earnings"]);
  });

  it("needs the confirmation word", async () => {
    expect((await call("POST", "/api/v1/me/delete", mona, { confirm: "yes" })).statusCode).toBe(400);
  });

  it("removes personal data and keeps others' records without me", async () => {
    expect((await call("GET", "/api/v1/me/deletion-check", mona)).json().canDelete).toBe(true);
    expect((await call("POST", "/api/v1/me/delete", mona, { confirm: "DELETE" })).statusCode).toBe(204);

    const u = await db.selectFrom("users").selectAll().where("id", "=", mona.id).executeTakeFirstOrThrow();
    expect(u).toMatchObject({ status: "deleted", email: null, phone: null });
    expect(u.deleted_at).not.toBeNull();
    const p = await db.selectFrom("profiles").selectAll().where("user_id", "=", mona.id).executeTakeFirstOrThrow();
    expect(p).toMatchObject({ display_name: "Deleted user", weight_kg: null });
    for (const [table, col] of [["posts", "author_user_id"], ["measurements", "user_id"], ["progress_photos", "user_id"], ["push_devices", "user_id"], ["follows", "follower_id"], ["follows", "followee_id"], ["user_roles", "user_id"]] as const) {
      const n = await sql<{ n: string }>`select count(*) as n from ${sql.table(table)} where ${sql.ref(col)} = ${mona.id}`.execute(db);
      expect(Number(n.rows[0]!.n), `${table}.${col}`).toBe(0);
    }
    // The friend's comment went with the post.
    expect((await db.selectFrom("post_comments").select("id").execute()).length).toBe(0);
    // The gym keeps its member record, unlinked.
    expect(await db.selectFrom("gym_members").select(["user_id", "full_name"]).executeTakeFirstOrThrow()).toEqual({ user_id: null, full_name: "Mona Adel" });
    expect((await db.selectFrom("coach_clients").select("status").executeTakeFirstOrThrow()).status).toBe("ended");
    expect(storage.objects.size).toBe(0);
    expect(deletedAuth).toEqual([mona.id]);
    expect((await db.selectFrom("audit_logs").select("action").where("entity_id", "=", mona.id).execute()).map((a) => a.action)).toContain("account.delete");
    // The old token no longer works.
    expect((await call("GET", "/api/v1/me", mona)).statusCode).toBe(403);
  });
});

describe("retention", () => {
  it("purges old read notifications, AI logs and dead devices", async () => {
    await db.insertInto("notifications").values([
      { user_id: friend.id, type: "x", title_en: "old read", title_ar: "x", data: "{}", read_at: new Date(), created_at: new Date(Date.now() - 200 * 86400_000) },
      { user_id: friend.id, type: "x", title_en: "old unread", title_ar: "x", data: "{}", created_at: new Date(Date.now() - 200 * 86400_000) },
      { user_id: friend.id, type: "x", title_en: "new", title_ar: "x", data: "{}", read_at: new Date() },
    ]).execute();
    await db.insertInto("push_devices").values({ user_id: friend.id, token: "dead", platform: "ios", last_seen_at: new Date(Date.now() - 400 * 86400_000) }).execute();
    const r = await runRetentionJobs(db, 180);
    expect(r).toMatchObject({ notifications: 1, devices: 1 });
    expect((await db.selectFrom("notifications").select("title_en").where("user_id", "=", friend.id).orderBy("title_en").execute()).map((n) => n.title_en)).toEqual(["new", "old unread"]);
  });
});
