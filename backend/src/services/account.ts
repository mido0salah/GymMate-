import { sql, type Kysely } from "kysely";
import type { DB } from "../db/types.js";
import { audit, type AuditContext } from "../lib/audit.js";
import { ApiError } from "../lib/errors.js";
import { BUCKETS, supabaseKeyHeaders, type ObjectStorage } from "../lib/storage.js";
import { balance } from "./payments.js";

/** Deletes the sign-in identity at the auth provider (Supabase) after the data is gone. */
export interface AuthAdmin {
  deleteUser(userId: string): Promise<void>;
}

export class SupabaseAuthAdmin implements AuthAdmin {
  constructor(private readonly url: string, private readonly serviceKey: string, private readonly fetchFn: typeof fetch = fetch) {}
  async deleteUser(userId: string): Promise<void> {
    const res = await this.fetchFn(`${this.url.replace(/\/$/, "")}/auth/v1/admin/users/${userId}`, {
      method: "DELETE",
      headers: supabaseKeyHeaders(this.serviceKey),
    });
    if (!res.ok && res.status !== 404) throw new Error(`auth delete failed: ${res.status}`);
  }
}

/**
 * Reasons an account can't be deleted yet. Money owed to the person and
 * businesses other people depend on have to be settled first.
 */
export async function deletionBlockers(db: Kysely<DB>, userId: string): Promise<{ code: string; en: string; ar: string }[]> {
  const out: { code: string; en: string; ar: string }[] = [];
  const gym = await db.selectFrom("gyms").select("name").where("owner_user_id", "=", userId).where("status", "=", "active").executeTakeFirst();
  if (gym) out.push({ code: "owns_gym", en: `You own ${gym.name}. Transfer or close the gym first.`, ar: `إنت صاحب ${gym.name}. انقل الملكية أو اقفل الجيم الأول.` });
  const seller = await db.selectFrom("sellers").select(["id"]).where("owner_user_id", "=", userId).executeTakeFirst();
  if (seller) {
    const open = await db.selectFrom("shop_orders").select("id").where("seller_id", "=", seller.id).where("status", "in", ["paid", "preparing", "shipped", "at_gym"]).executeTakeFirst();
    if (open) out.push({ code: "open_shop_orders", en: "Deliver or cancel your open shop orders first.", ar: "سلّم أو الغي طلبات المتجر المفتوحة الأول." });
  }
  const accounts: ["coach" | "seller", string][] = [["coach", userId], ...(seller ? [["seller", seller.id] as ["seller", string]] : [])];
  for (const [type, id] of accounts) {
    const b = await balance(db, type, id);
    const payout = await db.selectFrom("payouts").select("id").where("account_type", "=", type).where("account_id", "=", id).where("status", "=", "requested").executeTakeFirst();
    if (b.available + b.pending > 0.009 || payout)
      out.push({ code: "unpaid_earnings", en: "You still have earnings. Withdraw them (or wait for the payout) first.", ar: "لسه ليك أرباح. اسحبها (أو استنى التحويل) الأول." });
  }
  return out;
}

/**
 * Deletes a person's account: personal data is removed, and what other
 * people or the law need (payments, ledger, a gym's own member record, audit
 * log) stays without the person's identity. Returns storage paths to remove.
 */
