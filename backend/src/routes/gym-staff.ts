import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { distanceM } from "../lib/qr.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses } from "./schemas.js";

// Staff: shifts, clocking in and out, pay settings and the monthly payroll.

const Money = z.number().min(0).max(1_000_000).multipleOf(0.01);
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Month = z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/);
const Time = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);
const GymParams = z.object({ gymId: Uuid });
const PayMethod = z.enum(["cash", "card", "wallet", "bank_transfer"]);
const STAFF_ROLES = ["gym_owner", "gym_manager", "branch_manager", "receptionist", "gym_coach"];
/** Minutes after the shift start before a clock-in counts as late. */
const GRACE_MIN = 5;
const round2 = (n: number) => Math.round(n * 100) / 100;

const ShiftOut = z.object({
  id: z.string(), userId: z.string(), name: z.string(), branchId: z.string().nullable(), startsAt: z.date(), endsAt: z.date(), note: z.string(),
});
const AttendanceOut = z.object({
  id: z.string(), userId: z.string(), name: z.string(), branchId: z.string().nullable(), shiftId: z.string().nullable(), clockIn: z.date(), clockOut: z.date().nullable(),
  lateMin: z.number(), method: z.string(), note: z.string(), minutes: z.number().nullable(),
});
type ShiftRow = { id: string; user_id: string; name: string | null; branch_id: string | null; starts_at: Date | string; ends_at: Date | string; note: string };
const toShift = (s: ShiftRow) => ({
  id: s.id, userId: s.user_id, name: s.name ?? "", branchId: s.branch_id, startsAt: new Date(s.starts_at), endsAt: new Date(s.ends_at), note: s.note,
});
type AttRow = {
  id: string; user_id: string; name: string | null; branch_id: string | null; shift_id: string | null; clock_in: Date | string; clock_out: Date | string | null;
  late_min: number; method: string; note: string;
};
const toAtt = (a: AttRow) => {
  const i = new Date(a.clock_in), o = a.clock_out ? new Date(a.clock_out) : null;
  return {
    id: a.id, userId: a.user_id, name: a.name ?? "", branchId: a.branch_id, shiftId: a.shift_id, clockIn: i, clockOut: o, lateMin: a.late_min, method: a.method, note: a.note,
    minutes: o ? Math.round((o.getTime() - i.getTime()) / 60000) : null,
  };
};

/** [from, to) of a Cairo calendar month, as timestamps. */
const monthRange = (month: string) => {
  const [y, m] = month.split("-").map(Number) as [number, number];
  const next = m === 12 ? `${y + 1}-01` : `${y}-${String(m + 1).padStart(2, "0")}`;
  return { from: sql`(${`${month}-01`}::date)::timestamp at time zone 'Africa/Cairo'`, to: sql`(${`${next}-01`}::date)::timestamp at time zone 'Africa/Cairo'` };
};

export interface PayrollLine {
  userId: string; name: string; roles: string[];
  monthlySalary: number; hourlyRate: number; ptCommissionPct: number; classRate: number;
  minutes: number; hoursPay: number; shifts: number; shiftsWorked: number; shiftsMissed: number; lateMin: number;
  ptSessions: number; ptValue: number; ptCommission: number; classesTaught: number; classPay: number;
  bonuses: number; deductions: number; advances: number; total: number;
  paid: { amount: number; method: string; at: Date } | null;
}

