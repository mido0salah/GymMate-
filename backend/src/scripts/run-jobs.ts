import { loadConfig } from "../config.js";
import { createDb } from "../db/database.js";
import { runMembershipJobs, runRetentionJobs } from "../jobs/scheduler.js";
import { runPaymentJobs } from "../services/payments.js";
import { runCoachJobs } from "../routes/coach-business.js";
import { runCoachAutomations } from "../routes/coach-engagement.js";
import { runReviewPrompts } from "../routes/coach-brand.js";

/** One-off run, for a platform cron (e.g. Cloud Scheduler) when JOBS=false. */
const config = loadConfig();
const db = createDb(config.DATABASE_URL, 1);
console.log(await runMembershipJobs(db));
console.log(await runPaymentJobs(db));
console.log(await runCoachJobs(db));
console.log(await runCoachAutomations(db));
console.log(await runReviewPrompts(db));
console.log(await runRetentionJobs(db, config.RETENTION_DAYS));
await db.destroy();
