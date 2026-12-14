import { createDb } from "../db/database.js";
import { audit } from "../lib/audit.js";

/**
 * Bootstrap platform roles from the command line (there is no API for making
 * the first super admin, on purpose):
 *   DATABASE_URL=... npm run grant-role -- you@example.com super_admin
 * The user must have signed in to the app once so their account exists.
 */
const [email, role = "super_admin"] = process.argv.slice(2);
if (!email || !["super_admin", "support_admin"].includes(role)) {
  console.error("usage: grant-role <email> [super_admin|support_admin]");
  process.exit(1);
}
const db = createDb(process.env.DATABASE_URL!, 1);
const user = await db.selectFrom("users").select("id").where("email", "=", email.toLowerCase()).executeTakeFirst();
if (!user) {
  console.error("No account with that email. Sign in to the app once first.");
  process.exit(1);
}
await db.transaction().execute(async (tx) => {
  await tx.insertInto("user_roles").values({ user_id: user.id, role_code: role }).onConflict((oc) => oc.doNothing()).execute();
  await audit(tx, { actorUserId: null, userAgent: "cli:grant-role" }, { action: "platform.role_granted", entityType: "user", entityId: user.id, after: { role } });
});
console.log(`${email} is now ${role}`);
await db.destroy();