export async function deleteAccount(db: Kysely<DB>, storage: ObjectStorage | null, userId: string, ctx: AuditContext, authAdmin: AuthAdmin | null, log: (msg: string, err?: unknown) => void) {
  const blockers = await deletionBlockers(db, userId);
  if (blockers.length) throw new ApiError(409, "cannot_delete_yet", blockers.map((b) => b.en).join(" "), blockers);

  const photos = await db.transaction().execute(async (tx) => {
    const photos = (await tx.selectFrom("progress_photos").select("storage_path").where("user_id", "=", userId).execute()).map((p) => p.storage_path);
    const brand = (await tx.selectFrom("coach_transformations").select(["before_path", "after_path"]).where("client_user_id", "=", userId).execute()).flatMap((t) => [t.before_path, t.after_path]);
    const reviewed = (await tx.selectFrom("coach_reviews").select("coach_user_id").where("client_user_id", "=", userId).execute()).map((r) => r.coach_user_id);
    const media = (await tx.selectFrom("messages").select("attachment_path").where("sender_id", "=", userId).where("attachment_path", "is not", null).execute()).map((m) => m.attachment_path!);
    const del = async (table: keyof DB, col: string) => {
      await sql`DELETE FROM ${sql.table(table)} WHERE ${sql.ref(col)} = ${userId}`.execute(tx);
    };
    // Community
    await del("post_likes", "user_id");
    await del("post_comments", "author_user_id");
    await del("posts", "author_user_id");
    await del("follows", "follower_id");
    await del("follows", "followee_id");
    await del("user_blocks", "blocker_id");
    await del("user_blocks", "blocked_id");
    await del("content_reports", "reporter_id");
    // Training and health data
    await del("workout_sessions", "user_id");
    await del("personal_records", "user_id");
    await del("measurements", "user_id");
    await del("progress_photos", "user_id");
    await del("form_sessions", "user_id");
    await del("food_logs", "user_id");
    await del("challenge_participants", "user_id");
    await del("water_logs", "user_id");
    await del("ai_meal_plans", "user_id");
    await del("coach_habits", "client_user_id");
    await del("coach_transformations", "client_user_id");
    await del("coach_reviews", "client_user_id");
    for (const c of reviewed) {
      await sql`UPDATE coach_profiles p SET rating_avg = coalesce(r.avg, 0), rating_count = coalesce(r.n, 0)
                 FROM (SELECT round(avg(rating)::numeric, 2) AS avg, count(*)::int AS n FROM coach_reviews WHERE coach_user_id = ${c} AND hidden_at IS NULL) r
                WHERE p.user_id = ${c}`.execute(tx);
    }
    await sql`DELETE FROM workout_programs WHERE owner_user_id = ${userId}`.execute(tx);
    // Devices and inbox
    await del("push_devices", "user_id");
    await del("notifications", "user_id");
    // Coaching: end every link; drop what they wrote in chats.
    await tx.updateTable("coach_clients").set({ status: "ended", ended_at: new Date(), ended_by: userId })
      .where((eb) => eb.or([eb("client_user_id", "=", userId), eb("coach_user_id", "=", userId)])).where("status", "in", ["pending", "active", "paused"]).execute();
    await sql`DELETE FROM messages WHERE sender_id = ${userId}`.execute(tx);
    await del("conversation_members", "user_id");
    await tx.updateTable("coach_profiles").set({ status: "suspended", bio: "", headline: "", avatar_path: null }).where("user_id", "=", userId).execute();
    await tx.updateTable("coach_packages").set({ status: "archived" }).where("coach_user_id", "=", userId).execute();
    // A gym keeps its own member record (it's the gym's paperwork) but loses the link to the account.
    await tx.updateTable("gym_members").set({ user_id: null }).where("user_id", "=", userId).execute();
    await tx.updateTable("sellers").set({ status: "suspended" }).where("owner_user_id", "=", userId).execute();
    await tx.updateTable("products").set({ status: "archived" }).where("seller_id", "in", tx.selectFrom("sellers").select("id").where("owner_user_id", "=", userId)).execute();
    await tx.updateTable("shop_orders").set({ ship_name: "Deleted user", ship_phone: "+00000000", ship_address: sql<string | null>`case when ship_address is null then null else 'Deleted' end` }).where("user_id", "=", userId).where("status", "in", ["delivered", "cancelled", "refunded"]).execute();
    await del("user_roles", "user_id");
    await tx.updateTable("profiles").set({ display_name: "Deleted user", avatar_path: null, birth_date: null, sex: null, height_cm: null, weight_kg: null, goal: null, activity_level: null, experience: null }).where("user_id", "=", userId).execute();
    // The account row stays as a tombstone so payments and the audit log still point somewhere.
    await tx.updateTable("users").set({ status: "deleted", email: null, phone: null, cohorts: [], deleted_at: new Date() }).where("id", "=", userId).execute();
    await audit(tx, ctx, { action: "account.delete", entityType: "user", entityId: userId });
    return { photos, media, brand };
  });

  if (storage && photos.photos.length) await storage.remove(BUCKETS.progressPhotos.id, photos.photos).catch((e) => log("could not remove progress photos", e));
  if (storage && photos.brand.length) await storage.remove(BUCKETS.coachBrand.id, photos.brand).catch((e) => log("could not remove transformation photos", e));
  if (storage && photos.media.length) await storage.remove(BUCKETS.chatMedia.id, photos.media).catch((e) => log("could not remove chat media", e));
  if (authAdmin) await authAdmin.deleteUser(userId).catch((e) => log("could not delete the auth user", e));
}