/** Everything that makes up each person's pay for a month. */
export async function payroll(db: Db, gymId: string, month: string, today: string): Promise<PayrollLine[]> {
  const { from, to } = monthRange(month);
  const staff = await db.selectFrom("user_roles as ur").leftJoin("profiles as p", "p.user_id", "ur.user_id")
    .leftJoin("gym_staff_pay as sp", (j) => j.onRef("sp.user_id", "=", "ur.user_id").on("sp.gym_id", "=", gymId))
    .select(["ur.user_id", "ur.role_code", "p.display_name", "sp.monthly_salary", "sp.hourly_rate", "sp.pt_commission_pct", "sp.class_rate"])
    .where("ur.gym_id", "=", gymId).where("ur.role_code", "in", STAFF_ROLES).execute();
  const people = new Map<string, (typeof staff)[number] & { roles: string[] }>();
  for (const s of staff) {
    const p = people.get(s.user_id);
    if (p) p.roles.push(s.role_code);
    else people.set(s.user_id, { ...s, roles: [s.role_code] });
  }
  if (!people.size) return [];
  const ids = [...people.keys()];
  const att = await sql<{ user_id: string; minutes: string; late: string }>`
    select user_id, coalesce(sum(extract(epoch from (clock_out - clock_in)) / 60) filter (where clock_out is not null), 0) as minutes, coalesce(sum(late_min), 0) as late
      from gym_staff_attendance where gym_id = ${gymId} and clock_in >= ${from} and clock_in < ${to} group by user_id`.execute(db);
  const shifts = await sql<{ user_id: string; n: string; worked: string; missed: string }>`
    select s.user_id, count(*) as n,
           count(*) filter (where exists (select 1 from gym_staff_attendance a where a.shift_id = s.id
                                          or (a.user_id = s.user_id and a.gym_id = s.gym_id and a.clock_in < s.ends_at and coalesce(a.clock_out, a.clock_in) > s.starts_at - interval '1 hour'))) as worked,
           count(*) filter (where s.ends_at < now() and not exists (select 1 from gym_staff_attendance a where a.shift_id = s.id
                                          or (a.user_id = s.user_id and a.gym_id = s.gym_id and a.clock_in < s.ends_at and coalesce(a.clock_out, a.clock_in) > s.starts_at - interval '1 hour'))) as missed
      from gym_shifts s where s.gym_id = ${gymId} and s.starts_at >= ${from} and s.starts_at < ${to} group by s.user_id`.execute(db);
  const pt = await sql<{ coach: string; n: string; value: string }>`
    select coalesce(ps.coach_user_id, sub.coach_user_id) as coach, count(*) as n, sum(sub.price / sub.sessions_total) as value
      from gym_pt_sessions ps join gym_pt_subscriptions sub on sub.id = ps.subscription_id
     where ps.gym_id = ${gymId} and ps.status in ('done', 'no_show') and ps.scheduled_at >= ${from} and ps.scheduled_at < ${to}
       and coalesce(ps.coach_user_id, sub.coach_user_id) is not null
     group by 1`.execute(db);
  const classes = await sql<{ coach: string; n: string }>`
    select c.coach_user_id as coach, count(distinct (b.class_id, b.class_date)) as n
      from gym_class_bookings b join gym_classes c on c.id = b.class_id
     where b.gym_id = ${gymId} and c.coach_user_id is not null and to_char(b.class_date, 'YYYY-MM') = ${month} and b.class_date <= ${today}::date
       and b.status in ('booked', 'attended', 'no_show')
       and not exists (select 1 from gym_class_cancellations x where x.class_id = b.class_id and x.class_date = b.class_date)
     group by 1`.execute(db);
  const adj = await db.selectFrom("gym_payroll_adjustments").select(["user_id", "kind", (eb) => eb.fn.sum<string>("amount").as("s")])
    .where("gym_id", "=", gymId).where("month", "=", month).groupBy(["user_id", "kind"]).execute();
  const paid = await db.selectFrom("gym_payroll_payments").select(["user_id", "amount", "method", "created_at"]).where("gym_id", "=", gymId).where("month", "=", month).execute();

  const by = <T extends { [k: string]: unknown }>(rows: T[], k: keyof T) => new Map(rows.map((r) => [r[k] as string, r]));
  const attM = by(att.rows, "user_id"), shM = by(shifts.rows, "user_id"), ptM = by(pt.rows, "coach"), clM = by(classes.rows, "coach"), paidM = by(paid, "user_id");
  const lines: PayrollLine[] = [];
  for (const id of ids) {
    const p = people.get(id)!;
    const monthlySalary = Number(p.monthly_salary ?? 0), hourlyRate = Number(p.hourly_rate ?? 0), pct = Number(p.pt_commission_pct ?? 0), classRate = Number(p.class_rate ?? 0);
    const minutes = Math.round(Number(attM.get(id)?.minutes ?? 0));
    const ptValue = round2(Number(ptM.get(id)?.value ?? 0));
    const classesTaught = Number(clM.get(id)?.n ?? 0);
    const sumKind = (k: string) => Number(adj.find((a) => a.user_id === id && a.kind === k)?.s ?? 0);
    const hoursPay = round2((minutes / 60) * hourlyRate), ptCommission = round2((ptValue * pct) / 100), classPay = round2(classesTaught * classRate);
    const bonuses = sumKind("bonus"), deductions = sumKind("deduction"), advances = sumKind("advance");
    const pd = paidM.get(id);
    lines.push({
      userId: id, name: p.display_name ?? "", roles: p.roles, monthlySalary, hourlyRate, ptCommissionPct: pct, classRate,
      minutes, hoursPay, shifts: Number(shM.get(id)?.n ?? 0), shiftsWorked: Number(shM.get(id)?.worked ?? 0), shiftsMissed: Number(shM.get(id)?.missed ?? 0),
      lateMin: Number(attM.get(id)?.late ?? 0), ptSessions: Number(ptM.get(id)?.n ?? 0), ptValue, ptCommission, classesTaught, classPay,
      bonuses, deductions, advances,
      total: round2(Math.max(0, monthlySalary + hoursPay + ptCommission + classPay + bonuses - deductions - advances)),
      paid: pd ? { amount: Number(pd.amount), method: pd.method, at: pd.created_at } : null,
    });
  }
  return lines.sort((a, b) => b.total - a.total || a.name.localeCompare(b.name));
}

