import { randomBytes } from "node:crypto";
import { sql, type Kysely, type Transaction } from "kysely";
import type { DB } from "../db/types.js";
import { conflict } from "../lib/errors.js";
import { notify } from "./payments.js";

// Member rewards: points for visits (once a day) and for bringing a friend
// (when the friend first pays), spent as a discount on a membership. Off
// until the gym turns it on; every value is the gym's own.

type Tx = Kysely<DB> | Transaction<DB>;

export interface RewardSettings {
  enabled: boolean; pointsPerVisit: number; referrerPoints: number; friendPoints: number; pointValue: number; maxRedeemPct: number; minRedeem: number;
}
export const DEFAULT_REWARDS: RewardSettings = { enabled: false, pointsPerVisit: 10, referrerPoints: 300, friendPoints: 100, pointValue: 0.1, maxRedeemPct: 20, minRedeem: 100 };

export async function rewardSettings(tx: Tx, gymId: string): Promise<RewardSettings> {
  const s = await tx.selectFrom("gym_reward_settings").selectAll().where("gym_id", "=", gymId).executeTakeFirst();
  if (!s) return DEFAULT_REWARDS;
  return {
    enabled: s.enabled, pointsPerVisit: s.points_per_visit, referrerPoints: s.referrer_points, friendPoints: s.friend_points, pointValue: Number(s.point_value),
    maxRedeemPct: s.max_redeem_pct, minRedeem: s.min_redeem,
  };
}

export async function pointsBalance(tx: Tx, memberId: string): Promise<number> {
  const r = await tx.selectFrom("gym_points").select(sql<string>`coalesce(sum(points), 0)`.as("b")).where("member_id", "=", memberId).executeTakeFirstOrThrow();
  return Number(r.b);
}

async function add(tx: Tx, p: { gymId: string; memberId: string; kind: "visit" | "referral" | "friend_bonus" | "redeem" | "adjust"; points: number; refKey: string | null; note?: string; by?: string | null }) {
  if (p.points === 0) return false;
  const r = await tx.insertInto("gym_points").values({
    gym_id: p.gymId, member_id: p.memberId, kind: p.kind, points: p.points, ref_key: p.refKey, note: p.note ?? "", created_by: p.by ?? null,
  }).onConflict((oc) => oc.columns(["member_id", "ref_key"]).where("ref_key", "is not", null).doNothing()).returning("id").executeTakeFirst();
  return r !== undefined;
}

/** Points for a visit, once per local day. */
export async function awardVisit(tx: Tx, gymId: string, memberId: string, day: string) {
  const s = await rewardSettings(tx, gymId);
  if (!s.enabled || s.pointsPerVisit === 0) return;
  await add(tx, { gymId, memberId, kind: "visit", points: s.pointsPerVisit, refKey: `visit:${day}` });
}

/** After a member's paid membership: rewards the friend who brought them, and them, once. */
export async function rewardReferral(tx: Tx, gymId: string, memberId: string) {
  const ref = await tx.selectFrom("gym_referrals").selectAll().where("friend_member_id", "=", memberId).where("status", "=", "pending").forUpdate().executeTakeFirst();
  if (!ref) return;
  const s = await rewardSettings(tx, gymId);
  if (!s.enabled) return;
  await tx.updateTable("gym_referrals").set({ status: "rewarded", rewarded_at: new Date() }).where("id", "=", ref.id).execute();
  await add(tx, { gymId, memberId: ref.referrer_member_id, kind: "referral", points: s.referrerPoints, refKey: `referral:${ref.id}` });
  await add(tx, { gymId, memberId, kind: "friend_bonus", points: s.friendPoints, refKey: `friend:${ref.id}` });
  const people = await tx.selectFrom("gym_members").select(["id", "user_id", "full_name"]).where("id", "in", [ref.referrer_member_id, memberId]).execute();
  const referrer = people.find((p) => p.id === ref.referrer_member_id);
  const friend = people.find((p) => p.id === memberId);
  if (referrer?.user_id && s.referrerPoints > 0) {
    await notify(tx, referrer.user_id, {
      type: "gym.referral_rewarded", titleEn: `+${s.referrerPoints} points`, titleAr: `+${s.referrerPoints} نقطة`,
      bodyEn: `${friend?.full_name ?? "Your friend"} joined. Thanks for bringing them!`, bodyAr: `${friend?.full_name ?? "صاحبك"} اشترك. شكراً إنك جبته!`,
      data: { gymId, memberId: ref.referrer_member_id }, dedupeKey: `referral:${ref.id}:referrer`,
    });
  }
  if (friend?.user_id && s.friendPoints > 0) {
    await notify(tx, friend.user_id, {
      type: "gym.referral_rewarded", titleEn: `+${s.friendPoints} welcome points`, titleAr: `+${s.friendPoints} نقطة ترحيب`,
      bodyEn: "From the friend who brought you. Use them on your next renewal.", bodyAr: "هدية من صاحبك اللي جابك. استخدمها في التجديد الجاي.",
      data: { gymId, memberId }, dedupeKey: `referral:${ref.id}:friend`,
    });
  }
}

