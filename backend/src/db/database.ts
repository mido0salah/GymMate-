import { Kysely, PostgresDialect } from "kysely";
import pg from "pg";
import type { DB } from "./types.js";

// Return DATE columns as plain "YYYY-MM-DD" strings (no timezone shifts) and
// BIGINT ids as strings.
pg.types.setTypeParser(1082, (v: string) => v);

export function createDb(url: string, max = 10): Kysely<DB> {
  const pool = new pg.Pool({ connectionString: url, max, statement_timeout: 15_000 });
  return new Kysely<DB>({ dialect: new PostgresDialect({ pool }) });
}

export type Db = Kysely<DB>;
