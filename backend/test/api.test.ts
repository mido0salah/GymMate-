import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { grantPlatformRole, newUser, setup, tokenFor, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let owner: TestUser, manager: TestUser, desk: TestUser, stranger: TestUser, admin: TestUser;
let gymId: string;
let mainBranch: string;
let secondBranch: string;

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user?: TestUser, payload?: unknown, headers: Record<string, string> = {}) =>
  app.inject({ method, url, headers: { ...(user?.auth ?? {}), ...headers }, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup());
  [owner, manager, desk, stranger, admin] = (await Promise.all(["owner", "manager", "desk", "stranger", "admin"].map(newUser))) as [TestUser, TestUser, TestUser, TestUser, TestUser];
  // First authenticated call provisions each identity.
  for (const u of [owner, manager, desk, stranger, admin]) expect((await call("GET", "/api/v1/me", u)).statusCode).toBe(200);
  await grantPlatformRole(db, admin.id, "super_admin");
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

describe("auth", () => {
  it("rejects missing, forged and expired tokens", async () => {
    expect((await call("GET", "/api/v1/me")).statusCode).toBe(401);
    const forged = await tokenFor({ id: owner.id }, { secret: "another-secret-another-secret-12345" });
    expect((await call("GET", "/api/v1/me", undefined, undefined, { authorization: `Bearer ${forged}` })).statusCode).toBe(401);
    const expired = await tokenFor({ id: owner.id }, { expiresIn: "-1m" });
    const r = await call("GET", "/api/v1/me", undefined, undefined, { authorization: `Bearer ${expired}` });
    expect(r.statusCode).toBe(401);
    expect(r.json().error.code).toBe("unauthenticated");
  });

  it("provisions one identity with a profile and the member role", async () => {
    const me = (await call("GET", "/api/v1/me", owner)).json();
    expect(me.id).toBe(owner.id);
    expect(me.email).toBe(owner.email);
    expect(me.roles).toEqual([{ role: "member", gymId: null, branchId: null }]);
    expect(me.profile.language).toBe("ar");
  });

  it("validates profile updates", async () => {
    const bad = await call("PATCH", "/api/v1/me/profile", owner, { heightCm: 20 });
    expect(bad.statusCode).toBe(400);
    expect(bad.json().error.code).toBe("invalid_request");
    expect((await call("PATCH", "/api/v1/me/profile", owner, { role: "super_admin" })).statusCode).toBe(400);
    const ok = await call("PATCH", "/api/v1/me/profile", owner, { displayName: "Ahmed Fathy", heightCm: 178, goal: "build_muscle" });
    expect(ok.statusCode).toBe(200);
    expect(ok.json()).toMatchObject({ displayName: "Ahmed Fathy", heightCm: 178, goal: "build_muscle" });
  });

  it("registers push devices idempotently", async () => {
    const body = { token: "fcm-token-1234567890", platform: "android", appVersion: "1.0.0" };
    expect((await call("PUT", "/api/v1/me/devices", owner, body)).statusCode).toBe(204);
    expect((await call("PUT", "/api/v1/me/devices", desk, body)).statusCode).toBe(204);
    const rows = await db.selectFrom("push_devices").selectAll().execute();
    expect(rows).toHaveLength(1);
    expect(rows[0]!.user_id).toBe(desk.id);
  });
});

describe("gyms and branches", () => {
  it("registering a gym makes you its owner with a first branch, audited", async () => {
    const r = await call("POST", "/api/v1/gyms", owner, { name: "Power Zone Nasr City", city: "Cairo" });
    expect(r.statusCode).toBe(201);
    const gym = r.json();
    gymId = gym.id;
    expect(gym).toMatchObject({ slug: "power-zone-nasr-city", ownerUserId: owner.id, currency: "EGP" });

    const branches = (await call("GET", `/api/v1/gyms/${gymId}/branches`, owner)).json().items;
    expect(branches).toHaveLength(1);
    mainBranch = branches[0].id;

    const second = await call("POST", `/api/v1/gyms/${gymId}/branches`, owner, {
      name: "Heliopolis", city: "Cairo", openingHours: { sat: ["06:00-23:00"] },
    });
    expect(second.statusCode).toBe(201);
    secondBranch = second.json().id;

    const me = (await call("GET", "/api/v1/me", owner)).json();
    expect(me.roles).toContainEqual({ role: "gym_owner", gymId, branchId: null });
    const log = (await call("GET", `/api/v1/gyms/${gymId}/audit-logs`, owner)).json().items;
    expect(log.map((l: { action: string }) => l.action)).toEqual(["branch.created", "gym.created"]);
  });

  it("same name gets a unique slug; bad opening hours are rejected", async () => {
    const r = await call("POST", "/api/v1/gyms", stranger, { name: "Power Zone Nasr City" });
    expect(r.json().slug).toMatch(/^power-zone-nasr-city-[0-9a-f]{4}$/);
    const bad = await call("POST", `/api/v1/gyms/${gymId}/branches`, owner, { name: "X branch", openingHours: { sat: ["6am"] } });
    expect(bad.statusCode).toBe(400);
  });

  it("outsiders can't see or change the gym", async () => {
    expect((await call("GET", `/api/v1/gyms/${gymId}`, stranger)).statusCode).toBe(404);
    expect((await call("PATCH", `/api/v1/gyms/${gymId}`, stranger, { name: "Mine" })).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/gyms/${gymId}/staff`, stranger)).statusCode).toBe(403);
    const mine = (await call("GET", "/api/v1/gyms", stranger)).json().items;
    expect(mine.map((g: { id: string }) => g.id)).not.toContain(gymId);
  });
});

describe("staff and RBAC", () => {
  it("owner adds a manager; a manager cannot add another manager", async () => {
    const r = await call("POST", `/api/v1/gyms/${gymId}/staff`, owner, { email: manager.email, role: "gym_manager" });
    expect(r.statusCode).toBe(201);
    expect(r.json()).toMatchObject({ userId: manager.id, role: "gym_manager", branchId: null });
    const again = await call("POST", `/api/v1/gyms/${gymId}/staff`, owner, { email: manager.email, role: "gym_manager" });
    expect(again.statusCode).toBe(409);
    const up = await call("POST", `/api/v1/gyms/${gymId}/staff`, manager, { email: stranger.email, role: "gym_manager" });
    expect(up.statusCode).toBe(403);
  });

  it("branch roles need a branch of this gym; unknown accounts get a clear error", async () => {
    expect((await call("POST", `/api/v1/gyms/${gymId}/staff`, manager, { email: desk.email, role: "receptionist" })).statusCode).toBe(400);
    const otherGym = (await call("GET", "/api/v1/gyms", stranger)).json().items[0].id;
    const foreign = (await call("GET", `/api/v1/gyms/${otherGym}/branches`, stranger)).json().items[0].id;
    expect((await call("POST", `/api/v1/gyms/${gymId}/staff`, manager, { email: desk.email, role: "receptionist", branchId: foreign })).statusCode).toBe(404);
    const unknown = await call("POST", `/api/v1/gyms/${gymId}/staff`, manager, { email: "nobody@example.com", role: "gym_coach", branchId: mainBranch });
    expect(unknown.statusCode).toBe(404);
    expect(unknown.json().error.code).toBe("user_not_registered");
  });

  it("receptionist sees only their branch and can't manage the gym", async () => {
    const r = await call("POST", `/api/v1/gyms/${gymId}/staff`, manager, { email: desk.email, role: "receptionist", branchId: mainBranch });
    expect(r.statusCode).toBe(201);
    const branches = (await call("GET", `/api/v1/gyms/${gymId}/branches`, desk)).json().items;
    expect(branches.map((b: { id: string }) => b.id)).toEqual([mainBranch]);
    expect((await call("GET", `/api/v1/gyms/${gymId}`, desk)).statusCode).toBe(200);
    expect((await call("PATCH", `/api/v1/gyms/${gymId}`, desk, { name: "Desk Gym" })).statusCode).toBe(403);
    expect((await call("PATCH", `/api/v1/gyms/${gymId}/branches/${secondBranch}`, desk, { status: "closed" })).statusCode).toBe(403);
    expect((await call("GET", `/api/v1/gyms/${gymId}/audit-logs`, desk)).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/gyms/${gymId}/staff`, desk, { email: stranger.email, role: "gym_coach", branchId: mainBranch })).statusCode).toBe(403);
  });

  it("staff list and removal follow rank; the owner role can't be removed", async () => {
    const staff = (await call("GET", `/api/v1/gyms/${gymId}/staff`, manager)).json().items;
    expect(staff.map((s: { role: string }) => s.role)).toEqual(["gym_owner", "gym_manager", "receptionist"]);
    const ownerGrant = staff.find((s: { role: string }) => s.role === "gym_owner").grantId;
    const managerGrant = staff.find((s: { role: string }) => s.role === "gym_manager").grantId;
    const deskGrant = staff.find((s: { role: string }) => s.role === "receptionist").grantId;
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/staff/${ownerGrant}`, admin)).statusCode).toBe(403);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/staff/${managerGrant}`, manager)).statusCode).toBe(403);
    expect((await call("DELETE", `/api/v1/gyms/${gymId}/staff/${deskGrant}`, manager)).statusCode).toBe(204);
    expect((await call("GET", `/api/v1/gyms/${gymId}`, desk)).statusCode).toBe(404);
    const actions = (await call("GET", `/api/v1/gyms/${gymId}/audit-logs`, owner)).json().items.map((l: { action: string }) => l.action);
    expect(actions.slice(0, 3)).toEqual(["staff.role_revoked", "staff.role_granted", "staff.role_granted"]);
  });
});

