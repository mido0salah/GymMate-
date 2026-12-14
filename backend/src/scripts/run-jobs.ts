import { loadConfig } from "../config.js";
import { createDb } from "../db/database.js";
import { runMembershipJobs } from "../jobs/scheduler.js";
import { runPaymentJobs } from "../services/payments.js";

/** One-off run, for a platform cron (e.g. Cloud Scheduler) when JOBS=false. */
const config = loadConfig();
const db = createDb(config.DATABASE_URL, 1);
console.log(await runMembershipJobs(db));
console.log(await runPaymentJobs(db));
await db.destroy();
