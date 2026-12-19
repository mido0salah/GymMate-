import { sql, type Transaction } from "kysely";
import type { DB } from "../db/types.js";
import { conflict, notFound } from "../lib/errors.js";
import { addDays } from "./memberships.js";
import { notify } from "./payments.js";

/** Weekday of a date, 0 = Sunday (like Postgres extract(dow)). */
export const weekdayOf = (date: string) => new Date(`${date}T00:00:00Z`).getUTCDay();

/** When a class on a date starts, as a real moment (Cairo time, daylight saving included). */
export async function classStart(tx: Transaction<DB>, date: string, time: string): Promise<Date> {
  const r = await sql<{ t: Date }>`select (${date}::date + ${time}::time) at time zone 'Africa/Cairo' as t`.execute(tx);
  return r.rows[0]!.t;
}

export interface BookInput {
  gymId: string;
  classId: string;
  date: string;
  memberId: string;
  bookedBy: string;
  today: string;
  /** The desk can book past the member's booking window. */
  staff: boolean;
}

/** Books a spot, or a place on the waitlist when the class is full. */
export async function bookClass(tx: Transaction<DB>, b: BookInput) {
  const c = await tx.selectFrom("gym_classes").selectAll().where("id", "=", b.classId).where("gym_id", "=", b.gymId).forUpdate().executeTakeFirst();
  if (!c || c.status !== "active") throw notFound("Class");
  if (weekdayOf(b.date) !== c.weekday) throw conflict("This class doesn't run on that day");
  const off = await tx.selectFrom("gym_class_cancellations").select("reason").where("class_id", "=", c.id).where("class_date", "=", b.date).executeTakeFirst();
  if (off) throw conflict(off.reason ? `This class is cancelled that day: ${off.reason}` : "This class is cancelled that day");
  const start = await classStart(tx, b.date, c.starts_at);
  if (start.getTime() <= Date.now()) throw conflict("This class has already started");
  if (!b.staff && b.date > addDays(b.today, c.book_ahead_days)) throw conflict(`You can book up to ${c.book_ahead_days} days ahead`);
  const member = await tx.selectFrom("gym_members").select(["id", "status", "gender"]).where("id", "=", b.memberId).where("gym_id", "=", b.gymId).executeTakeFirst();
  if (!member || member.status === "removed") throw notFound("Member");
  if (member.status === "banned") throw conflict("This member is banned");
  if (c.gender && member.gender && c.gender !== member.gender) throw conflict(c.gender === "female" ? "This class is for women" : "This class is for men");
  const ms = await tx.selectFrom("memberships").select("id").where("member_id", "=", member.id).where("status", "in", ["active", "pending"])
    .where("starts_on", "<=", b.date).where("ends_on", ">=", b.date).executeTakeFirst();
  if (!ms) throw conflict("A membership that covers that day is needed to book");
  const dup = await tx.selectFrom("gym_class_bookings").select("status").where("class_id", "=", c.id).where("class_date", "=", b.date).where("member_id", "=", member.id)
    .where("status", "<>", "cancelled").executeTakeFirst();
  if (dup) throw conflict(dup.status === "waitlist" ? "Already on the waitlist" : "Already booked");
  const taken = await tx.selectFrom("gym_class_bookings").select((eb) => eb.fn.countAll<string>().as("n")).where("class_id", "=", c.id).where("class_date", "=", b.date)
    .where("status", "in", ["booked", "attended", "no_show"]).executeTakeFirstOrThrow();
  const full = Number(taken.n) >= c.capacity;
  return tx.insertInto("gym_class_bookings").values({
    gym_id: b.gymId, class_id: c.id, class_date: b.date, member_id: member.id, status: full ? "waitlist" : "booked", booked_by: b.bookedBy,
    waitlisted_at: full ? new Date() : null,
  }).returningAll().executeTakeFirstOrThrow();
}

/** Gives the first person on the waitlist the freed spot, and tells them. */
export async function promoteWaitlist(tx: Transaction<DB>, classId: string, date: string) {
  const c = await tx.selectFrom("gym_classes as c").innerJoin("gyms as g", "g.id", "c.gym_id").select(["c.id", "c.capacity", "c.name", "c.starts_at", "g.name as gym"]).where("c.id", "=", classId).executeTakeFirstOrThrow();
  const taken = await tx.selectFrom("gym_class_bookings").select((eb) => eb.fn.countAll<string>().as("n")).where("class_id", "=", classId).where("class_date", "=", date)
    .where("status", "in", ["booked", "attended", "no_show"]).executeTakeFirstOrThrow();
  if (Number(taken.n) >= c.capacity) return null;
  const next = await tx.selectFrom("gym_class_bookings as b").innerJoin("gym_members as gm", "gm.id", "b.member_id").select(["b.id", "gm.user_id"])
    .where("b.class_id", "=", classId).where("b.class_date", "=", date).where("b.status", "=", "waitlist").orderBy("b.waitlisted_at").orderBy("b.created_at").forUpdate().executeTakeFirst();
  if (!next) return null;
  await tx.updateTable("gym_class_bookings").set({ status: "booked", promoted_at: new Date() }).where("id", "=", next.id).execute();
  if (next.user_id) {
    const time = c.starts_at.slice(0, 5);
    await notify(tx, next.user_id, {
      type: "class.spot_open", titleEn: `You're in: ${c.name}`, titleAr: `اتحجزلك مكان: ${c.name}`,
      bodyEn: `A spot opened in ${c.name} at ${c.gym} on ${date} at ${time}. See you there!`,
      bodyAr: `فضي مكان في ${c.name} في ${c.gym} يوم ${date} الساعة ${time}، واتحجزلك. مستنينك!`,
      data: { classId, date, bookingId: next.id }, dedupeKey: `class.spot_open:${next.id}`,
    });
  }
  return next.id;
}

/** Cancels a booking; a freed spot goes to the waitlist. */
export async function cancelBooking(tx: Transaction<DB>, bookingId: string, gymId: string) {
  const b = await tx.selectFrom("gym_class_bookings as b").innerJoin("gym_classes as c", "c.id", "b.class_id")
    .select(["b.id", "b.status", "b.class_id", "b.class_date", "b.member_id", "c.starts_at", "c.cancel_cutoff_min"])
    .where("b.id", "=", bookingId).where("b.gym_id", "=", gymId).forUpdate("b").executeTakeFirst();
  if (!b) throw notFound("Booking");
  if (b.status !== "booked" && b.status !== "waitlist") throw conflict(b.status === "cancelled" ? "Already cancelled" : "This class already happened");
  const start = await classStart(tx, b.class_date, b.starts_at);
  if (start.getTime() <= Date.now()) throw conflict("This class has already started");
  const late = b.status === "booked" && start.getTime() - Date.now() < b.cancel_cutoff_min * 60_000;
  await tx.updateTable("gym_class_bookings").set({ status: "cancelled", cancelled_at: new Date(), late_cancel: late }).where("id", "=", b.id).execute();
  if (b.status === "booked") await promoteWaitlist(tx, b.class_id, b.class_date);
  return { id: b.id, lateCancel: late };
}