describe("admin", () => {
  it("only platform admins manage flags; rules target a gym", async () => {
    const body = { description: "Community feed", enabled: false, rules: [{ gymId, enabled: true, priority: 10 }] };
    expect((await call("PUT", "/api/v1/admin/feature-flags/community", owner, body)).statusCode).toBe(403);
    const r = await call("PUT", "/api/v1/admin/feature-flags/community", admin, body);
    expect(r.statusCode).toBe(200);
    expect(r.json().rules).toHaveLength(1);
    expect((await call("GET", "/api/v1/feature-flags", manager)).json().flags.community).toBe(true);
    expect((await call("GET", "/api/v1/feature-flags", stranger)).json().flags.community).toBe(false);
    expect((await call("GET", "/api/v1/feature-flags", stranger)).json().flags["ai.rep_counting"]).toBe(true);
  });

  it("suspending an account locks it out, audited; support can search users", async () => {
    expect((await call("POST", `/api/v1/admin/users/${stranger.id}/status`, owner, { status: "suspended", reason: "abuse" })).statusCode).toBe(403);
    expect((await call("POST", `/api/v1/admin/users/${stranger.id}/status`, admin, { status: "suspended", reason: "chargeback fraud" })).statusCode).toBe(204);
    const blocked = await call("GET", "/api/v1/me", stranger);
    expect(blocked.statusCode).toBe(403);
    const found = (await call("GET", `/api/v1/admin/users?q=${encodeURIComponent(stranger.email.slice(0, 12))}`, admin)).json();
    expect(found.items[0]).toMatchObject({ id: stranger.id, status: "suspended" });
    const log = (await call("GET", "/api/v1/admin/audit-logs?entityType=user", admin)).json().items;
    expect(log[0]).toMatchObject({ action: "user.suspended", entityId: stranger.id, actorUserId: admin.id });
    expect((await call("POST", `/api/v1/admin/users/${stranger.id}/status`, admin, { status: "active", reason: "resolved" })).statusCode).toBe(204);
    expect((await call("GET", "/api/v1/me", stranger)).statusCode).toBe(200);
  });

  it("paginates with a cursor and rejects bad cursors", async () => {
    const first = (await call("GET", "/api/v1/admin/users?limit=2", admin)).json();
    expect(first.items).toHaveLength(2);
    const second = (await call("GET", `/api/v1/admin/users?limit=2&cursor=${first.nextCursor}`, admin)).json();
    expect(second.items[0].id).not.toBe(first.items[0].id);
    expect((await call("GET", "/api/v1/admin/users?cursor=garbage", admin)).statusCode).toBe(400);
  });
});

describe("database guarantees", () => {
  it("audit log is append-only", async () => {
    await expect(sql`update audit_logs set action = 'x'`.execute(db)).rejects.toThrow(/append-only/);
    await expect(sql`delete from audit_logs`.execute(db)).rejects.toThrow(/append-only/);
  });
  it("roles can only be granted at their scope", async () => {
    await expect(db.insertInto("user_roles").values({ user_id: owner.id, role_code: "receptionist", gym_id: gymId }).execute()).rejects.toThrow(/needs a branch/);
    await expect(db.insertInto("user_roles").values({ user_id: owner.id, role_code: "super_admin", gym_id: gymId }).execute()).rejects.toThrow(/cannot be scoped/);
  });
  it("health endpoints respond", async () => {
    expect((await app.inject({ url: "/health" })).statusCode).toBe(200);
    expect((await app.inject({ url: "/ready" })).statusCode).toBe(200);
    expect((await app.inject({ url: "/api/docs/json" })).json().paths["/api/v1/gyms"]).toBeDefined();
  });
});
