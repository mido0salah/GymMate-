import { sql } from "kysely";
import type { FastifyBaseLogger } from "fastify";
import type { Db } from "../db/database.js";
import { runPaymentJobs } from "../services/payments.js";
import { runCoachJobs } from "../routes/coach-business.js";
import { runCoachAutomations } from "../routes/coach-engagement.js";
import { runReviewPrompts } from "../routes/coach-brand.js";
import { runBillingJobs } from "../routes/gym-billing.js";
import { runCorporateJobs } from "../services/corporate.js";
import { localDate } from "../services/memberships.js";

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
      if (today) await sql`select * from run_pt_jobs(${today}::date)`.execute(conn);
      else await sql`select * from run_pt_jobs()`.execute(conn);
      return r.rows[0] ?? null;
    } finally {
      await sql`select pg_advisory_unlock(${LOCK_ID})`.execute(conn);
    }
  });
}

/** Deletes data we no longer need: old read notifications, old AI logs, and dead device tokens. */
export async function runRetentionJobs(db: Db, retentionDays: number) {
  const cutoff = sql<Date>`now() - make_interval(days => ${retentionDays})`;
  const [n, a, d] = await Promise.all([
    db.deleteFrom("notifications").where((eb) => eb.or([eb.and([eb("read_at", "is not", null), eb("created_at", "<", cutoff)]), eb("created_at", "<", sql<Date>`now() - make_interval(days => ${retentionDays * 2})`)])).executeTakeFirst(),
    db.deleteFrom("ai_requests").where("created_at", "<", cutoff).executeTakeFirst(),
    db.deleteFrom("push_devices").where("last_seen_at", "<", cutoff).executeTakeFirst(),
  ]);
  return { notifications: Number(n.numDeletedRows), aiRequests: Number(a.numDeletedRows), devices: Number(d.numDeletedRows) };
}

/** Runs the jobs now and then every `everyMs`. Returns a stop function. */
export function startScheduler(db: Db, log: FastifyBaseLogger, everyMs = 10 * 60_000, retentionDays = 180): () => void {
  let lastRetention = 0;
  let stopped = false;
  const tick = async () => {
    if (stopped) return;
    try {
      const r = await runMembershipJobs(db);
      if (r && (r.activated || r.expired || r.unfrozen || r.reminded)) log.info({ jobs: r }, "membership jobs");
      if (r) {
        const p = await runPaymentJobs(db);
        if (p.expiredOrders || p.endedSubscriptions || p.reminders) log.info({ jobs: p }, "payment jobs");
        const c = await runCoachJobs(db);
        if (c.reminded) log.info({ jobs: c }, "coach jobs");
        const a = await runCoachAutomations(db);
        if (a.sent) log.info({ jobs: a }, "coach automations");
        const rp = await runReviewPrompts(db);
        if (rp.prompted) log.info({ jobs: rp }, "review prompts");
        const bl = await runBillingJobs(db);
        if (bl.issued) log.info({ jobs: bl }, "billing jobs");
        const cj = await runCorporateJobs(db, localDate());
        if (cj.reminded) log.info({ jobs: cj }, "corporate jobs");
        if (Date.now() - lastRetention > 24 * 3600_000) {
          lastRetention = Date.now();
          log.info({ jobs: await runRetentionJobs(db, retentionDays) }, "retention jobs");
        }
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
