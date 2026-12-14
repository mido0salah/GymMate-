import { writeFile } from "node:fs/promises";
import { loadConfig } from "../config.js";
import { createDb } from "../db/database.js";
import { buildApp } from "../app.js";

/** Writes docs/openapi.json from the live route schemas (no DB calls made). */
const config = loadConfig({ NODE_ENV: "test", DATABASE_URL: "postgres://unused@localhost/unused", SUPABASE_JWT_SECRET: "x".repeat(32), LOG_LEVEL: "silent" });
const db = createDb(config.DATABASE_URL, 1);
const app = await buildApp(config, db, { realtime: false });
await app.ready();
await writeFile(new URL("../../docs/openapi.json", import.meta.url), JSON.stringify(app.swagger(), null, 2) + "\n");
await app.close();
await db.destroy();
console.log("wrote docs/openapi.json");
