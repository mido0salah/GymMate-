import { Kysely, PostgresDialect } from "kysely";
import pg from "pg";
import type { DB } from "./types.js";

// Return DATE columns as plain "YYYY-MM-DD" strings (no timezone shifts) and
// BIGINT ids as strings.
pg.types.setTypeParser(1082, (v: string) => v);

/**
 * TLS for hosted Postgres. DATABASE_SSL=no-verify encrypts without checking the
 * certificate chain (Supabase's pooler uses its own CA); `verify` checks it.
 * Unset: whatever the URL's sslmode says (none for local Docker).
 */
export function sslOption(): pg.ClientConfig["ssl"] {
  const mode = process.env.DATABASE_SSL;
  if (mode === "no-verify") return { rejectUnauthorized: false };
  if (mode === "verify") return { rejectUnauthorized: true };
  return undefined;
}

/** Connection settings for a URL, honouring DATABASE_SSL (which then wins over the URL's sslmode). */
export function pgConfig(url: string): { connectionString: string; ssl?: pg.ClientConfig["ssl"] } {
  const ssl = sslOption();
  if (ssl === undefined) return { connectionString: url };
  const u = new URL(url);
  u.searchParams.delete("sslmode");
  return { connectionString: u.toString(), ssl };
}

export function createDb(url: string, max = 10): Kysely<DB> {
  const pool = new pg.Pool({ ...pgConfig(url), max, statement_timeout: 15_000 });
  return new Kysely<DB>({ dialect: new PostgresDialect({ pool }) });
}

export type Db = Kysely<DB>;