/** Everything we hold about a person, in one JSON document (data portability). */
export async function exportData(db: Kysely<DB>, userId: string) {
  const q = <T extends keyof DB>(table: T, col: string) => sql<Record<string, unknown>>`SELECT * FROM ${sql.table(table)} WHERE ${sql.ref(col)} = ${userId} ORDER BY 1`.execute(db).then((r) => r.rows);
  const sessions = await q("workout_sessions", "user_id");
  const sessionIds = sessions.map((s) => s.id as string);
  const [account, profile, roles] = await Promise.all([
    db.selectFrom("users").select(["id", "email", "phone", "country", "created_at"]).where("id", "=", userId).executeTakeFirst(),
    db.selectFrom("profiles").selectAll().where("user_id", "=", userId).executeTakeFirst(),
    db.selectFrom("user_roles").select(["role_code", "gym_id", "branch_id"]).where("user_id", "=", userId).execute(),
  ]);
  const strip = (rows: Record<string, unknown>[], ...keys: string[]) => rows.map((r) => Object.fromEntries(Object.entries(r).filter(([k]) => !keys.includes(k))));
  return {
    exportedAt: new Date().toISOString(),
    account, profile, roles,
    workouts: { sessions, sets: sessionIds.length ? await db.selectFrom("workout_sets").selectAll().where("session_id", "in", sessionIds).execute() : [] },
    programs: await q("workout_programs", "owner_user_id"),
    personalRecords: await q("personal_records", "user_id"),
    measurements: await q("measurements", "user_id"),
    progressPhotos: strip(await q("progress_photos", "user_id"), "storage_path"),
    formSessions: await q("form_sessions", "user_id"),
    foodLog: await q("food_logs", "user_id"),
    water: await q("water_logs", "user_id"),
    challenges: await q("challenge_participants", "user_id"),
    aiMealPlans: await q("ai_meal_plans", "user_id"),
    coachMealPlans: await q("coach_meal_plans", "client_user_id"),
    mealChecks: await sql<Record<string, unknown>>`SELECT c.* FROM meal_plan_checks c JOIN coach_meal_plans p ON p.id = c.plan_id WHERE p.client_user_id = ${userId} ORDER BY 1, 2`.execute(db).then((r) => r.rows),
    habits: await q("coach_habits", "client_user_id"),
    habitChecks: await sql<Record<string, unknown>>`SELECT c.* FROM habit_checks c JOIN coach_habits h ON h.id = c.habit_id WHERE h.client_user_id = ${userId} ORDER BY 1, 2`.execute(db).then((r) => r.rows),
    reviewsWritten: await q("coach_reviews", "client_user_id"),
    transformationsOfMe: strip(await q("coach_transformations", "client_user_id"), "before_path", "after_path"),
    aiUsage: await db.selectFrom("ai_requests").select(["feature", "status", "created_at"]).where("user_id", "=", userId).orderBy("created_at").execute(),
    coaching: await db.selectFrom("coach_clients").selectAll().where((eb) => eb.or([eb("client_user_id", "=", userId), eb("coach_user_id", "=", userId)])).execute(),
    messagesSent: strip(await q("messages", "sender_id"), "client_id", "attachment_path"),
    gymMemberships: await db.selectFrom("gym_members as gm").innerJoin("gyms as g", "g.id", "gm.gym_id").leftJoin("memberships as m", "m.member_id", "gm.id")
      .select(["g.name as gym", "gm.full_name", "gm.status", "m.starts_on", "m.ends_on", "m.status as membership_status"]).where("gm.user_id", "=", userId).execute(),
    checkIns: await db.selectFrom("check_ins as c").innerJoin("gym_members as gm", "gm.id", "c.member_id").select(["c.created_at", "c.result", "c.method"]).where("gm.user_id", "=", userId).orderBy("c.created_at").execute(),
    orders: strip(await q("orders", "user_id"), "checkout_url", "provider_ref"),
    shopOrders: await q("shop_orders", "user_id"),
    passSubscriptions: await q("pass_subscriptions", "user_id"),
    passVisits: await q("pass_visits", "user_id"),
    corporateEmployees: await q("corporate_employees", "user_id"),
    posts: await q("posts", "author_user_id"),
    comments: await q("post_comments", "author_user_id"),
    following: (await db.selectFrom("follows").select("followee_id").where("follower_id", "=", userId).execute()).map((f) => f.followee_id),
    blocked: (await db.selectFrom("user_blocks").select("blocked_id").where("blocker_id", "=", userId).execute()).map((b) => b.blocked_id),
    devices: strip(await q("push_devices", "user_id"), "token"),
  };
}