export const gymStaffRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();
  const isStaff = (req: { authz: { grants: { gymId: string | null; role: string }[] } }, gymId: string) =>
    req.authz.grants.some((g) => g.gymId === gymId && STAFF_ROLES.includes(g.role));

  const shiftBase = () => db.selectFrom("gym_shifts as s").leftJoin("profiles as p", "p.user_id", "s.user_id")
    .select(["s.id", "s.user_id", "p.display_name as name", "s.branch_id", "s.starts_at", "s.ends_at", "s.note"]);
  const attBase = () => db.selectFrom("gym_staff_attendance as a").leftJoin("profiles as p", "p.user_id", "a.user_id")
    .select(["a.id", "a.user_id", "p.display_name as name", "a.branch_id", "a.shift_id", "a.clock_in", "a.clock_out", "a.late_min", "a.method", "a.note"]);

  const staffInGym = async (gymId: string, userId: string) => {
    const r = await db.selectFrom("user_roles").select("role_code").where("gym_id", "=", gymId).where("user_id", "=", userId).where("role_code", "in", STAFF_ROLES).executeTakeFirst();
    if (!r) throw badRequest("That person isn't on this gym's team");
  };

  // ------------------------------------------------------------- shifts
  app.get(
    "/gyms/:gymId/shifts",
    {
      schema: {
        tags: ["gym staff"], summary: "Shifts by day; staff without scheduling rights see their own", params: GymParams,
        querystring: z.object({ from: DateStr.optional(), days: z.coerce.number().int().min(1).max(31).default(7) }),
        response: { 200: z.object({ items: z.array(ShiftOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      if (!isStaff(req, gymId) && !req.authz.scopeIn("staff.schedule", gymId)) throw forbidden();
      const from = req.query.from ?? today();
      let q = shiftBase().where("s.gym_id", "=", gymId)
        .where(sql<boolean>`(s.starts_at at time zone 'Africa/Cairo')::date between ${from}::date and ${addDays(from, req.query.days - 1)}::date`);
      const scope = req.authz.scopeIn("staff.schedule", gymId);
      if (!scope) q = q.where("s.user_id", "=", req.user.id);
      else if (!scope.all) q = q.where((eb) => eb.or([eb("s.branch_id", "in", scope.branchIds), eb("s.user_id", "=", req.user.id)]));
      return { items: (await q.orderBy("s.starts_at").execute()).map(toShift) };
    },
  );

  app.post(
    "/gyms/:gymId/shifts",
    {
      schema: {
        tags: ["gym staff"], summary: "Plan a shift on one or more dates (an end before the start runs past midnight)", params: GymParams,
        body: z.object({
          userId: Uuid, branchId: Uuid.nullable().default(null), dates: z.array(DateStr).min(1).max(31), start: Time, end: Time,
          note: z.string().trim().max(200).default(""),
        }),
        response: { 201: z.object({ items: z.array(ShiftOut) }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const b = req.body;
      req.authz.require("staff.schedule", gymId, b.branchId);
      await staffInGym(gymId, b.userId);
      if (b.start === b.end) throw badRequest("A shift needs different start and end times");
      const overnight = b.end < b.start;
      const ids = await db.transaction().execute(async (tx) => {
        const out: string[] = [];
        for (const d of [...new Set(b.dates)].sort()) {
          const endDate = overnight ? addDays(d, 1) : d;
          const clash = await tx.selectFrom("gym_shifts").select("id").where("gym_id", "=", gymId).where("user_id", "=", b.userId)
            .where(sql<boolean>`starts_at < (${endDate}::date + ${b.end}::time) at time zone 'Africa/Cairo'`)
            .where(sql<boolean>`ends_at > (${d}::date + ${b.start}::time) at time zone 'Africa/Cairo'`).executeTakeFirst();
          if (clash) throw conflict(`They already have a shift that overlaps on ${d}`);
          const r = await tx.insertInto("gym_shifts").values({
            gym_id: gymId, branch_id: b.branchId, user_id: b.userId, note: b.note, created_by: req.user.id,
            starts_at: sql`(${d}::date + ${b.start}::time) at time zone 'Africa/Cairo'`,
            ends_at: sql`(${endDate}::date + ${b.end}::time) at time zone 'Africa/Cairo'`,
          }).returning("id").executeTakeFirstOrThrow();
          out.push(r.id);
        }
        if (b.userId !== req.user.id) {
          const g = await tx.selectFrom("gyms").select("name").where("id", "=", gymId).executeTakeFirstOrThrow();
          const days = [...new Set(b.dates)].sort();
          await notify(tx, b.userId, {
            type: "staff.shift_added", titleEn: "New shifts", titleAr: "شيفتات جديدة",
            bodyEn: `${g.name}: ${days.length} shift(s) from ${days[0]}, ${b.start} to ${b.end}.`,
            bodyAr: `${g.name}: ${days.length} شيفت من ${days[0]}، من ${b.start} لـ ${b.end}.`,
            data: { gymId },
          });
        }
        await audit(tx, req.auditCtx, { action: "shift.created", entityType: "gym_shift", entityId: out[0] ?? null, gymId, after: b });
        return out;
      });
      return reply.code(201).send({ items: (await shiftBase().where("s.id", "in", ids).orderBy("s.starts_at").execute()).map(toShift) });
    },
  );

  app.delete(
    "/gyms/:gymId/shifts/:shiftId",
    { schema: { tags: ["gym staff"], params: z.object({ gymId: Uuid, shiftId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId, shiftId } = req.params;
      const s = await db.selectFrom("gym_shifts").select(["id", "branch_id"]).where("id", "=", shiftId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!s) throw notFound("Shift");
      req.authz.require("staff.schedule", gymId, s.branch_id);
      await db.transaction().execute(async (tx) => {
        await tx.deleteFrom("gym_shifts").where("id", "=", s.id).execute();
        await audit(tx, req.auditCtx, { action: "shift.deleted", entityType: "gym_shift", entityId: s.id, gymId });
      });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/gyms/:gymId/shifts/copy-week",
    {
      schema: {
        tags: ["gym staff"], summary: "Copy a week of shifts (7 days from `from`) to the week starting `to`, skipping clashes", params: GymParams,
        body: z.object({ from: DateStr, to: DateStr }), response: { 200: z.object({ copied: z.number(), skipped: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("staff.schedule", gymId);
      const { from, to } = req.body;
      const shift = Math.round((Date.parse(to) - Date.parse(from)) / 86_400_000);
      if (shift < 7 && shift > -7) throw badRequest("Pick a different week to copy to");
      return db.transaction().execute(async (tx) => {
        let q = tx.selectFrom("gym_shifts").selectAll().where("gym_id", "=", gymId)
          .where(sql<boolean>`(starts_at at time zone 'Africa/Cairo')::date between ${from}::date and ${addDays(from, 6)}::date`);
        if (!scope.all) q = q.where("branch_id", "in", scope.branchIds);
        let copied = 0, skipped = 0;
        for (const s of await q.execute()) {
          const ins = await sql<{ id: string }>`
            insert into gym_shifts (gym_id, branch_id, user_id, starts_at, ends_at, note, created_by)
            select ${gymId}, ${s.branch_id}, ${s.user_id}, ${s.starts_at}::timestamptz + make_interval(days => ${shift}), ${s.ends_at}::timestamptz + make_interval(days => ${shift}), ${s.note}, ${req.user.id}
             where not exists (select 1 from gym_shifts x where x.gym_id = ${gymId} and x.user_id = ${s.user_id}
                                and x.starts_at < ${s.ends_at}::timestamptz + make_interval(days => ${shift})
                                and x.ends_at > ${s.starts_at}::timestamptz + make_interval(days => ${shift}))
            returning id`.execute(tx);
          if (ins.rows.length) copied++;
          else skipped++;
        }
        await audit(tx, req.auditCtx, { action: "shift.week_copied", entityType: "gym", entityId: gymId, gymId, after: { from, to, copied } });
        return { copied, skipped };
      });
    },
  );

  // ------------------------------------------------------- clock in/out
  const MeOut = z.object({
    open: AttendanceOut.nullable(), shifts: z.array(ShiftOut), minutesThisMonth: z.number(), lateMinThisMonth: z.number(), recent: z.array(AttendanceOut),
  });
  const loadMe = async (gymId: string, userId: string) => {
    const t = today();
    const { from, to } = monthRange(t.slice(0, 7));
    const open = await attBase().where("a.gym_id", "=", gymId).where("a.user_id", "=", userId).where("a.clock_out", "is", null).executeTakeFirst();
    const shifts = await shiftBase().where("s.gym_id", "=", gymId).where("s.user_id", "=", userId).where("s.ends_at", ">", sql<Date>`now()`)
      .where(sql<boolean>`(s.starts_at at time zone 'Africa/Cairo')::date <= ${addDays(t, 6)}::date`).orderBy("s.starts_at").execute();
    const sums = await sql<{ minutes: string; late: string }>`
      select coalesce(sum(extract(epoch from (clock_out - clock_in)) / 60) filter (where clock_out is not null), 0) as minutes, coalesce(sum(late_min), 0) as late
        from gym_staff_attendance where gym_id = ${gymId} and user_id = ${userId} and clock_in >= ${from} and clock_in < ${to}`.execute(db);
    const recent = await attBase().where("a.gym_id", "=", gymId).where("a.user_id", "=", userId).orderBy("a.clock_in", "desc").limit(10).execute();
    return {
      open: open ? toAtt(open) : null, shifts: shifts.map(toShift), minutesThisMonth: Math.round(Number(sums.rows[0]?.minutes ?? 0)),
      lateMinThisMonth: Number(sums.rows[0]?.late ?? 0), recent: recent.map(toAtt),
    };
  };

  app.get(
    "/gyms/:gymId/staff/me",
    { schema: { tags: ["gym staff"], summary: "My clock-in, my next shifts and my hours this month", params: GymParams, response: { 200: MeOut, ...errorResponses } } },
    async (req) => {
      if (!isStaff(req, req.params.gymId)) throw forbidden();
      return loadMe(req.params.gymId, req.user.id);
    },
  );

  app.post(
    "/gyms/:gymId/staff/clock-in",
    {
      schema: {
        tags: ["gym staff"], summary: "Start my shift; late minutes count from the planned start", params: GymParams,
        body: z.object({ branchId: Uuid.nullable().default(null), latitude: z.number().min(-90).max(90).optional(), longitude: z.number().min(-180).max(180).optional() }),
        response: { 200: MeOut, ...errorResponses },
      },
      config: { rateLimit: { max: 20, timeWindow: "1 minute" } },
    },
    async (req) => {
      const gymId = req.params.gymId;
      if (!isStaff(req, gymId)) throw forbidden();
      const b = req.body;
      // The shift that's on now, or starts within the hour.
      const shift = await db.selectFrom("gym_shifts").selectAll().where("gym_id", "=", gymId).where("user_id", "=", req.user.id)
        .where(sql<boolean>`starts_at - interval '1 hour' <= now()`).where(sql<boolean>`ends_at > now()`).orderBy("starts_at").executeTakeFirst();
      const branchId = b.branchId ?? shift?.branch_id ?? null;
      if (branchId) {
        const br = await db.selectFrom("gym_branches").select(["latitude", "longitude", "checkin_radius_m"]).where("id", "=", branchId).where("gym_id", "=", gymId).executeTakeFirst();
        if (!br) throw notFound("Branch");
        if (br.latitude != null && br.longitude != null && b.latitude != null && b.longitude != null
          && distanceM(br.latitude, br.longitude, b.latitude, b.longitude) > Math.max(br.checkin_radius_m, 150)) {
          throw forbidden("You need to be at the gym to clock in");
        }
      }
      const late = shift ? Math.max(0, Math.floor((Date.now() - new Date(shift.starts_at).getTime()) / 60000)) : 0;
      try {
        await db.insertInto("gym_staff_attendance").values({
          gym_id: gymId, branch_id: branchId, user_id: req.user.id, shift_id: shift?.id ?? null, clock_in: sql`now()`, late_min: late > GRACE_MIN ? late : 0,
        }).execute();
      } catch (e) {
        if ((e as { code?: string }).code === "23505") throw conflict("You're already clocked in");
        throw e;
      }
      return loadMe(gymId, req.user.id);
    },
  );

  app.post(
    "/gyms/:gymId/staff/clock-out",
    { schema: { tags: ["gym staff"], summary: "End my shift", params: GymParams, response: { 200: MeOut, ...errorResponses } } },
    async (req) => {
      const gymId = req.params.gymId;
      if (!isStaff(req, gymId)) throw forbidden();
      const r = await db.updateTable("gym_staff_attendance").set({ clock_out: sql`greatest(now(), clock_in + interval '1 minute')` })
        .where("gym_id", "=", gymId).where("user_id", "=", req.user.id).where("clock_out", "is", null)
        .where(sql<boolean>`now() - clock_in <= interval '20 hours'`).returning("id").executeTakeFirst();
      if (!r) throw conflict("You aren't clocked in (or it's been over 20 hours: ask your manager to fix it)");
      return loadMe(gymId, req.user.id);
    },
  );

  // ------------------------------------------------ attendance (managers)
  const DayPerson = z.object({
    userId: z.string(), name: z.string(), roles: z.array(z.string()), shifts: z.array(ShiftOut), attendance: z.array(AttendanceOut),
    status: z.enum(["in", "done", "late", "absent", "upcoming", "off"]),
  });
  app.get(
    "/gyms/:gymId/staff/day",
    {
      schema: {
        tags: ["gym staff"], summary: "Who's on shift on a date, who came, who's late or absent", params: GymParams, querystring: z.object({ date: DateStr.optional() }),
        response: { 200: z.object({ date: z.string(), items: z.array(DayPerson) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("staff.schedule", gymId);
      const date = req.query.date ?? today();
      const onDay = (col: string) => sql<boolean>`(${sql.ref(col)} at time zone 'Africa/Cairo')::date = ${date}::date`;
      let sq = shiftBase().where("s.gym_id", "=", gymId).where(onDay("s.starts_at"));
      // A clock-in just after midnight for a shift that began the day before belongs to that shift's day.
      let aq = attBase().where("a.gym_id", "=", gymId).where((eb) => eb.or([
        onDay("a.clock_in"),
        eb("a.shift_id", "in", eb.selectFrom("gym_shifts as ds").select("ds.id").where("ds.gym_id", "=", gymId).where(onDay("ds.starts_at"))),
      ]));
      if (!scope.all) {
        sq = sq.where("s.branch_id", "in", scope.branchIds);
        aq = aq.where("a.branch_id", "in", scope.branchIds);
      }
      const [shifts, att] = [(await sq.orderBy("s.starts_at").execute()).map(toShift), (await aq.orderBy("a.clock_in").execute()).map(toAtt)];
      const staff = await db.selectFrom("user_roles as ur").leftJoin("profiles as p", "p.user_id", "ur.user_id").select(["ur.user_id", "ur.role_code", "p.display_name"])
        .where("ur.gym_id", "=", gymId).where("ur.role_code", "in", STAFF_ROLES).execute();
      const now = Date.now();
      const people = new Map<string, { name: string; roles: string[] }>();
      for (const s of staff) {
        const p = people.get(s.user_id);
        if (p) p.roles.push(s.role_code);
        else people.set(s.user_id, { name: s.display_name ?? "", roles: [s.role_code] });
      }
      const items = [...people.entries()].map(([userId, p]) => {
        const sh = shifts.filter((s) => s.userId === userId), at = att.filter((a) => a.userId === userId);
        const status = at.some((a) => !a.clockOut) ? "in"
          : at.length ? (at.some((a) => a.lateMin > 0) ? "late" : "done")
          : sh.length ? (sh.some((s) => s.startsAt.getTime() + GRACE_MIN * 60000 < now) ? "absent" : "upcoming")
          : "off";
        return { userId, name: p.name, roles: p.roles, shifts: sh, attendance: at, status } as const;
      }).filter((x) => x.status !== "off" || scope.all);
      const order = { in: 0, late: 1, absent: 2, upcoming: 3, done: 4, off: 5 };
      return { date, items: items.sort((a, b) => order[a.status] - order[b.status] || a.name.localeCompare(b.name)) };
    },
  );

  app.post(
    "/gyms/:gymId/staff/attendance",
    {
      schema: {
        tags: ["gym staff"], summary: "Add a missed clock-in by hand", params: GymParams,
        body: z.object({ userId: Uuid, branchId: Uuid.nullable().default(null), clockIn: z.coerce.date(), clockOut: z.coerce.date().nullable().default(null), note: z.string().trim().max(200).default("") }),
        response: { 201: AttendanceOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const b = req.body;
      req.authz.require("staff.schedule", gymId, b.branchId);
      await staffInGym(gymId, b.userId);
      if (b.clockIn.getTime() > Date.now() + 60_000) throw badRequest("That time hasn't come yet");
      if (b.clockOut && b.clockOut <= b.clockIn) throw badRequest("Clock-out must be after clock-in");
      const id = await db.transaction().execute(async (tx) => {
        try {
          const r = await tx.insertInto("gym_staff_attendance").values({
            gym_id: gymId, branch_id: b.branchId, user_id: b.userId, clock_in: b.clockIn, clock_out: b.clockOut, method: "manual", note: b.note, edited_by: req.user.id,
          }).returning("id").executeTakeFirstOrThrow();
          await audit(tx, req.auditCtx, { action: "attendance.added", entityType: "gym_staff_attendance", entityId: r.id, gymId, after: b });
          return r.id;
        } catch (e) {
          if ((e as { code?: string }).code === "23505") throw conflict("They're already clocked in");
          if ((e as { code?: string }).code === "23514") throw badRequest("A shift can't be longer than 20 hours");
          throw e;
        }
      });
      return reply.code(201).send(toAtt(await attBase().where("a.id", "=", id).executeTakeFirstOrThrow()));
    },
  );

  app.patch(
    "/gyms/:gymId/staff/attendance/:attendanceId",
    {
      schema: {
        tags: ["gym staff"], summary: "Fix a clock-in or clock-out time, or forgive lateness", params: z.object({ gymId: Uuid, attendanceId: Uuid }),
        body: z.object({ clockIn: z.coerce.date().optional(), clockOut: z.coerce.date().nullable().optional(), lateMin: z.number().int().min(0).max(1440).optional(), note: z.string().trim().max(200).optional() }),
        response: { 200: AttendanceOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, attendanceId } = req.params;
      const b = req.body;
      await db.transaction().execute(async (tx) => {
        const a = await tx.selectFrom("gym_staff_attendance").selectAll().where("id", "=", attendanceId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!a) throw notFound("Attendance");
        req.authz.require("staff.schedule", gymId, a.branch_id);
        if (a.user_id === req.user.id && !req.authz.scopeIn("payroll.manage", gymId)) throw forbidden("Someone else has to fix your own hours");
        try {
          await tx.updateTable("gym_staff_attendance").set({
            ...(b.clockIn && { clock_in: b.clockIn }), ...(b.clockOut !== undefined && { clock_out: b.clockOut }), ...(b.lateMin !== undefined && { late_min: b.lateMin }),
            ...(b.note !== undefined && { note: b.note }), edited_by: req.user.id,
          }).where("id", "=", a.id).execute();
        } catch (e) {
          if ((e as { code?: string }).code === "23514") throw badRequest("Clock-out must be after clock-in, within 20 hours");
          throw e;
        }
        await audit(tx, req.auditCtx, { action: "attendance.fixed", entityType: "gym_staff_attendance", entityId: a.id, gymId, before: a, after: b });
      });
      return toAtt(await attBase().where("a.id", "=", attendanceId).executeTakeFirstOrThrow());
    },
  );

  // --------------------------------------------------------- pay settings
  const PayIn = z.object({ monthlySalary: Money, hourlyRate: Money, ptCommissionPct: z.number().min(0).max(100), classRate: Money });
  app.put(
    "/gyms/:gymId/staff/:userId/pay",
    {
      schema: { tags: ["gym staff"], summary: "Set someone's pay", params: z.object({ gymId: Uuid, userId: Uuid }), body: PayIn, response: { 200: PayIn, ...errorResponses } },
    },
    async (req) => {
      const { gymId, userId } = req.params;
      req.authz.require("payroll.manage", gymId);
      await staffInGym(gymId, userId);
      const b = req.body;
      const v = { monthly_salary: b.monthlySalary, hourly_rate: b.hourlyRate, pt_commission_pct: b.ptCommissionPct, class_rate: b.classRate, updated_by: req.user.id, updated_at: sql<Date>`now()` };
      await db.transaction().execute(async (tx) => {
        await tx.insertInto("gym_staff_pay").values({ gym_id: gymId, user_id: userId, ...v }).onConflict((oc) => oc.columns(["gym_id", "user_id"]).doUpdateSet(v)).execute();
        await audit(tx, req.auditCtx, { action: "staff.pay_set", entityType: "user", entityId: userId, gymId, after: b });
      });
      return b;
    },
  );

  // -------------------------------------------------------------- payroll
  const Line = z.object({
    userId: z.string(), name: z.string(), roles: z.array(z.string()), monthlySalary: z.number(), hourlyRate: z.number(), ptCommissionPct: z.number(), classRate: z.number(),
    minutes: z.number(), hoursPay: z.number(), shifts: z.number(), shiftsWorked: z.number(), shiftsMissed: z.number(), lateMin: z.number(),
    ptSessions: z.number(), ptValue: z.number(), ptCommission: z.number(), classesTaught: z.number(), classPay: z.number(),
    bonuses: z.number(), deductions: z.number(), advances: z.number(), total: z.number(),
    paid: z.object({ amount: z.number(), method: z.string(), at: z.date() }).nullable(),
  });
  const AdjOut = z.object({ id: z.string(), userId: z.string(), kind: z.string(), amount: z.number(), note: z.string(), createdAt: z.date() });

  app.get(
    "/gyms/:gymId/payroll",
    {
      schema: {
        tags: ["gym staff"], summary: "Each person's pay for a month, with what it's made of", params: GymParams, querystring: z.object({ month: Month.optional() }),
        response: { 200: z.object({ month: z.string(), items: z.array(Line), adjustments: z.array(AdjOut), total: z.number(), paid: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("payroll.manage", gymId);
      const month = req.query.month ?? today().slice(0, 7);
      const items = await payroll(db, gymId, month, today());
      const adj = await db.selectFrom("gym_payroll_adjustments").selectAll().where("gym_id", "=", gymId).where("month", "=", month).orderBy("created_at").execute();
      return {
        month, items,
        adjustments: adj.map((a) => ({ id: a.id, userId: a.user_id, kind: a.kind, amount: Number(a.amount), note: a.note, createdAt: a.created_at })),
        total: round2(items.reduce((s, x) => s + x.total, 0)), paid: round2(items.reduce((s, x) => s + (x.paid?.amount ?? 0), 0)),
      };
    },
  );

  const monthPaid = async (gymId: string, userId: string, month: string) =>
    !!(await db.selectFrom("gym_payroll_payments").select("id").where("gym_id", "=", gymId).where("user_id", "=", userId).where("month", "=", month).executeTakeFirst());

  app.post(
    "/gyms/:gymId/payroll/adjustments",
    {
      schema: {
        tags: ["gym staff"], summary: "A bonus, deduction, or advance (an advance is paid now and comes off the salary)", params: GymParams,
        body: z.object({
          userId: Uuid, month: Month, kind: z.enum(["bonus", "deduction", "advance"]), amount: Money.min(0.01), note: z.string().trim().max(200).default(""),
          method: PayMethod.default("cash"),
        }),
        response: { 201: AdjOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const b = req.body;
      req.authz.require("payroll.manage", gymId);
      await staffInGym(gymId, b.userId);
      if (await monthPaid(gymId, b.userId, b.month)) throw conflict("That month is already paid");
      const r = await db.transaction().execute(async (tx) => {
        let expenseId: string | null = null;
        if (b.kind === "advance") {
          const name = await tx.selectFrom("profiles").select("display_name").where("user_id", "=", b.userId).executeTakeFirst();
          const e = await tx.insertInto("gym_expenses").values({
            gym_id: gymId, category: "salaries", amount: b.amount, method: b.method, spent_on: today(), note: `سلفة ${name?.display_name ?? ""} ${b.month}`.trim(), created_by: req.user.id,
          }).returning("id").executeTakeFirstOrThrow();
          expenseId = e.id;
        }
        const a = await tx.insertInto("gym_payroll_adjustments").values({
          gym_id: gymId, user_id: b.userId, month: b.month, kind: b.kind, amount: b.amount, note: b.note, expense_id: expenseId, created_by: req.user.id,
        }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: `payroll.${b.kind}`, entityType: "gym_payroll_adjustment", entityId: a.id, gymId, after: b });
        return a;
      });
      return reply.code(201).send({ id: r.id, userId: r.user_id, kind: r.kind, amount: Number(r.amount), note: r.note, createdAt: r.created_at });
    },
  );

  app.delete(
    "/gyms/:gymId/payroll/adjustments/:adjustmentId",
    { schema: { tags: ["gym staff"], params: z.object({ gymId: Uuid, adjustmentId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId, adjustmentId } = req.params;
      req.authz.require("payroll.manage", gymId);
      const a = await db.selectFrom("gym_payroll_adjustments").selectAll().where("id", "=", adjustmentId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!a) throw notFound("Adjustment");
      if (await monthPaid(gymId, a.user_id, a.month)) throw conflict("That month is already paid");
      await db.transaction().execute(async (tx) => {
        if (a.expense_id) {
          await tx.updateTable("gym_expenses").set({ voided_at: sql`now()`, voided_by: req.user.id, void_reason: "Advance removed" }).where("id", "=", a.expense_id).where("voided_at", "is", null).execute();
        }
        await tx.deleteFrom("gym_payroll_adjustments").where("id", "=", a.id).execute();
        await audit(tx, req.auditCtx, { action: "payroll.adjustment_removed", entityType: "gym_payroll_adjustment", entityId: a.id, gymId, before: a });
      });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/gyms/:gymId/payroll/pay",
    {
      schema: {
        tags: ["gym staff"], summary: "Pay someone's salary for a month; it's recorded as a salaries expense", params: GymParams,
        body: z.object({ userId: Uuid, month: Month, method: PayMethod.default("cash") }),
        response: { 200: Line, ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const b = req.body;
      req.authz.require("payroll.manage", gymId);
      if (b.month > today().slice(0, 7)) throw badRequest("That month hasn't started yet");
      const line = (await payroll(db, gymId, b.month, today())).find((x) => x.userId === b.userId);
      if (!line) throw notFound("Staff member");
      if (line.paid) throw conflict("That month is already paid");
      await db.transaction().execute(async (tx) => {
        let expenseId: string | null = null;
        if (line.total > 0) {
          const e = await tx.insertInto("gym_expenses").values({
            gym_id: gymId, category: "salaries", amount: line.total, method: b.method, spent_on: today(), note: `مرتب ${line.name} ${b.month}`.trim(), created_by: req.user.id,
          }).returning("id").executeTakeFirstOrThrow();
          expenseId = e.id;
        }
        try {
          await tx.insertInto("gym_payroll_payments").values({
            gym_id: gymId, user_id: b.userId, month: b.month, amount: line.total, method: b.method, expense_id: expenseId, created_by: req.user.id,
            breakdown: JSON.stringify({ ...line, paid: undefined }),
          }).execute();
        } catch (e) {
          if ((e as { code?: string }).code === "23505") throw conflict("That month is already paid");
          throw e;
        }
        if (b.userId !== req.user.id) {
          await notify(tx, b.userId, {
            type: "staff.paid", titleEn: "Salary paid", titleAr: "مرتبك اتصرف",
            bodyEn: `Your pay for ${b.month}: ${line.total}.`, bodyAr: `مرتب ${b.month}: ${line.total}.`, data: { gymId, month: b.month },
            dedupeKey: `staff.paid:${gymId}:${b.month}`,
          });
        }
        await audit(tx, req.auditCtx, { action: "payroll.paid", entityType: "user", entityId: b.userId, gymId, after: { month: b.month, amount: line.total, method: b.method } });
      });
      return (await payroll(db, gymId, b.month, today())).find((x) => x.userId === b.userId)!;
    },
  );
};
