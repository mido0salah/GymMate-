import { sql } from "kysely";
import type { FastifyBaseLogger } from "fastify";
import type { Db } from "../db/database.js";
import { runPaymentJobs } from "../services/payments.js";

const LOCK_ID = 727_001; // advisory lock: one runner at a time across instances

/** Expiry, freeze ends, queued starts and renewal reminders. */
export async function runMembershipJobs(db: Db, today?: string) {
  return db.connection().execute(async (conn) => {
    const got = await sql<{ ok: boolean }>`select pg_try_advisory_lock(${LOCK_ID}) as ok`.execute(conn);
    if (!got.rows[0]?.ok) return null;
    try {
      const r = today
        ? await sql<{ activated: number; expired: number; unfrozen: number; reminded: number }>`select * from run_membership_jobs(${today}::date)`.execute(conn)
        : await sql<{ activated: number; expired: number; unfrozen: number; reminded: number }>`select * from run_membership_jobs()`.execute(conn);
      return r.rows[0] ?? null;
    } finally {
      await sql`select pg_advisory_unlock(${LOCK_ID})`.execute(conn);
    }
  });
}

/** Runs the jobs now and then every `everyMs`. Returns a stop function. */
export function startScheduler(db: Db, log: FastifyBaseLogger, everyMs = 10 * 60_000): () => void {
  let stopped = false;
  const tick = async () => {
    if (stopped) return;
    try {
      const r = await runMembershipJobs(db);
      if (r && (r.activated || r.expired || r.unfrozen || r.reminded)) log.info({ jobs: r }, "membership jobs");
      if (r) {
        const p = await runPaymentJobs(db);
        if (p.expiredOrders || p.endedSubscriptions || p.reminders) log.info({ jobs: p }, "payment jobs");
      }
    } catch (err) {
      log.error({ err }, "membership jobs failed");
    }
  };
  const first = setTimeout(tick, 5_000);
  const timer = setInterval(tick, everyMs);
  return () => {
    stopped = true;
    clearTimeout(first);
    clearInterval(timer);
  };
}
