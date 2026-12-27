import { sql } from "kysely";
import type { Db } from "../db/database.js";

// Fraud alerts on gym rewards (spec section 23). Nothing here blocks or takes
// points away: each alert is a pattern for a person to check, worked out from
// referrals, points and check-ins at the time it is asked for.

export type FlagKind = "same_contact" | "mutual" | "burst" | "ghost_friend" | "self_adjust" | "staff_adjust" | "self_referral";
export interface RewardFlag {
  key: string;
  gymId: string;
  kind: FlagKind;
  severity: "high" | "medium";
  at: Date;
  members: { id: string; name: string }[];
  staff: { id: string; name: string } | null;
  count: number | null;
  points: number | null;
  review: { outcome: "ok" | "fraud"; note: string; at: Date } | null;
}

export const BURST_REFERRALS = 5; // in one week, by one referrer
export const GHOST_DAYS = 14; // a rewarded friend with no visit this long after
export const STAFF_ADJUST_MIN = 1000; // points one staff member adds by hand in a month

const SEVERITY: Record<FlagKind, "high" | "medium"> = {
  same_contact: "high", mutual: "high", self_adjust: "high", self_referral: "high", burst: "medium", ghost_friend: "medium", staff_adjust: "medium",
};

/** Alerts for some gyms (or all, for platform staff), newest first. */
export async function rewardFlags(db: Db, o: { gymIds?: string[]; days?: number; now?: Date }): Promise<RewardFlag[]> {
  const now = o.now ?? new Date();
  const since = new Date(now.getTime() - (o.days ?? 90) * 86_400_000);
  if (o.gymIds && !o.gymIds.length) return [];
  const gyms = o.gymIds ? sql`and r.gym_id = any(${o.gymIds}::uuid[])` : sql``;
  const pgyms = o.gymIds ? sql`and p.gym_id = any(${o.gymIds}::uuid[])` : sql``;
  const digits = (col: string) => sql.raw(`nullif(right(regexp_replace(coalesce(${col}, ''), '\\D', '', 'g'), 10), '')`);
  type Row = { key: string; gym_id: string; kind: FlagKind; at: Date; member_ids: string[]; staff_id: string | null; count: number | null; points: number | null };
  const rows: Row[] = [];
  const run = async (q: ReturnType<typeof sql<Row>>) => rows.push(...(await q.execute(db)).rows);

  // The referrer and the friend share a phone or a national ID.
  await run(sql<Row>`
    select 'same_contact:' || r.id as key, r.gym_id, 'same_contact' as kind, r.created_at as at, array[a.id, b.id] as member_ids, r.created_by as staff_id, null::int as count, null::int as points
    from gym_referrals r join gym_members a on a.id = r.referrer_member_id join gym_members b on b.id = r.friend_member_id
    where r.created_at >= ${since} ${gyms} and (
      ${digits("a.phone")} = ${digits("b.phone")} or ${digits("a.phone")} = ${digits("b.emergency_phone")} or ${digits("b.phone")} = ${digits("a.emergency_phone")}
      or (nullif(a.national_id, '') = nullif(b.national_id, ''))
    )`);
  // Two members who referred each other.
  await run(sql<Row>`
    select 'mutual:' || least(r.referrer_member_id::text, r.friend_member_id::text) || ':' || greatest(r.referrer_member_id::text, r.friend_member_id::text) as key,
      r.gym_id, 'mutual' as kind, greatest(r.created_at, x.created_at) as at, array[r.referrer_member_id, r.friend_member_id] as member_ids, null::uuid as staff_id, null::int as count, null::int as points
    from gym_referrals r join gym_referrals x on x.referrer_member_id = r.friend_member_id and x.friend_member_id = r.referrer_member_id
    where r.referrer_member_id < r.friend_member_id and greatest(r.created_at, x.created_at) >= ${since} ${gyms}`);
  // Many referrals from one member in one week.
  await run(sql<Row>`
    select 'burst:' || r.referrer_member_id || ':' || to_char(date_trunc('week', r.created_at at time zone 'Africa/Cairo'), 'YYYY-MM-DD') as key,
      r.gym_id, 'burst' as kind, max(r.created_at) as at, array[r.referrer_member_id] as member_ids, null::uuid as staff_id, count(*)::int as count, null::int as points
    from gym_referrals r where r.created_at >= ${since} ${gyms}
    group by r.gym_id, r.referrer_member_id, date_trunc('week', r.created_at at time zone 'Africa/Cairo') having count(*) >= ${BURST_REFERRALS}`);
  // A rewarded friend who never came in.
  await run(sql<Row>`
    select 'ghost_friend:' || r.id as key, r.gym_id, 'ghost_friend' as kind, r.rewarded_at as at, array[r.referrer_member_id, r.friend_member_id] as member_ids, r.created_by as staff_id, null::int as count, null::int as points
    from gym_referrals r
    where r.status = 'rewarded' and r.rewarded_at >= ${since} and r.rewarded_at <= ${new Date(now.getTime() - GHOST_DAYS * 86_400_000)} ${gyms}
      and not exists (select 1 from check_ins c where c.member_id = r.friend_member_id and c.result = 'ok')`);
  // Staff adding points to their own membership.
  await run(sql<Row>`
    select 'self_adjust:' || p.id as key, p.gym_id, 'self_adjust' as kind, p.created_at as at, array[p.member_id] as member_ids, p.created_by as staff_id, null::int as count, p.points
    from gym_points p join gym_members m on m.id = p.member_id
    where p.kind = 'adjust' and p.points > 0 and p.created_by = m.user_id and p.created_at >= ${since} ${pgyms}`);
  // Staff linking themselves as the referrer.
  await run(sql<Row>`
    select 'self_referral:' || r.id as key, r.gym_id, 'self_referral' as kind, r.created_at as at, array[r.referrer_member_id, r.friend_member_id] as member_ids, r.created_by as staff_id, null::int as count, null::int as points
    from gym_referrals r join gym_members a on a.id = r.referrer_member_id
    where r.created_by is not null and r.created_by = a.user_id and r.created_at >= ${since} ${gyms}`);
  // One staff member adding a lot of points by hand in a month.
  await run(sql<Row>`
    select 'staff_adjust:' || p.created_by || ':' || to_char(p.created_at at time zone 'Africa/Cairo', 'YYYY-MM') as key, p.gym_id, 'staff_adjust' as kind, max(p.created_at) as at,
      array_agg(distinct p.member_id) as member_ids, p.created_by as staff_id, count(*)::int as count, sum(p.points)::int as points
    from gym_points p
    where p.kind = 'adjust' and p.points > 0 and p.created_by is not null and p.created_at >= ${since} ${pgyms}
    group by p.gym_id, p.created_by, to_char(p.created_at at time zone 'Africa/Cairo', 'YYYY-MM') having sum(p.points) >= ${STAFF_ADJUST_MIN}`);

  if (!rows.length) return [];
  const memberIds = [...new Set(rows.flatMap((r) => r.member_ids))];
  const staffIds = [...new Set(rows.map((r) => r.staff_id).filter((x): x is string => !!x))];
  const [members, staff, reviews] = await Promise.all([
    db.selectFrom("gym_members").select(["id", "full_name"]).where("id", "in", memberIds).execute(),
    staffIds.length ? db.selectFrom("profiles").select(["user_id", "display_name"]).where("user_id", "in", staffIds).execute() : Promise.resolve([]),
    db.selectFrom("reward_flag_reviews").selectAll().where("flag_key", "in", rows.map((r) => r.key)).execute(),
  ]);
  const name = new Map(members.map((m) => [m.id, m.full_name]));
  const staffName = new Map(staff.map((s) => [s.user_id, s.display_name]));
  const review = new Map(reviews.map((r) => [`${r.gym_id}|${r.flag_key}`, r]));
  const seen = new Set<string>();
  return rows
    .filter((r) => !seen.has(`${r.gym_id}|${r.key}`) && seen.add(`${r.gym_id}|${r.key}`))
    .map((r) => {
      const rv = review.get(`${r.gym_id}|${r.key}`);
      return {
        key: r.key, gymId: r.gym_id, kind: r.kind, severity: SEVERITY[r.kind], at: new Date(r.at),
        members: r.member_ids.map((id) => ({ id, name: name.get(id) ?? "" })),
        staff: r.staff_id ? { id: r.staff_id, name: staffName.get(r.staff_id) ?? "" } : null,
        count: r.count, points: r.points,
        review: rv ? { outcome: rv.outcome, note: rv.note, at: rv.created_at } : null,
      };
    })
    .sort((a, b) => Number(!!a.review) - Number(!!b.review) || (a.severity === b.severity ? 0 : a.severity === "high" ? -1 : 1) || b.at.getTime() - a.at.getTime());
}
