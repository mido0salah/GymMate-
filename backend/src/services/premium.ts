import type { Kysely, Transaction } from "kysely";
import type { DB } from "../db/types.js";
import { localDate } from "./memberships.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Orders paid to GymMate itself carry this payee id. */
export const PLATFORM_PAYEE = "00000000-0000-0000-0000-000000000000";
export const PREMIUM_DAYS = 30;

/** The last day of the member's Premium, or null when they don't have it today. */
export async function premiumUntil(tx: Tx, userId: string, today = localDate()): Promise<string | null> {
  const r = await tx.selectFrom("premium_periods").select("ends_on").where("user_id", "=", userId).where("status", "=", "active")
    .where("starts_on", "<=", today).where("ends_on", ">=", today).orderBy("ends_on", "desc").executeTakeFirst();
  if (!r) return null;
  // Periods bought back to back run on.
  const later = await tx.selectFrom("premium_periods").select("ends_on").where("user_id", "=", userId).where("status", "=", "active")
    .orderBy("ends_on", "desc").executeTakeFirstOrThrow();
  return later.ends_on;
}
