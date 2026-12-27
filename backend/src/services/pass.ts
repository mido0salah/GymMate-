import { sql, type Kysely, type Transaction } from "kysely";
import type { DB } from "../db/types.js";
import { addDays } from "./memberships.js";
import { notify, type Order } from "./payments.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Starts a bought pass today. Returns the subscription id. */
export async function fulfilPass(tx: Transaction<DB>, order: Order, today: string): Promise<string> {
  const plan = await tx.selectFrom("pass_plans").selectAll().where("id", "=", order.pass_plan_id!).executeTakeFirstOrThrow();
  const sub = await tx.insertInto("pass_subscriptions").values({
    user_id: order.user_id, plan_id: plan.id, order_id: order.id, starts_on: today, ends_on: addDays(today, plan.duration_days - 1), credits_total: plan.credits,
  }).returning("id").executeTakeFirstOrThrow();
  return sub.id;
}

/** Credits the member can still spend today, across active passes. */
export async function creditsLeft(tx: Tx, userId: string, today: string): Promise<number> {
  const r = await tx.selectFrom("pass_subscriptions")
    .select(sql<string>`coalesce(sum(credits_total - credits_used), 0)`.as("left"))
    .where("user_id", "=", userId).where("status", "=", "active").where("starts_on", "<=", today).where("ends_on", ">=", today)
    .executeTakeFirstOrThrow();
  return Number(r.left);
}

export type GateResult = "outside_hours" | "closed_today" | "full";
export type VisitResult =
  | { result: "ok" | "duplicate"; visitId: string; at: Date; credits: number; creditsLeft: number }
  | { result: "no_credits" | GateResult; visitId: null; at: Date; credits: number; creditsLeft: number };

/** Cairo wall-clock time as HH:MM. */
export function cairoTime(at: Date): string {
  return new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Cairo", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(at);
}

/** Is HH:MM inside [from, to)? A window with from later than to runs past midnight. */
export function withinHours(t: string, from: string, to: string): boolean {
  return from < to ? t >= from && t < to : t >= from || t < to;
}

/**
 * The gym's own pass rules: hours, closed dates and a daily cap. Takes a
 * per-gym lock so two scans can't both take the last spot.
 */
export async function passGate(
  tx: Transaction<DB>, g: { gymId: string; accessFrom: string | null; accessTo: string | null; dailyCapacity: number | null }, today: string, at: Date,
): Promise<GateResult | null> {
  if (g.accessFrom && g.accessTo && !withinHours(cairoTime(at), g.accessFrom.slice(0, 5), g.accessTo.slice(0, 5))) return "outside_hours";
  const closed = await tx.selectFrom("pass_blackouts").select("on_date").where("gym_id", "=", g.gymId).where("on_date", "=", today).executeTakeFirst();
  if (closed) return "closed_today";
  if (g.dailyCapacity !== null) {
    await sql`select pg_advisory_xact_lock(hashtext(${`pass-gym:${g.gymId}`}))`.execute(tx);
    const n = await tx.selectFrom("pass_visits").select(sql<number>`count(*)::int`.as("n")).where("gym_id", "=", g.gymId).where("visited_on", "=", today).executeTakeFirstOrThrow();
    if (n.n >= g.dailyCapacity) return "full";
  }
  return null;
}

/**
 * Spends credits for a visit and pays the gym. One visit per member, gym and
 * day: scanning again the same day is free.
 */
export async function recordPassVisit(
  tx: Transaction<DB>,
  v: {
    userId: string; gymId: string; branchId: string; creditsPerVisit: number; payoutPerVisit: number; holdDays: number; device: Record<string, unknown>; today: string; now?: Date;
    /** The gym's rules, checked after a same-day rescan (which stays free) and before spending credits. */
    gate?: () => Promise<GateResult | null>;
  },
): Promise<VisitResult> {
  const now = v.now ?? new Date();
  // Serialize a member's visits so two scans can't spend the same credits.
  await sql`select pg_advisory_xact_lock(hashtext(${`pass:${v.userId}`}))`.execute(tx);
  const same = await tx.selectFrom("pass_visits").select(["id", "created_at", "credits"])
    .where("user_id", "=", v.userId).where("gym_id", "=", v.gymId).where("visited_on", "=", v.today).executeTakeFirst();
  if (same) return { result: "duplicate", visitId: same.id, at: same.created_at, credits: same.credits, creditsLeft: await creditsLeft(tx, v.userId, v.today) };
  const blocked = v.gate ? await v.gate() : null;
  if (blocked) return { result: blocked, visitId: null, at: now, credits: v.creditsPerVisit, creditsLeft: await creditsLeft(tx, v.userId, v.today) };

  const sub = await tx.selectFrom("pass_subscriptions").select(["id"])
    .where("user_id", "=", v.userId).where("status", "=", "active").where("starts_on", "<=", v.today).where("ends_on", ">=", v.today)
    .where(sql<boolean>`credits_total - credits_used >= ${v.creditsPerVisit}`)
    .orderBy("ends_on").orderBy("created_at").forUpdate().executeTakeFirst();
  if (!sub) return { result: "no_credits", visitId: null, at: now, credits: v.creditsPerVisit, creditsLeft: await creditsLeft(tx, v.userId, v.today) };

  await tx.updateTable("pass_subscriptions").set((eb) => ({ credits_used: eb("credits_used", "+", v.creditsPerVisit) })).where("id", "=", sub.id).execute();
  const visit = await tx.insertInto("pass_visits").values({
    user_id: v.userId, subscription_id: sub.id, gym_id: v.gymId, branch_id: v.branchId, visited_on: v.today,
    credits: v.creditsPerVisit, payout_amount: v.payoutPerVisit, device: JSON.stringify(v.device),
  }).returning(["id", "created_at"]).executeTakeFirstOrThrow();
  if (v.payoutPerVisit > 0) {
    await tx.insertInto("ledger_entries").values([
      { account_type: "gym", account_id: v.gymId, order_id: null, payout_id: null, pass_visit_id: visit.id, kind: "pass_visit", amount: v.payoutPerVisit, available_at: new Date(now.getTime() + v.holdDays * 86_400_000) },
      { account_type: "platform", account_id: null, order_id: null, payout_id: null, pass_visit_id: visit.id, kind: "pass_visit", amount: -v.payoutPerVisit },
    ]).execute();
  }
  const left = await creditsLeft(tx, v.userId, v.today);
  if (left < v.creditsPerVisit) {
    await notify(tx, v.userId, {
      type: "pass.low", titleEn: "Your GymMate Pass is running low", titleAr: "كريدت GymMate Pass قرب يخلص",
      bodyEn: `${left} credits left`, bodyAr: `فاضلك ${left} كريدت`, data: { creditsLeft: left }, dedupeKey: `pass-low:${sub.id}`,
    });
  }
  return { result: "ok", visitId: visit.id, at: visit.created_at, credits: v.creditsPerVisit, creditsLeft: left };
}
