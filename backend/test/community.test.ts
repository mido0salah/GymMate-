import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { grantPlatformRole, newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let mona: TestUser, omar: TestUser, sara: TestUser, admin: TestUser, x1: TestUser, x2: TestUser;
let gymId: string, publicPost: string, gymPost: string;

const call = (method: "GET" | "POST" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });
const feed = async (u: TestUser, qs = "") => (await call("GET", `/api/v1/community/feed${qs}`, u)).json().items as { id: string; likeCount: number; likedByMe: boolean; commentCount: number; author: { name: string } }[];

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false }));
  [mona, omar, sara, admin, x1, x2] = (await Promise.all(["mona", "omar", "sara", "admin", "x1", "x2"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser, TestUser];
  for (const u of [mona, omar, sara, admin, x1, x2]) await call("GET", "/api/v1/me", u);
  await db.updateTable("profiles").set({ display_name: "Mona" }).where("user_id", "=", mona.id).execute();
  await grantPlatformRole(db, admin.id, "super_admin");
  gymId = (await db.insertInto("gyms").values({ name: "Iron House", slug: "iron-house", owner_user_id: admin.id }).returning("id").executeTakeFirstOrThrow()).id;
  await db.insertInto("gym_members").values({ gym_id: gymId, user_id: mona.id, full_name: "Mona", join_code: "MONAMONA" }).execute();
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("community", () => {
  it("is closed until its flag is on", async () => {
    expect((await call("GET", "/api/v1/community/status", mona)).json().open).toBe(false);
    const r = await call("GET", "/api/v1/community/feed", mona);
    expect(r.statusCode).toBe(403);
    expect(r.json().error.code).toBe("community_closed");
    await db.updateTable("feature_flags").set({ enabled: true }).where("key", "=", "community").execute();
    const s = (await call("GET", "/api/v1/community/status", mona)).json();
    expect(s.open).toBe(true);
    expect(s.gyms.map((g: { name: string }) => g.name)).toEqual(["Iron House"]);
  });

  it("posts: public, gym-only, workout summaries, no links", async () => {
    const a = await call("POST", "/api/v1/community/posts", mona, { body: "First 100 kg squat!", kind: "record", attachment: { title: "Squat", exercise: "Squat", weightKg: 100, reps: 1 } });
    expect(a.statusCode).toBe(201);
    publicPost = a.json().id;
    expect(a.json().author.name).toBe("Mona");
    gymPost = (await call("POST", "/api/v1/community/posts", mona, { body: "Who's training at 7?", gymId })).json().id;
    expect((await call("POST", "/api/v1/community/posts", omar, { body: "hi", gymId })).statusCode).toBe(403);
    const link = await call("POST", "/api/v1/community/posts", omar, { body: "cheap whey at https://spam.example" });
    expect(link.json().error.code).toBe("links_not_allowed");
    expect((await call("POST", "/api/v1/community/posts", omar, { kind: "workout" })).statusCode).toBe(400);
    expect((await feed(omar)).map((p) => p.id)).toEqual([publicPost]);
    expect((await feed(mona)).map((p) => p.id)).toEqual([gymPost, publicPost]);
    expect((await feed(mona, `?scope=gym&gymId=${gymId}`)).map((p) => p.id)).toEqual([gymPost]);
    expect((await call("GET", `/api/v1/community/posts/${gymPost}`, omar)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/community/feed?scope=gym&gymId=${gymId}`, omar)).statusCode).toBe(403);
  });

  it("likes and comments count once and notify the author", async () => {
    await call("POST", `/api/v1/community/posts/${publicPost}/like`, omar);
    const twice = await call("POST", `/api/v1/community/posts/${publicPost}/like`, omar);
    expect(twice.json().likeCount).toBe(1);
    expect(twice.json().likedByMe).toBe(true);
    const c = await call("POST", `/api/v1/community/posts/${publicPost}/comments`, omar, { body: "Beast! 💪" });
    expect(c.statusCode).toBe(201);
    expect((await call("GET", `/api/v1/community/posts/${publicPost}/comments`, sara)).json().items.map((x: { body: string }) => x.body)).toEqual(["Beast! 💪"]);
    const n = await db.selectFrom("notifications").select("type").where("user_id", "=", mona.id).orderBy("created_at").execute();
    expect(n.map((x) => x.type)).toEqual(["community.like", "community.comment"]);
    expect((await call("DELETE", `/api/v1/community/posts/${publicPost}/like`, omar)).json().likeCount).toBe(0);
    // The post's author can remove comments on their post.
    expect((await call("DELETE", `/api/v1/community/comments/${c.json().id}`, mona)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/community/posts/${publicPost}`, mona)).json().commentCount).toBe(0);
  });

  it("follow feed and profiles", async () => {
    expect((await feed(sara, "?scope=following")).length).toBe(0);
    const f = await call("POST", `/api/v1/community/users/${mona.id}/follow`, sara);
    expect(f.json()).toMatchObject({ followers: 1, followedByMe: true, posts: 2 });
    expect((await feed(sara, "?scope=following")).map((p) => p.id)).toEqual([publicPost]);
    expect((await feed(sara, `?scope=user&userId=${mona.id}`)).map((p) => p.id)).toEqual([publicPost]);
    expect((await call("POST", `/api/v1/community/users/${sara.id}/follow`, sara)).statusCode).toBe(400);
  });

  it("blocking hides both people from each other", async () => {
    expect((await call("POST", `/api/v1/community/users/${sara.id}/block`, mona)).statusCode).toBe(204);
    expect(await feed(sara)).toEqual([]);
    expect((await call("GET", `/api/v1/community/users/${mona.id}`, sara)).statusCode).toBe(404);
    expect((await call("GET", `/api/v1/community/users/${mona.id}`, omar)).json().followers).toBe(0);
    expect((await call("GET", "/api/v1/community/blocks", mona)).json().items.map((b: { id: string }) => b.id)).toEqual([sara.id]);
    await call("DELETE", `/api/v1/community/users/${sara.id}/block`, mona);
    expect((await feed(sara)).length).toBe(1);
  });

  it("three reports hide a post until a moderator decides", async () => {
    const spam = (await call("POST", "/api/v1/community/posts", omar, { body: "DM me for cheap steroids" })).json().id;
    for (const u of [x1, x2]) expect((await call("POST", "/api/v1/community/reports", u, { targetType: "post", targetId: spam, reason: "dangerous_advice" })).json().hidden).toBe(false);
    // Reporting twice doesn't count twice.
    expect((await call("POST", "/api/v1/community/reports", x2, { targetType: "post", targetId: spam, reason: "selling" })).json().hidden).toBe(false);
    expect((await call("POST", "/api/v1/community/reports", sara, { targetType: "post", targetId: spam, reason: "selling" })).json().hidden).toBe(true);
    expect((await feed(mona)).map((p) => p.id)).not.toContain(spam);
    expect((await feed(omar)).map((p) => p.id)).toContain(spam); // the author still sees it
    expect((await call("GET", "/api/v1/admin/reports", mona)).statusCode).toBe(403);
    const q = (await call("GET", "/api/v1/admin/reports", admin)).json().items;
    expect(q).toHaveLength(3);
    expect(q[0]).toMatchObject({ targetId: spam, reports: 3, targetStatus: "hidden", preview: "DM me for cheap steroids" });
    expect((await call("POST", `/api/v1/admin/reports/${q[0].id}/resolve`, admin, { action: "remove" })).json().closed).toBe(3);
    expect((await call("GET", `/api/v1/community/posts/${spam}`, omar)).statusCode).toBe(404);
    expect((await call("GET", "/api/v1/admin/reports", admin)).json().items).toHaveLength(0);
  });

  it("a moderator can restore a wrongly hidden post", async () => {
    const ok = (await call("POST", "/api/v1/community/posts", omar, { body: "Leg day done" })).json().id;
    for (const u of [x1, x2, sara]) await call("POST", "/api/v1/community/reports", u, { targetType: "post", targetId: ok, reason: "spam" });
    const r = (await call("GET", "/api/v1/admin/reports", admin)).json().items[0];
    await call("POST", `/api/v1/admin/reports/${r.id}/resolve`, admin, { action: "restore" });
    expect((await feed(mona)).map((p) => p.id)).toContain(ok);
  });

  it("authors delete their own posts; others can't", async () => {
    expect((await call("DELETE", `/api/v1/community/posts/${publicPost}`, omar)).statusCode).toBe(404);
    expect((await call("DELETE", `/api/v1/community/posts/${publicPost}`, mona)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/community/posts/${publicPost}`, mona)).statusCode).toBe(404);
  });
});
