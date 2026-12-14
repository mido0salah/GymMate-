import { sql } from "kysely";
import type { Db } from "../db/database.js";

/** A visit counts as "inside" for this long after the check-in. */
export const INSIDE_MINUTES = 90;

export type CrowdLevel = "quiet" | "moderate" | "busy";

/**
 * How busy a branch is: with a capacity, by share of it; without one, by a
 * plain head count that fits a typical neighbourhood gym.
 */
export function crowdLevel(inside: number, capacity: number | null): CrowdLevel {
  if (capacity) {
    const share = inside / capacity;
    return share < 0.4 ? "quiet" : share < 0.75 ? "moderate" : "busy";
  }
  return inside < 15 ? "quiet" : inside < 35 ? "moderate" : "busy";
}

/** People inside each branch now, from successful check-ins in the last [INSIDE_MINUTES]. */
export async function insideByBranch(db: Db, branchIds: string[]): Promise<Map<string, number>> {
  const out = new Map<string, number>();
  if (!branchIds.length) return out;
  const r = await sql<{ branch_id: string; n: string }>`
    select branch_id, count(distinct coalesce(member_id::text, id::text)) as n
      from check_ins
     where branch_id = any(${branchIds}::uuid[]) and result = 'ok'
       and created_at > now() - make_interval(mins => ${INSIDE_MINUTES})
     group by branch_id`.execute(db);
  for (const row of r.rows) out.set(row.branch_id, Number(row.n));
  return out;
}
