import { randomUUID } from "node:crypto";
import { SignJWT } from "jose";
import pg from "pg";
import { loadConfig } from "../src/config.js";
import { createDb, type Db } from "../src/db/database.js";
import { migrate } from "../src/db/migrate.js";
import { buildApp } from "../src/app.js";

export const TEST_DB = process.env.TEST_DATABASE_URL ?? "postgres://gymmate:gymmate@localhost:5432/gymmate_test";
export const SECRET = "test-secret-test-secret-test-secret-123";

/** Fresh schema + migrations, then an app wired to it. */
export async function setup(opts: Parameters<typeof buildApp>[2] = {}, env: Record<string, string> = {}) {
  const c = new pg.Client({ connectionString: TEST_DB });
  await c.connect();
  await c.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
  await c.end();
  await migrate(TEST_DB, () => undefined);
  const config = loadConfig({ NODE_ENV: "test", DATABASE_URL: TEST_DB, SUPABASE_JWT_SECRET: SECRET, LOG_LEVEL: "silent", RATE_LIMIT_PER_MINUTE: "10000", ...env });
  const db = createDb(TEST_DB, 5);
  const app = await buildApp(config, db, opts);
  await app.ready();
  return { app, db };
}

export async function tokenFor(user: { id: string; email?: string; phone?: string }, opts: { expiresIn?: string; secret?: string } = {}) {
  return new SignJWT({ email: user.email ?? "", phone: user.phone ?? "", role: "authenticated" })
    .setProtectedHeader({ alg: "HS256" })
    .setSubject(user.id)
    .setAudience("authenticated")
    .setIssuedAt()
    .setExpirationTime(opts.expiresIn ?? "1h")
    .sign(new TextEncoder().encode(opts.secret ?? SECRET));
}

export interface TestUser {
  id: string;
  email: string;
  auth: { authorization: string };
}

export async function newUser(name: string): Promise<TestUser> {
  const id = randomUUID();
  const email = `${name}.${id.slice(0, 6)}@example.com`;
  return { id, email, auth: { authorization: `Bearer ${await tokenFor({ id, email })}` } };
}

export async function grantPlatformRole(db: Db, userId: string, role: "super_admin" | "support_admin") {
  await db.insertInto("user_roles").values({ user_id: userId, role_code: role }).execute();
}
