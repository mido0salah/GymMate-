import { sql, type Kysely, type Transaction } from "kysely";
import type { CheckInResult, DB } from "../db/types.js";
import { conflict, notFound } from "../lib/errors.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Today's date in a time zone, as YYYY-MM-DD. */
export function localDate(tz = "Africa/Cairo", at = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit" }).format(at);
}

export function addDays(date: string, n: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

export const daysBetween = (from: string, to: string) => Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);

/** Who made the change, picked up by the status-history trigger. */
export async function setActor(tx: Tx, userId: string | null): Promise<void> {
  await sql`select set_config('gymmate.actor', ${userId ?? ""}, true)`.execute(tx);
}

export interface NewMembership {
  gymId: string;
  memberId: string;
  planId: string;
  startsOn?: string | undefined;
  amountPaid: number;
  method: "cash" | "card" | "wallet" | "bank_transfer" | "online";
  branchId?: string | null | undefined;
  actorUserId: string;
  today: string;
}

/**
 * Sells a plan. With nothing running it starts on `startsOn` (default today)
 * and is active once fully paid; otherwise it's queued to start the day after
 * the current one ends. A desk payment is recorded with it.
 */
export async function createMembership(tx: Transaction<DB>, m: NewMembership) {
  const plan = await tx.selectFrom("membership_plans").selectAll().where("id", "=", m.planId).where("gym_id", "=", m.gymId).where("status", "=", "active").executeTakeFirst();
  if (!plan) throw notFound("Plan");
  const price = Number(plan.price);
  if (m.amountPaid > price) throw conflict("Payment is more than the plan price");
  const running = await tx.selectFrom("memberships").select(["id", "ends_on", "status"]).where("member_id", "=", m.memberId)
    .where("status", "in", ["active", "frozen", "pending"]).orderBy("starts_on", "desc").forUpdate().execute();
  if (running.some((r) => r.status === "pending")) throw conflict("This member already has a renewal waiting to start");
  const current = running.find((r) => r.status === "active" || r.status === "frozen");
  let startsOn = m.startsOn ?? m.today;
  if (current && startsOn <= current.ends_on) startsOn = addDays(current.ends_on, 1);
  const endsOn = addDays(startsOn, plan.duration_days - 1);
  const status = !current && startsOn <= m.today && m.amountPaid >= price ? "active" : "pending";
  await setActor(tx, m.actorUserId);
  const row = await tx
    .insertInto("memberships")
    .values({
      gym_id: m.gymId, member_id: m.memberId, plan_id: plan.id, status, starts_on: startsOn, ends_on: endsOn, price, amount_paid: m.amountPaid,
      visit_limit: plan.visit_limit, max_freeze_days: plan.max_freeze_days, created_by: m.actorUserId, status_reason: status === "active" ? "started" : "created",
    })
    .returningAll()
    .executeTakeFirstOrThrow();
  if (m.amountPaid > 0) {
    await tx.insertInto("gym_payments").values({
      gym_id: m.gymId, branch_id: m.branchId ?? null, membership_id: row.id, member_id: m.memberId, amount: m.amountPaid, method: m.method, received_by: m.actorUserId,
    }).execute();
  }
  return row;
}

export interface CheckInInput {
  gymId: string;
  branchId: string;
  memberId: string | null;
  method: "member_qr" | "branch_qr" | "manual";
  device: Record<string, unknown>;
  staffUserId: string | null;
  /** Set when the code itself was rejected before a member was known. */
  forced?: CheckInResult;
  today: string;
}

/** Window in which a second scan doesn't count as a new visit. */
export const DUPLICATE_WINDOW_MIN = 120;

/**
 * Decides and records one check-in attempt (every attempt is kept). A visit
 * is counted only for `ok`.
 */
export async function recordCheckIn(tx: Transaction<DB>, c: CheckInInput) {
  let result: CheckInResult = c.forced ?? "ok";
  let membership: { id: string; status: string; starts_on: string; ends_on: string; visits_used: number; visit_limit: number | null } | undefined;
  let memberName: string | null = null;
  if (!c.forced && c.memberId) {
    const member = await tx.selectFrom("gym_members").select(["id", "status", "full_name"]).where("id", "=", c.memberId).where("gym_id", "=", c.gymId).executeTakeFirst();
    if (!member || member.status === "removed") result = "invalid_code";
    else {
      memberName = member.full_name;
      if (member.status === "banned") result = "banned";
      else {
        membership = await tx
          .selectFrom("memberships")
          .select(["id", "status", "starts_on", "ends_on", "visits_used", "visit_limit"])
          .where("member_id", "=", member.id)
          .orderBy(sql`case status when 'active' then 0 when 'frozen' then 1 when 'suspended' then 2 when 'pending' then 3 else 4 end`)
          .orderBy("ends_on", "desc")
          .forUpdate()
          .executeTakeFirst();
        if (!membership) result = "no_membership";
        else if (membership.status === "frozen") result = "frozen";
        else if (membership.status === "suspended") result = "suspended";
        else if (membership.status === "pending") result = "not_started";
        else if (membership.status !== "active" || membership.ends_on < c.today) result = "expired";
        else if (membership.visit_limit !== null && membership.visits_used >= membership.visit_limit) result = "visit_limit";
        else {
          const recent = await tx.selectFrom("check_ins").select("id").where("member_id", "=", member.id).where("result", "=", "ok")
            .where("created_at", ">", sql<Date>`now() - make_interval(mins => ${DUPLICATE_WINDOW_MIN})`).executeTakeFirst();
          if (recent) result = "duplicate";
        }
      }
    }
  } else if (!c.forced) result = "invalid_code";

  const row = await tx
    .insertInto("check_ins")
    .values({
      gym_id: c.gymId, branch_id: c.branchId, member_id: result === "invalid_code" ? null : c.memberId, membership_id: membership?.id ?? null,
      method: c.method, result, device: JSON.stringify(c.device), staff_user_id: c.staffUserId,
    })
    .returning(["id", "created_at"])
    .executeTakeFirstOrThrow();
  if (result === "ok" && membership) {
    await tx.updateTable("memberships").set((eb) => ({ visits_used: eb("visits_used", "+", 1) })).where("id", "=", membership.id).execute();
  }
  return {
    id: row.id,
    at: row.created_at,
    result,
    memberId: result === "invalid_code" ? null : c.memberId,
    memberName,
    membership: membership
      ? { id: membership.id, status: membership.status, endsOn: membership.ends_on, daysLeft: daysBetween(c.today, membership.ends_on), visitsLeft: membership.visit_limit === null ? null : membership.visit_limit - membership.visits_used - (result === "ok" ? 1 : 0) }
      : null,
  };
}
