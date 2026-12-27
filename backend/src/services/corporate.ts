import { sql, type Kysely, type Transaction } from "kysely";
import type { DB } from "../db/types.js";
import { addDays } from "./memberships.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Fewer active employees than this and the company sees no usage numbers, so one person's visits can't be picked out. */
export const MIN_REPORT_GROUP = 5;

const dayNo = (d: string) => Math.floor(Date.parse(`${d}T00:00:00Z`) / 86_400_000);

/** The contract period that holds `today`: periods last the plan's duration from starts_on, the last one cut at ends_on. */
export function periodOf(c: { starts_on: string; ends_on: string }, durationDays: number, today: string): { start: string; end: string } | null {
  if (today < c.starts_on || today > c.ends_on) return null;
  const idx = Math.floor((dayNo(today) - dayNo(c.starts_on)) / durationDays);
  const start = addDays(c.starts_on, idx * durationDays);
  const end = addDays(start, durationDays - 1);
  return { start, end: end > c.ends_on ? c.ends_on : end };
}

/** The company's contract running today (the newest one if they overlap). */
export async function currentContract(tx: Tx, corporateId: string, today: string) {
  return tx.selectFrom("corporate_contracts as c").innerJoin("pass_plans as p", "p.id", "c.pass_plan_id")
    .select(["c.id", "c.corporate_id", "c.seats", "c.price_per_seat", "c.starts_on", "c.ends_on", "c.pass_plan_id", "p.credits", "p.duration_days", "p.name_en", "p.name_ar"])
    .where("c.corporate_id", "=", corporateId).where("c.status", "=", "active").where("c.starts_on", "<=", today).where("c.ends_on", ">=", today)
    .orderBy("c.starts_on", "desc").orderBy("c.created_at", "desc").executeTakeFirst();
}

/**
 * Gives an employee this period's company credits, once per period. Runs before
 * the member's credits are read, so nothing needs a scheduled job.
 */
export async function grantCorporateCredits(tx: Transaction<DB>, userId: string, today: string): Promise<void> {
  const rows = await tx.selectFrom("corporate_employees as e").innerJoin("corporate_accounts as a", "a.id", "e.corporate_id")
    .select(["e.corporate_id"]).where("e.user_id", "=", userId).where("e.status", "=", "active").where("a.status", "=", "active").execute();
  if (rows.length === 0) return;
  // The same lock as a pass visit, so a grant and a scan don't race.
  await sql`select pg_advisory_xact_lock(hashtext(${`pass:${userId}`}))`.execute(tx);
  for (const r of rows) {
    const c = await currentContract(tx, r.corporate_id, today);
    if (!c) continue;
    const p = periodOf(c, c.duration_days, today)!;
    const has = await tx.selectFrom("pass_subscriptions").select("id")
      .where("corporate_contract_id", "=", c.id).where("user_id", "=", userId).where("starts_on", "=", p.start).executeTakeFirst();
    if (has) continue;
    await tx.insertInto("pass_subscriptions").values({
      user_id: userId, plan_id: c.pass_plan_id, order_id: null, corporate_contract_id: c.id, starts_on: p.start, ends_on: p.end, credits_total: c.credits,
    }).execute();
  }
}

/** Stops company credits that are still running (visits already made stay paid). */
export async function revokeCorporateCredits(tx: Transaction<DB>, where: { contractIds: string[]; userId?: string }, today: string): Promise<void> {
  if (where.contractIds.length === 0) return;
  let q = tx.updateTable("pass_subscriptions").set({ status: "revoked" })
    .where("corporate_contract_id", "in", where.contractIds).where("status", "=", "active").where("ends_on", ">=", today);
  if (where.userId) q = q.where("user_id", "=", where.userId);
  await q.execute();
}

/** Seats taken: invited and active employees. */
export async function seatsTaken(tx: Tx, corporateId: string): Promise<number> {
  const r = await tx.selectFrom("corporate_employees").select(sql<number>`count(*)::int`.as("n"))
    .where("corporate_id", "=", corporateId).where("status", "in", ["invited", "active"]).executeTakeFirstOrThrow();
  return r.n;
}
