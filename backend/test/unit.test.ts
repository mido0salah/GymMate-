import { describe, expect, it } from "vitest";
import { loadConfig } from "../src/config.js";
import { bucket, compareVersions, evaluateFlags, type FlagRule } from "../src/lib/flags.js";
import { Authorizer } from "../src/rbac/authorizer.js";
import { slugify } from "../src/lib/slug.js";
import { decodeCursor, encodeCursor } from "../src/lib/pagination.js";

describe("config", () => {
  it("rejects a missing database url and production without JWKS", () => {
    expect(() => loadConfig({ SUPABASE_JWT_SECRET: "x".repeat(32) })).toThrow(/DATABASE_URL/);
    expect(() => loadConfig({ NODE_ENV: "production", DATABASE_URL: "postgres://a@b/c", SUPABASE_JWT_SECRET: "x".repeat(32) })).toThrow(/JWKS/);
  });
});

describe("feature flags", () => {
  const rule = (r: Partial<FlagRule>): FlagRule => ({
    flag_key: "community", priority: 0, country: null, gym_id: null, cohort: null, min_app_version: null, max_app_version: null,
    percentage: null, enabled: true, ...r,
  });
  const ctx = { userId: "u1", country: "EG", gymIds: ["g1"], cohorts: ["beta"], appVersion: "1.4.0" };
  const flags = [{ key: "community", enabled: false }];

  it("uses the default when no rule matches", () => {
    expect(evaluateFlags(flags, [rule({ country: "SA" })], ctx)).toEqual({ community: false });
  });
  it("matches gym, cohort and version range; highest priority wins", () => {
    expect(evaluateFlags(flags, [rule({ gym_id: "g1" })], ctx).community).toBe(true);
    expect(evaluateFlags(flags, [rule({ cohort: "beta", min_app_version: "1.3.0", max_app_version: "1.4.0" })], ctx).community).toBe(true);
    expect(evaluateFlags(flags, [rule({ min_app_version: "1.5.0" })], ctx).community).toBe(false);
    expect(evaluateFlags(flags, [rule({ min_app_version: "1.0.0" })], { ...ctx, appVersion: null }).community).toBe(false);
    expect(evaluateFlags(flags, [rule({ priority: 1, enabled: false }), rule({ priority: 5, enabled: true })], ctx).community).toBe(true);
  });
  it("percentage rollouts are stable per user and roughly proportional", () => {
    expect(bucket("u1", "k")).toBe(bucket("u1", "k"));
    let on = 0;
    for (let i = 0; i < 2000; i++) if (bucket(`user-${i}`, "community") < 30) on++;
    expect(on / 2000).toBeGreaterThan(0.25);
    expect(on / 2000).toBeLessThan(0.35);
  });
  it("compares versions numerically", () => {
    expect(compareVersions("1.10.0", "1.9.9")).toBe(1);
    expect(compareVersions("2.0.0", "2.0.0")).toBe(0);
  });
});

describe("authorizer", () => {
  const a = new Authorizer("u", [
    { role: "gym_owner", rank: 40, gymId: "g1", branchId: null, permissions: new Set(["gym.read", "staff.manage"]) },
    { role: "receptionist", rank: 10, gymId: "g2", branchId: "b1", permissions: new Set(["gym.read", "member.read"]) },
  ]);
  it("gym-wide vs branch scopes", () => {
    expect(a.scopeIn("gym.read", "g1")).toEqual({ all: true });
    expect(a.scopeIn("member.read", "g2")).toEqual({ all: false, branchIds: ["b1"] });
    expect(a.can("member.read", "g2", "b1")).toBe(true);
    expect(a.can("member.read", "g2", "b2")).toBe(false);
    expect(a.can("member.read", "g2")).toBe(false);
    expect(a.can("staff.manage", "g2")).toBe(false);
    expect(a.rankIn("g1")).toBe(40);
    expect(a.rankIn("g3")).toBe(0);
  });
  it("super admins can do anything anywhere", () => {
    const s = new Authorizer("s", [{ role: "super_admin", rank: 100, gymId: null, branchId: null, permissions: new Set(["gym.read"]) }]);
    expect(s.can("gym.read", "any")).toBe(true);
    expect(s.rankIn("any")).toBeGreaterThan(1000);
  });
});

describe("helpers", () => {
  it("slugs", () => {
    expect(slugify("Power Zone – Nasr City")).toBe("power-zone-nasr-city");
    expect(slugify("جيم الأبطال")).toMatch(/^gym-[0-9a-f]{6}$/);
  });
  it("cursor round trip and rejects junk", () => {
    const c = encodeCursor({ created_at: new Date("2026-01-01T00:00:00Z"), id: "abc" });
    expect(decodeCursor(c)).toEqual({ createdAt: "2026-01-01T00:00:00.000Z", id: "abc" });
    expect(() => decodeCursor("nope")).toThrow();
  });
});

describe("supabase keys and tokens", () => {
  it("sends new sb_ keys only on the apikey header", async () => {
    const { supabaseKeyHeaders } = await import("../src/lib/storage.js");
    expect(supabaseKeyHeaders("sb_secret_abc")).toEqual({ apikey: "sb_secret_abc" });
    expect(supabaseKeyHeaders("eyJhbGc.legacy.jwt")).toEqual({ apikey: "eyJhbGc.legacy.jwt", authorization: "Bearer eyJhbGc.legacy.jwt" });
  });

  it("accepts HS256 tokens from a legacy-secret project even when SUPABASE_URL is set", async () => {
    const { SignJWT } = await import("jose");
    const { createVerifier } = await import("../src/auth/jwt.js");
    const url = "https://example.supabase.co";
    const secret = "s".repeat(40);
    const config = loadConfig({ DATABASE_URL: "postgres://a@b/c", SUPABASE_URL: url, SUPABASE_JWT_SECRET: secret });
    const sub = "11111111-2222-3333-4444-555555555555";
    const token = await new SignJWT({ email: "A@B.com" }).setProtectedHeader({ alg: "HS256" }).setSubject(sub)
      .setAudience("authenticated").setIssuer(`${url}/auth/v1`).setExpirationTime("5m").sign(new TextEncoder().encode(secret));
    await expect(createVerifier(config)(token)).resolves.toEqual({ sub, email: "a@b.com", phone: null });
    await expect(createVerifier(config)("not-a-token")).rejects.toThrow();
  });
});

describe("database TLS", () => {
  it("DATABASE_SSL=no-verify drops the URL's sslmode and skips the chain check", async () => {
    const { pgConfig } = await import("../src/db/database.js");
    const before = process.env.DATABASE_SSL;
    try {
      delete process.env.DATABASE_SSL;
      expect(pgConfig("postgres://a:b@h:5432/d?sslmode=require")).toEqual({ connectionString: "postgres://a:b@h:5432/d?sslmode=require" });
      process.env.DATABASE_SSL = "no-verify";
      expect(pgConfig("postgres://a:b@h:5432/d?sslmode=require")).toEqual({ connectionString: "postgres://a:b@h:5432/d", ssl: { rejectUnauthorized: false } });
    } finally {
      if (before === undefined) delete process.env.DATABASE_SSL;
      else process.env.DATABASE_SSL = before;
    }
  });
});
