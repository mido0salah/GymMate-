import type { Kysely, Transaction } from "kysely";
import type { DB } from "../db/types.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Shop order states that still need the pickup gym (on the way or on the shelf). */
export const OPEN_PICKUP = ["paid", "preparing", "shipped", "at_gym"] as const;

/** Parcels a pickup branch is holding or expecting; checked against its capacity at checkout. */
export async function openPickups(tx: Tx, branchId: string): Promise<number> {
  const r = await tx.selectFrom("shop_orders").select((eb) => eb.fn.countAll<string>().as("n"))
    .where("pickup_branch_id", "=", branchId).where("status", "in", [...OPEN_PICKUP]).executeTakeFirstOrThrow();
  return Number(r.n);
}
