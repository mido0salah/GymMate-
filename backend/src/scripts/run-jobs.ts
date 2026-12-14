import { loadConfig } from "../config.js";
import { createDb } from "../db/database.js";
import { runMembershipJobs } from "../jobs/scheduler.js";

/** One-off run, for a platform cron (e.g. Cloud Scheduler) when JOBS=false. */
const config = loadConfig();
const db = createDb(config.DATABASE_URL, 1);
console.log(await runMembershipJobs(db));
await db.destroy();
