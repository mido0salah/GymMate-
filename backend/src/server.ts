import * as Sentry from "@sentry/node";
import { loadConfig } from "./config.js";
import { createDb } from "./db/database.js";
import { migrate } from "./db/migrate.js";
import { buildApp } from "./app.js";

const config = loadConfig();
if (config.SENTRY_DSN) {
  Sentry.init({ dsn: config.SENTRY_DSN, environment: config.NODE_ENV, tracesSampleRate: 0.1 });
}

const db = createDb(config.DATABASE_URL, config.DATABASE_POOL_MAX);
if (process.env.MIGRATE_ON_START === "true") await migrate(config.DATABASE_URL);
const app = await buildApp(config, db);

const shutdown = async (signal: string) => {
  app.log.info({ signal }, "shutting down");
  await app.close();
  await db.destroy();
  process.exit(0);
};
process.on("SIGTERM", () => void shutdown("SIGTERM"));
process.on("SIGINT", () => void shutdown("SIGINT"));

await app.listen({ host: "0.0.0.0", port: config.PORT });