/** Links a new member to the member whose code they brought. */
export async function linkReferral(tx: Tx, gymId: string, friendMemberId: string, rawCode: string, by: string) {
  const code = rawCode.trim().toUpperCase();
  const referrer = await tx.selectFrom("gym_members").select(["id", "status"]).where("gym_id", "=", gymId).where("referral_code", "=", code).executeTakeFirst();
  if (!referrer || referrer.status !== "active") throw conflict("No member has this referral code");
  if (referrer.id === friendMemberId) throw conflict("A member can't refer themselves");
  const paid = await tx.selectFrom("memberships").select("id").where("member_id", "=", friendMemberId).where("amount_paid", ">", "0").executeTakeFirst();
  if (paid) throw conflict("Referrals are for new members: this member has already paid");
  const r = await tx.insertInto("gym_referrals").values({ gym_id: gymId, referrer_member_id: referrer.id, friend_member_id: friendMemberId, created_by: by })
    .onConflict((oc) => oc.column("friend_member_id").doNothing()).returning("id").executeTakeFirst();
  if (!r) throw conflict("This member already has a referrer");
  return r.id;
}

const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
/** The member's shareable code, made on first use. */
export async function referralCode(tx: Tx, gymId: string, memberId: string): Promise<string> {
  const m = await tx.selectFrom("gym_members").select("referral_code").where("id", "=", memberId).executeTakeFirstOrThrow();
  if (m.referral_code) return m.referral_code;
  for (let i = 0; i < 8; i++) {
    const code = [...randomBytes(6)].map((b) => ALPHABET[b % ALPHABET.length]).join("");
    const taken = await tx.selectFrom("gym_members").select("id").where("gym_id", "=", gymId).where("referral_code", "=", code).executeTakeFirst();
    if (taken) continue;
    const r = await tx.updateTable("gym_members").set({ referral_code: code }).where("id", "=", memberId).where("referral_code", "is", null).returning("referral_code").executeTakeFirst();
    if (r?.referral_code) return r.referral_code;
    return (await tx.selectFrom("gym_members").select("referral_code").where("id", "=", memberId).executeTakeFirstOrThrow()).referral_code!;
  }
  throw new Error("Couldn't make a referral code");
}

/**
 * What [points] take off a price: at most maxRedeemPct of it, and never less
 * than the gym's minimum. Returns the points used and the money they're worth.
 */
export async function pointsDiscount(tx: Tx, gymId: string, memberId: string, points: number, price: number) {
  const s = await rewardSettings(tx, gymId);
  if (!s.enabled) throw conflict("This gym doesn't have rewards turned on");
  if (points < s.minRedeem) throw conflict(`Use at least ${s.minRedeem} points`);
  await sql`select pg_advisory_xact_lock(hashtext(${`points:${memberId}`}))`.execute(tx);
  const balance = await pointsBalance(tx, memberId);
  if (points > balance) throw conflict(`The member has ${balance} points`);
  const cap = Math.floor((price * s.maxRedeemPct) / 100 / s.pointValue);
  const used = Math.min(points, cap);
  if (used <= 0) throw conflict("Points can't be used on this price");
  return { points: used, amount: Math.round(used * s.pointValue * 100) / 100 };
}

export async function spendPoints(tx: Tx, gymId: string, memberId: string, points: number, membershipId: string, by: string) {
  await add(tx, { gymId, memberId, kind: "redeem", points: -points, refKey: `redeem:${membershipId}`, by });
}

export async function adjustPoints(tx: Tx, gymId: string, memberId: string, points: number, note: string, by: string) {
  if (points < 0) {
    await sql`select pg_advisory_xact_lock(hashtext(${`points:${memberId}`}))`.execute(tx);
    if ((await pointsBalance(tx, memberId)) + points < 0) throw conflict("Points can't go below zero");
  }
  await add(tx, { gymId, memberId, kind: "adjust", points, refKey: null, note, by });
}
