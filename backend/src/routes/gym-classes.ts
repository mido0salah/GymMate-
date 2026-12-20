import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { bookClass, cancelBooking, weekdayOf } from "../services/classes.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";

// Group classes and personal training: the weekly class schedule, booking with
// a waitlist, rosters and attendance; PT packages, sales, sessions; and the
// member's side of both.

const Money = z.number().min(0).max(1_000_000).multipleOf(0.01);
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Time = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);
const GymParams = z.object({ gymId: Uuid });
const PayMethod = z.enum(["cash", "card", "wallet", "bank_transfer"]);
const round2 = (n: number) => Math.round(n * 100) / 100;

const ClassOut = z.object({
  id: z.string(), branchId: z.string(), name: z.string(), description: z.string(), coachUserId: z.string().nullable(), coachName: z.string().nullable(),
  weekday: z.number(), startsAt: z.string(), durationMin: z.number(), capacity: z.number(), bookAheadDays: z.number(), cancelCutoffMin: z.number(),
  gender: z.string().nullable(), status: z.string(),
});
type ClassRow = {
  id: string; branch_id: string; name: string; description: string; coach_user_id: string | null; coach_name: string | null; weekday: number; starts_at: string;
  duration_min: number; capacity: number; book_ahead_days: number; cancel_cutoff_min: number; gender: string | null; status: string;
};
const toClass = (c: ClassRow) => ({
  id: c.id, branchId: c.branch_id, name: c.name, description: c.description, coachUserId: c.coach_user_id, coachName: c.coach_name, weekday: c.weekday,
  startsAt: c.starts_at.slice(0, 5), durationMin: c.duration_min, capacity: c.capacity, bookAheadDays: c.book_ahead_days, cancelCutoffMin: c.cancel_cutoff_min,
  gender: c.gender, status: c.status,
});

const Occurrence = ClassOut.extend({
  date: z.string(), booked: z.number(), waitlist: z.number(), spotsLeft: z.number(), cancelled: z.boolean(), cancelReason: z.string().nullable(),
});

const PtPackageOut = z.object({ id: z.string(), nameEn: z.string(), nameAr: z.string(), sessions: z.number(), price: z.number(), validDays: z.number(), coachSharePct: z.number(), status: z.string() });
const toPkg = (p: { id: string; name_en: string; name_ar: string; sessions: number; price: string; valid_days: number; coach_share_pct: string; status: string }) => ({
  id: p.id, nameEn: p.name_en, nameAr: p.name_ar, sessions: p.sessions, price: Number(p.price), validDays: p.valid_days, coachSharePct: Number(p.coach_share_pct), status: p.status,
});
const PtSessionOut = z.object({
  id: z.string(), subscriptionId: z.string(), coachUserId: z.string().nullable(), coachName: z.string().nullable(), scheduledAt: z.date(), durationMin: z.number(),
  status: z.string(), note: z.string(), memberId: z.string(), memberName: z.string(), memberPhone: z.string().nullable(),
});
const PtSubOut = z.object({
  id: z.string(), memberId: z.string(), memberName: z.string(), nameEn: z.string(), nameAr: z.string(), coachUserId: z.string().nullable(), coachName: z.string().nullable(),
  sessionsTotal: z.number(), sessionsUsed: z.number(), sessionsLeft: z.number(), price: z.number(), amountPaid: z.number(), balance: z.number(),
  startsOn: z.string(), endsOn: z.string(), status: z.string(), sessions: z.array(PtSessionOut),
});

export const gymClassRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();

  // ------------------------------------------------------------ schedule
  const coachName = async (gymId: string, userId: string | null | undefined, typed: string | null | undefined) => {
    if (!userId) return typed ?? null;
    const s = await db.selectFrom("user_roles as ur").leftJoin("profiles as p", "p.user_id", "ur.user_id").select("p.display_name")
      .where("ur.user_id", "=", userId).where("ur.gym_id", "=", gymId).executeTakeFirst();
    if (!s) throw badRequest("That coach doesn't work at this gym");
    return typed || s.display_name || null;
  };

  const ClassIn = z.object({
    branchId: Uuid,
    name: z.string().trim().min(2).max(60),
    description: z.string().trim().max(500).default(""),
    coachUserId: Uuid.nullable().default(null),
    coachName: z.string().trim().max(60).nullable().default(null),
    weekdays: z.array(z.number().int().min(0).max(6)).min(1).max(7),
    startsAt: Time,
    durationMin: z.number().int().min(15).max(240).default(60),
    capacity: z.number().int().min(1).max(500),
    bookAheadDays: z.number().int().min(0).max(30).default(7),
    cancelCutoffMin: z.number().int().min(0).max(2880).default(120),
    gender: z.enum(["male", "female"]).nullable().default(null),
  });

  app.get(
    "/gyms/:gymId/classes",
    { schema: { tags: ["gym classes"], summary: "The weekly class schedule", params: GymParams, querystring: z.object({ all: z.coerce.boolean().default(false) }), response: { 200: z.object({ items: z.array(ClassOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requireScope("class.roster", req.params.gymId);
      let q = db.selectFrom("gym_classes").selectAll().where("gym_id", "=", req.params.gymId);
      if (!req.query.all) q = q.where("status", "=", "active");
      return { items: (await q.orderBy("weekday").orderBy("starts_at").execute()).map(toClass) };
    },
  );

  app.post(
    "/gyms/:gymId/classes",
    {
      schema: {
        tags: ["gym classes"], summary: "Add a class to the weekly schedule (one entry per weekday chosen)", params: GymParams, body: ClassIn,
        response: { 201: z.object({ items: z.array(ClassOut) }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const b = req.body;
      req.authz.require("class.manage", gymId, b.branchId);
      const branch = await db.selectFrom("gym_branches").select("id").where("id", "=", b.branchId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!branch) throw notFound("Branch");
      const coach = await coachName(gymId, b.coachUserId, b.coachName);
      const rows = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_classes").values([...new Set(b.weekdays)].map((weekday) => ({
          gym_id: gymId, branch_id: b.branchId, name: b.name, description: b.description, coach_user_id: b.coachUserId, coach_name: coach, weekday,
          starts_at: b.startsAt, duration_min: b.durationMin, capacity: b.capacity, book_ahead_days: b.bookAheadDays, cancel_cutoff_min: b.cancelCutoffMin, gender: b.gender,
        }))).returningAll().execute();
        await audit(tx, req.auditCtx, { action: "class.created", entityType: "gym_class", entityId: r[0]!.id, gymId, after: b });
        return r;
      });
      return reply.code(201).send({ items: rows.map(toClass) });
    },
  );

  app.patch(
    "/gyms/:gymId/classes/:classId",
    {
      schema: {
        tags: ["gym classes"], summary: "Change a class (bookings stay) or archive it", params: z.object({ gymId: Uuid, classId: Uuid }),
        body: patchOf(ClassIn.omit({ branchId: true, weekdays: true })).extend({ weekday: z.number().int().min(0).max(6).optional(), status: z.enum(["active", "archived"]).optional() }).strict(),
        response: { 200: ClassOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, classId } = req.params;
      const b = req.body;
      const row = await db.transaction().execute(async (tx) => {
        const c = await tx.selectFrom("gym_classes").selectAll().where("id", "=", classId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!c) throw notFound("Class");
        req.authz.require("class.manage", gymId, c.branch_id);
        const coach = b.coachUserId !== undefined || b.coachName !== undefined ? await coachName(gymId, b.coachUserId ?? c.coach_user_id, b.coachName ?? null) : c.coach_name;
        const r = await tx.updateTable("gym_classes").set({
          ...(b.name !== undefined && { name: b.name }), ...(b.description !== undefined && { description: b.description }),
          ...(b.coachUserId !== undefined && { coach_user_id: b.coachUserId }), coach_name: coach,
          ...(b.weekday !== undefined && { weekday: b.weekday }), ...(b.startsAt !== undefined && { starts_at: b.startsAt }),
          ...(b.durationMin !== undefined && { duration_min: b.durationMin }), ...(b.capacity !== undefined && { capacity: b.capacity }),
          ...(b.bookAheadDays !== undefined && { book_ahead_days: b.bookAheadDays }), ...(b.cancelCutoffMin !== undefined && { cancel_cutoff_min: b.cancelCutoffMin }),
          ...(b.gender !== undefined && { gender: b.gender }), ...(b.status !== undefined && { status: b.status }),
        }).where("id", "=", c.id).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: b.status === "archived" ? "class.archived" : "class.updated", entityType: "gym_class", entityId: c.id, gymId, after: b });
        return r;
      });
      return toClass(row);
    },
  );

  /** Each run of each class in [from, from + days), with how full it is. */
  const occurrences = async (gymId: string, from: string, days: number, branchIds?: string[]) => {
    let q = db.selectFrom("gym_classes").selectAll().where("gym_id", "=", gymId).where("status", "=", "active");
    if (branchIds) q = q.where("branch_id", "in", branchIds.length ? branchIds : ["00000000-0000-0000-0000-000000000000"]);
    const classes = await q.orderBy("starts_at").execute();
    if (!classes.length) return [];
    const to = addDays(from, days - 1);
    const ids = classes.map((c) => c.id);
    const counts = await db.selectFrom("gym_class_bookings").select(["class_id", "class_date", "status", (eb) => eb.fn.countAll<string>().as("n")])
      .where("class_id", "in", ids).where("class_date", ">=", from).where("class_date", "<=", to).where("status", "<>", "cancelled")
      .groupBy(["class_id", "class_date", "status"]).execute();
    const offs = await db.selectFrom("gym_class_cancellations").selectAll().where("class_id", "in", ids).where("class_date", ">=", from).where("class_date", "<=", to).execute();
    const key = (id: string, d: string) => `${id}|${d}`;
    const booked = new Map<string, number>(), waiting = new Map<string, number>();
    for (const c of counts) {
      const m = c.status === "waitlist" ? waiting : booked;
      m.set(key(c.class_id, c.class_date), (m.get(key(c.class_id, c.class_date)) ?? 0) + Number(c.n));
    }
    const off = new Map(offs.map((o) => [key(o.class_id, o.class_date), o.reason]));
    const out = [];
    for (let i = 0; i < days; i++) {
      const date = addDays(from, i);
      const wd = weekdayOf(date);
      for (const c of classes.filter((x) => x.weekday === wd)) {
        const k = key(c.id, date);
        const n = booked.get(k) ?? 0;
        out.push({ ...toClass(c), date, booked: n, waitlist: waiting.get(k) ?? 0, spotsLeft: Math.max(0, c.capacity - n), cancelled: off.has(k), cancelReason: off.get(k) || null });
      }
    }
    return out;
  };

  app.get(
    "/gyms/:gymId/classes/schedule",
    {
      schema: {
        tags: ["gym classes"], summary: "Classes by date with bookings, for the desk and coaches", params: GymParams,
        querystring: z.object({ from: DateStr.optional(), days: z.coerce.number().int().min(1).max(31).default(7) }),
        response: { 200: z.object({ items: z.array(Occurrence) }), ...errorResponses },
      },
    },
    async (req) => {
      const scope = req.authz.requireScope("class.roster", req.params.gymId);
      return { items: await occurrences(req.params.gymId, req.query.from ?? today(), req.query.days, scope.all ? undefined : scope.branchIds) };
    },
  );

  const CParams = z.object({ gymId: Uuid, classId: Uuid });
  const RosterOut = z.object({
    bookingId: z.string(), memberId: z.string(), fullName: z.string(), phone: z.string().nullable(), status: z.string(), lateCancel: z.boolean(), createdAt: z.date(),
  });

  const loadClass = async (gymId: string, classId: string) => {
    const c = await db.selectFrom("gym_classes").selectAll().where("id", "=", classId).where("gym_id", "=", gymId).executeTakeFirst();
    if (!c) throw notFound("Class");
    return c;
  };

  app.get(
    "/gyms/:gymId/classes/:classId/roster",
    {
      schema: {
        tags: ["gym classes"], summary: "Who's booked for a class on a date (and the waitlist, in order)", params: CParams, querystring: z.object({ date: DateStr }),
        response: { 200: z.object({ class: ClassOut, date: z.string(), cancelled: z.boolean(), items: z.array(RosterOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, classId } = req.params;
      const c = await loadClass(gymId, classId);
      req.authz.require("class.roster", gymId, c.branch_id);
      const rows = await db.selectFrom("gym_class_bookings as b").innerJoin("gym_members as gm", "gm.id", "b.member_id")
        .select(["b.id", "b.member_id", "gm.full_name", "gm.phone", "b.status", "b.late_cancel", "b.created_at"])
        .where("b.class_id", "=", classId).where("b.class_date", "=", req.query.date)
        .orderBy(sql`case b.status when 'attended' then 0 when 'booked' then 0 when 'no_show' then 0 when 'waitlist' then 1 else 2 end`)
        .orderBy(sql`coalesce(b.waitlisted_at, b.created_at)`).execute();
      const off = await db.selectFrom("gym_class_cancellations").select("class_id").where("class_id", "=", classId).where("class_date", "=", req.query.date).executeTakeFirst();
      return {
        class: toClass(c), date: req.query.date, cancelled: !!off,
        items: rows.map((r) => ({ bookingId: r.id, memberId: r.member_id, fullName: r.full_name, phone: r.phone, status: r.status, lateCancel: r.late_cancel, createdAt: r.created_at })),
      };
    },
  );

  app.post(
    "/gyms/:gymId/classes/:classId/bookings",
    {
      schema: {
        tags: ["gym classes"], summary: "Book a member at the desk (waitlist if full)", params: CParams, body: z.object({ memberId: Uuid, date: DateStr }),
        response: { 201: z.object({ bookingId: z.string(), status: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, classId } = req.params;
      const c = await loadClass(gymId, classId);
      req.authz.require("class.roster", gymId, c.branch_id);
      const b = await db.transaction().execute((tx) => bookClass(tx, { gymId, classId, date: req.body.date, memberId: req.body.memberId, bookedBy: req.user.id, today: today(), staff: true }));
      return reply.code(201).send({ bookingId: b.id, status: b.status });
    },
  );

  const BParams = z.object({ gymId: Uuid, bookingId: Uuid });
  app.post(
    "/gyms/:gymId/class-bookings/:bookingId/cancel",
    { schema: { tags: ["gym classes"], summary: "Cancel a booking at the desk; the waitlist moves up", params: BParams, response: { 200: z.object({ id: z.string(), lateCancel: z.boolean() }), ...errorResponses } } },
    async (req) => {
      const { gymId, bookingId } = req.params;
      const b = await db.selectFrom("gym_class_bookings as b").innerJoin("gym_classes as c", "c.id", "b.class_id").select("c.branch_id").where("b.id", "=", bookingId).where("b.gym_id", "=", gymId).executeTakeFirst();
      if (!b) throw notFound("Booking");
      req.authz.require("class.roster", gymId, b.branch_id);
      return db.transaction().execute((tx) => cancelBooking(tx, bookingId, gymId));
    },
  );

  app.post(
    "/gyms/:gymId/class-bookings/:bookingId/attendance",
    {
      schema: {
        tags: ["gym classes"], summary: "Mark a booked member as attended or no-show", params: BParams, body: z.object({ status: z.enum(["attended", "no_show"]) }),
        response: { 200: z.object({ id: z.string(), status: z.string() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, bookingId } = req.params;
      return db.transaction().execute(async (tx) => {
        const b = await tx.selectFrom("gym_class_bookings as b").innerJoin("gym_classes as c", "c.id", "b.class_id").select(["b.id", "b.status", "b.class_date", "c.branch_id"])
          .where("b.id", "=", bookingId).where("b.gym_id", "=", gymId).forUpdate("b").executeTakeFirst();
        if (!b) throw notFound("Booking");
        req.authz.require("class.roster", gymId, b.branch_id);
        if (!["booked", "attended", "no_show"].includes(b.status)) throw conflict("Only booked members can be marked");
        if (b.class_date > today()) throw conflict("This class hasn't happened yet");
        await tx.updateTable("gym_class_bookings").set({ status: req.body.status, marked_by: req.user.id }).where("id", "=", b.id).execute();
        return { id: b.id, status: req.body.status };
      });
    },
  );

  app.post(
    "/gyms/:gymId/classes/:classId/cancel-date",
    {
      schema: {
        tags: ["gym classes"], summary: "Cancel one date of a class; everyone booked is told", params: CParams,
        body: z.object({ date: DateStr, reason: z.string().trim().max(200).default("") }),
        response: { 200: z.object({ notified: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, classId } = req.params;
      const c = await loadClass(gymId, classId);
      req.authz.require("class.manage", gymId, c.branch_id);
      if (weekdayOf(req.body.date) !== c.weekday) throw badRequest("This class doesn't run on that day");
      if (req.body.date < today()) throw badRequest("That date has passed");
      const notified = await db.transaction().execute(async (tx) => {
        await tx.insertInto("gym_class_cancellations").values({ class_id: c.id, class_date: req.body.date, reason: req.body.reason, created_by: req.user.id })
          .onConflict((oc) => oc.columns(["class_id", "class_date"]).doNothing()).execute();
        const hit = await tx.updateTable("gym_class_bookings").set({ status: "cancelled", cancelled_at: new Date() })
          .where("class_id", "=", c.id).where("class_date", "=", req.body.date).where("status", "in", ["booked", "waitlist"]).returning("member_id").execute();
        const users = hit.length ? await tx.selectFrom("gym_members").select("user_id").where("id", "in", hit.map((h) => h.member_id)).where("user_id", "is not", null).execute() : [];
        for (const u of users) {
          await notify(tx, u.user_id!, {
            type: "class.cancelled", titleEn: `${c.name} is cancelled`, titleAr: `حصة ${c.name} اتلغت`,
            bodyEn: `${c.name} on ${req.body.date} won't run${req.body.reason ? `: ${req.body.reason}` : ""}. Sorry!`,
            bodyAr: `حصة ${c.name} يوم ${req.body.date} مش هتتعمل${req.body.reason ? `: ${req.body.reason}` : ""}. آسفين!`,
            data: { classId: c.id, date: req.body.date }, dedupeKey: `class.cancelled:${c.id}:${req.body.date}`,
          });
        }
        await audit(tx, req.auditCtx, { action: "class.date_cancelled", entityType: "gym_class", entityId: c.id, gymId, after: req.body });
        return users.length;
      });
      return { notified };
    },
  );

  // ---------------------------------------------------------- member side
  const myMember = async (memberId: string, userId: string) => {
    const m = await db.selectFrom("gym_members").select(["id", "gym_id", "home_branch_id"]).where("id", "=", memberId).where("user_id", "=", userId).where("status", "<>", "removed").executeTakeFirst();
    if (!m) throw notFound("Membership");
    return m;
  };
  const MyOccurrence = Occurrence.extend({ myBookingId: z.string().nullable(), myStatus: z.string().nullable(), waitlistPosition: z.number().nullable(), bookable: z.boolean() });

  app.get(
    "/me/gyms/:memberId/classes",
    {
      schema: {
        tags: ["my gyms"], summary: "My gym's classes for the coming days, with my bookings", params: z.object({ memberId: Uuid }),
        querystring: z.object({ days: z.coerce.number().int().min(1).max(14).default(7) }),
        response: { 200: z.object({ items: z.array(MyOccurrence) }), ...errorResponses },
      },
    },
    async (req) => {
      const m = await myMember(req.params.memberId, req.user.id);
      const t = today();
      const occ = await occurrences(m.gym_id, t, req.query.days);
      const mine = await db.selectFrom("gym_class_bookings").select(["id", "class_id", "class_date", "status", "waitlisted_at", "created_at"]).where("member_id", "=", m.id)
        .where("class_date", ">=", t).where("status", "<>", "cancelled").execute();
      const waits = mine.filter((b) => b.status === "waitlist");
      const positions = new Map<string, number>();
      for (const w of waits) {
        const ahead = await db.selectFrom("gym_class_bookings").select((eb) => eb.fn.countAll<string>().as("n")).where("class_id", "=", w.class_id).where("class_date", "=", w.class_date)
          .where("status", "=", "waitlist").where(sql<boolean>`coalesce(waitlisted_at, created_at) < ${w.waitlisted_at ?? w.created_at}`).executeTakeFirstOrThrow();
        positions.set(w.id, Number(ahead.n) + 1);
      }
      const nowMin = (() => { const d = new Date(new Date().toLocaleString("en-US", { timeZone: "Africa/Cairo" })); return d.getHours() * 60 + d.getMinutes(); })();
      return {
        items: occ.map((o) => {
          const b = mine.find((x) => x.class_id === o.id && x.class_date === o.date);
          const [h, mi] = o.startsAt.split(":").map(Number) as [number, number];
          const started = o.date === t && h * 60 + mi <= nowMin;
          return {
            ...o, myBookingId: b?.id ?? null, myStatus: b?.status ?? null, waitlistPosition: b ? positions.get(b.id) ?? null : null,
            bookable: !o.cancelled && !started && !b && o.date <= addDays(t, o.bookAheadDays),
          };
        }),
      };
    },
  );

  app.post(
    "/me/gyms/:memberId/classes/:classId/book",
    {
      schema: {
        tags: ["my gyms"], summary: "Book a class (or join its waitlist when full)", params: z.object({ memberId: Uuid, classId: Uuid }), body: z.object({ date: DateStr }),
        response: { 201: z.object({ bookingId: z.string(), status: z.string() }), ...errorResponses },
      },
      config: { rateLimit: { max: 30, timeWindow: "1 minute" } },
    },
    async (req, reply) => {
      const m = await myMember(req.params.memberId, req.user.id);
      const b = await db.transaction().execute((tx) => bookClass(tx, { gymId: m.gym_id, classId: req.params.classId, date: req.body.date, memberId: m.id, bookedBy: req.user.id, today: today(), staff: false }));
      return reply.code(201).send({ bookingId: b.id, status: b.status });
    },
  );

  app.post(
    "/me/class-bookings/:bookingId/cancel",
    { schema: { tags: ["my gyms"], summary: "Cancel my class booking", params: z.object({ bookingId: Uuid }), response: { 200: z.object({ id: z.string(), lateCancel: z.boolean() }), ...errorResponses } } },
    async (req) => {
      const b = await db.selectFrom("gym_class_bookings as b").innerJoin("gym_members as gm", "gm.id", "b.member_id").select(["b.id", "b.gym_id"])
        .where("b.id", "=", req.params.bookingId).where("gm.user_id", "=", req.user.id).executeTakeFirst();
      if (!b) throw notFound("Booking");
      return db.transaction().execute((tx) => cancelBooking(tx, b.id, b.gym_id));
    },
  );

  // ------------------------------------------------------------------ PT
  app.get(
    "/gyms/:gymId/pt/packages",
    { schema: { tags: ["gym PT"], params: GymParams, querystring: z.object({ all: z.coerce.boolean().default(false) }), response: { 200: z.object({ items: z.array(PtPackageOut) }), ...errorResponses } } },
    async (req) => {
      if (!req.authz.scopeIn("pt.sell", req.params.gymId) && !req.authz.scopeIn("pt.manage", req.params.gymId)) throw forbidden();
      let q = db.selectFrom("gym_pt_packages").selectAll().where("gym_id", "=", req.params.gymId);
      if (!req.query.all) q = q.where("status", "=", "active");
      return { items: (await q.orderBy("sessions").execute()).map(toPkg) };
    },
  );

  const PkgIn = z.object({
    nameEn: z.string().trim().min(2).max(80), nameAr: z.string().trim().min(2).max(80), sessions: z.number().int().min(1).max(200), price: Money,
    validDays: z.number().int().min(1).max(730),
    coachSharePct: z.number().min(0).max(100).multipleOf(0.01).default(0).describe("Percent of the price the coach earns, session by session"),
  });
  app.post(
    "/gyms/:gymId/pt/packages",
    { schema: { tags: ["gym PT"], params: GymParams, body: PkgIn, response: { 201: PtPackageOut, ...errorResponses } } },
    async (req, reply) => {
      req.authz.require("pt.manage", req.params.gymId);
      const b = req.body;
      const r = await db.insertInto("gym_pt_packages").values({ gym_id: req.params.gymId, name_en: b.nameEn, name_ar: b.nameAr, sessions: b.sessions, price: b.price, valid_days: b.validDays, coach_share_pct: b.coachSharePct })
        .returningAll().executeTakeFirstOrThrow();
      return reply.code(201).send(toPkg(r));
    },
  );
  app.patch(
    "/gyms/:gymId/pt/packages/:packageId",
    {
      schema: {
        tags: ["gym PT"], summary: "Change or archive a PT package (sold ones keep their terms)", params: z.object({ gymId: Uuid, packageId: Uuid }),
        body: patchOf(PkgIn).extend({ status: z.enum(["active", "archived"]).optional() }).strict(), response: { 200: PtPackageOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.require("pt.manage", req.params.gymId);
      const b = req.body;
      const r = await db.updateTable("gym_pt_packages").set({
        ...(b.nameEn !== undefined && { name_en: b.nameEn }), ...(b.nameAr !== undefined && { name_ar: b.nameAr }), ...(b.sessions !== undefined && { sessions: b.sessions }),
        ...(b.price !== undefined && { price: b.price }), ...(b.validDays !== undefined && { valid_days: b.validDays }), ...(b.coachSharePct !== undefined && { coach_share_pct: b.coachSharePct }), ...(b.status !== undefined && { status: b.status }),
      }).where("id", "=", req.params.packageId).where("gym_id", "=", req.params.gymId).returningAll().executeTakeFirst();
      if (!r) throw notFound("Package");
      return toPkg(r);
    },
  );

  app.get(
    "/gyms/:gymId/pt/coaches",
    { schema: { tags: ["gym PT"], summary: "Staff who can run PT sessions", params: GymParams, response: { 200: z.object({ items: z.array(z.object({ userId: z.string(), name: z.string(), role: z.string() })) }), ...errorResponses } } },
    async (req) => {
      if (!req.authz.scopeIn("pt.session", req.params.gymId) && !req.authz.scopeIn("pt.sell", req.params.gymId)) throw forbidden();
      const rows = await db.selectFrom("user_roles as ur").innerJoin("role_permissions as rp", "rp.role_code", "ur.role_code").leftJoin("profiles as p", "p.user_id", "ur.user_id")
        .select(["ur.user_id", "p.display_name", "ur.role_code"]).where("ur.gym_id", "=", req.params.gymId).where("rp.permission_code", "=", "pt.session")
        .orderBy(sql`ur.role_code = 'gym_coach'`, "desc").execute();
      const seen = new Set<string>();
      return { items: rows.filter((r) => !seen.has(r.user_id) && seen.add(r.user_id)).map((r) => ({ userId: r.user_id, name: r.display_name ?? "", role: r.role_code })) };
    },
  );

  const sessionBase = () =>
    db.selectFrom("gym_pt_sessions as s").innerJoin("gym_pt_subscriptions as sub", "sub.id", "s.subscription_id").innerJoin("gym_members as gm", "gm.id", "sub.member_id")
      .leftJoin("profiles as p", "p.user_id", "s.coach_user_id")
      .select(["s.id", "s.subscription_id", "s.coach_user_id", "p.display_name", "s.scheduled_at", "s.duration_min", "s.status", "s.note", "sub.member_id", "gm.full_name", "gm.phone"]);
  type SessionRow = Awaited<ReturnType<ReturnType<typeof sessionBase>["executeTakeFirstOrThrow"]>>;
  const toSession = (s: SessionRow) => ({
    id: s.id, subscriptionId: s.subscription_id, coachUserId: s.coach_user_id, coachName: s.display_name ?? null, scheduledAt: new Date(s.scheduled_at), durationMin: s.duration_min,
    status: s.status, note: s.note, memberId: s.member_id, memberName: s.full_name, memberPhone: s.phone,
  });

  const subBase = () =>
    db.selectFrom("gym_pt_subscriptions as sub").innerJoin("gym_members as gm", "gm.id", "sub.member_id").leftJoin("profiles as p", "p.user_id", "sub.coach_user_id")
      .selectAll("sub").select(["gm.full_name", "p.display_name"]);
  type SubRow = Awaited<ReturnType<ReturnType<typeof subBase>["executeTakeFirstOrThrow"]>>;
  const toSubs = async (rows: SubRow[]) => {
    const sessions = rows.length ? (await sessionBase().where("s.subscription_id", "in", rows.map((r) => r.id)).orderBy("s.scheduled_at", "desc").execute()).map(toSession) : [];
    return rows.map((r) => ({
      id: r.id, memberId: r.member_id, memberName: r.full_name, nameEn: r.name_en, nameAr: r.name_ar, coachUserId: r.coach_user_id, coachName: r.display_name ?? null,
      sessionsTotal: r.sessions_total, sessionsUsed: r.sessions_used, sessionsLeft: r.sessions_total - r.sessions_used, price: Number(r.price), amountPaid: Number(r.amount_paid),
      balance: round2(Number(r.price) - Number(r.amount_paid)), startsOn: r.starts_on, endsOn: r.ends_on, status: r.status,
      sessions: sessions.filter((s) => s.subscriptionId === r.id),
    }));
  };
  const loadSub = async (gymId: string, id: string) => {
    const r = await subBase().where("sub.id", "=", id).where("sub.gym_id", "=", gymId).executeTakeFirst();
    if (!r) throw notFound("PT subscription");
    return (await toSubs([r]))[0]!;
  };

  const MParams = z.object({ gymId: Uuid, memberId: Uuid });
  app.get(
    "/gyms/:gymId/members/:memberId/pt",
    { schema: { tags: ["gym PT"], summary: "A member's PT packages and sessions", params: MParams, response: { 200: z.object({ items: z.array(PtSubOut) }), ...errorResponses } } },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.read", gymId);
      return { items: await toSubs(await subBase().where("sub.gym_id", "=", gymId).where("sub.member_id", "=", memberId).orderBy("sub.created_at", "desc").limit(20).execute()) };
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/pt",
    {
      schema: {
        tags: ["gym PT"], summary: "Sell a PT package to a member, with a coach", params: MParams,
        body: z.object({
          packageId: Uuid, coachUserId: Uuid.nullable().default(null), amountPaid: Money, method: PayMethod.default("cash"), startsOn: DateStr.optional(),
          discount: Money.default(0), branchId: Uuid.nullable().default(null),
        }),
        response: { 201: PtSubOut.extend({ paymentId: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("pt.sell", gymId);
      const b = req.body;
      if (b.amountPaid > 0) req.authz.requireScope("payment.record", gymId);
      if (b.discount > 0) req.authz.requireScope("discount.give", gymId);
      if (b.coachUserId) {
        const ok = await db.selectFrom("user_roles as ur").innerJoin("role_permissions as rp", "rp.role_code", "ur.role_code").select("ur.user_id")
          .where("ur.user_id", "=", b.coachUserId).where("ur.gym_id", "=", gymId).where("rp.permission_code", "=", "pt.session").executeTakeFirst();
        if (!ok) throw badRequest("That person can't run PT sessions at this gym");
      }
      const t = today();
      const startsOn = b.startsOn ?? t;
      if (startsOn < addDays(t, -7) || startsOn > addDays(t, 60)) throw badRequest("Start date must be within a week back and 60 days ahead");
      const { id, paymentId } = await db.transaction().execute(async (tx) => {
        const m = await tx.selectFrom("gym_members").select(["id", "status", "home_branch_id"]).where("id", "=", memberId).where("gym_id", "=", gymId).executeTakeFirst();
        if (!m || m.status === "removed") throw notFound("Member");
        const p = await tx.selectFrom("gym_pt_packages").selectAll().where("id", "=", b.packageId).where("gym_id", "=", gymId).where("status", "=", "active").executeTakeFirst();
        if (!p) throw notFound("Package");
        const price = round2(Number(p.price) - b.discount);
        if (price < 0) throw conflict("The discount is more than the price");
        if (b.amountPaid > price) throw conflict("Payment is more than the price");
        const sub = await tx.insertInto("gym_pt_subscriptions").values({
          gym_id: gymId, branch_id: b.branchId ?? m.home_branch_id, member_id: m.id, package_id: p.id, name_en: p.name_en, name_ar: p.name_ar, coach_user_id: b.coachUserId,
          sessions_total: p.sessions, price, coach_share_pct: p.coach_share_pct, amount_paid: b.amountPaid, starts_on: startsOn, ends_on: addDays(startsOn, p.valid_days - 1), created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        let paymentId: string | null = null;
        if (b.amountPaid > 0) {
          paymentId = (await tx.insertInto("gym_payments").values({
            gym_id: gymId, branch_id: b.branchId ?? m.home_branch_id, member_id: m.id, pt_subscription_id: sub.id, amount: b.amountPaid, method: b.method, received_by: req.user.id, note: `PT: ${p.name_en}`,
          }).returning("id").executeTakeFirstOrThrow()).id;
        }
        await audit(tx, req.auditCtx, { action: "pt.sold", entityType: "gym_pt_subscription", entityId: sub.id, gymId, after: { packageId: p.id, price, amountPaid: b.amountPaid, coach: b.coachUserId } });
        return { id: sub.id, paymentId };
      });
      return reply.code(201).send({ ...(await loadSub(gymId, id)), paymentId });
    },
  );

  const SParams = z.object({ gymId: Uuid, subscriptionId: Uuid });
  app.post(
    "/gyms/:gymId/pt/subscriptions/:subscriptionId/payments",
    {
      schema: {
        tags: ["gym PT"], summary: "Record a payment on a PT package", params: SParams, body: z.object({ amount: Money.min(0.01), method: PayMethod }),
        response: { 200: PtSubOut.extend({ paymentId: z.string() }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, subscriptionId } = req.params;
      req.authz.requireScope("payment.record", gymId);
      const paymentId = await db.transaction().execute(async (tx) => {
        const s = await tx.selectFrom("gym_pt_subscriptions").selectAll().where("id", "=", subscriptionId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!s) throw notFound("PT subscription");
        if (s.status === "cancelled") throw conflict("This package is cancelled");
        const paid = round2(Number(s.amount_paid) + req.body.amount);
        if (paid > Number(s.price) + 0.001) throw conflict(`Only ${(Number(s.price) - Number(s.amount_paid)).toFixed(2)} is left to pay`);
        await tx.updateTable("gym_pt_subscriptions").set({ amount_paid: paid }).where("id", "=", s.id).execute();
        const p = await tx.insertInto("gym_payments").values({
          gym_id: gymId, branch_id: s.branch_id, member_id: s.member_id, pt_subscription_id: s.id, amount: req.body.amount, method: req.body.method, received_by: req.user.id, note: `PT: ${s.name_en}`,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "pt.payment", entityType: "gym_pt_subscription", entityId: s.id, gymId, after: req.body });
        return p.id;
      });
      return { ...(await loadSub(gymId, subscriptionId)), paymentId };
    },
  );

  app.post(
    "/gyms/:gymId/pt/subscriptions/:subscriptionId/cancel",
    {
      schema: { tags: ["gym PT"], params: SParams, body: z.object({ reason: z.string().trim().min(3).max(200) }), response: { 200: PtSubOut, ...errorResponses } },
    },
    async (req) => {
      const { gymId, subscriptionId } = req.params;
      req.authz.requireScope("pt.sell", gymId);
      await db.transaction().execute(async (tx) => {
        const s = await tx.updateTable("gym_pt_subscriptions").set({ status: "cancelled", cancel_reason: req.body.reason }).where("id", "=", subscriptionId).where("gym_id", "=", gymId)
          .where("status", "=", "active").returning("id").executeTakeFirst();
        if (!s) throw conflict("Only an active package can be cancelled");
        await tx.updateTable("gym_pt_sessions").set({ status: "cancelled" }).where("subscription_id", "=", s.id).where("status", "=", "scheduled").execute();
        await audit(tx, req.auditCtx, { action: "pt.cancelled", entityType: "gym_pt_subscription", entityId: s.id, gymId, after: req.body });
      });
      return loadSub(gymId, subscriptionId);
    },
  );

  /** Coaches can act on their own clients' sessions; the desk on anyone's. */
  const canRun = (req: { authz: { scopeIn: (p: string, g: string) => unknown }; user: { id: string } }, gymId: string, coachUserId: string | null) => {
    if (req.authz.scopeIn("pt.sell", gymId)) return;
    if (req.authz.scopeIn("pt.session", gymId) && coachUserId === req.user.id) return;
    throw forbidden("Only the package's coach or the desk can do this");
  };

  app.post(
    "/gyms/:gymId/pt/subscriptions/:subscriptionId/sessions",
    {
      schema: {
        tags: ["gym PT"], summary: "Schedule a PT session", params: SParams,
        body: z.object({ scheduledAt: z.coerce.date(), durationMin: z.number().int().min(15).max(240).default(60), coachUserId: Uuid.nullable().optional() }),
        response: { 201: PtSessionOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, subscriptionId } = req.params;
      const b = req.body;
      const id = await db.transaction().execute(async (tx) => {
        const s = await tx.selectFrom("gym_pt_subscriptions as sub").innerJoin("gym_members as gm", "gm.id", "sub.member_id").innerJoin("gyms as g", "g.id", "sub.gym_id")
          .select(["sub.id", "sub.status", "sub.coach_user_id", "sub.sessions_total", "sub.sessions_used", "sub.ends_on", "gm.user_id", "g.name as gym"])
          .where("sub.id", "=", subscriptionId).where("sub.gym_id", "=", gymId).forUpdate("sub").executeTakeFirst();
        if (!s) throw notFound("PT subscription");
        canRun(req, gymId, s.coach_user_id);
        if (s.status !== "active") throw conflict(`This package is ${s.status}`);
        if (b.scheduledAt.getTime() < Date.now() - 6 * 3_600_000) throw badRequest("That time has passed");
        const scheduled = await tx.selectFrom("gym_pt_sessions").select((eb) => eb.fn.countAll<string>().as("n")).where("subscription_id", "=", s.id).where("status", "=", "scheduled").executeTakeFirstOrThrow();
        if (s.sessions_used + Number(scheduled.n) >= s.sessions_total) throw conflict("All sessions in this package are used or booked");
        const r = await tx.insertInto("gym_pt_sessions").values({
          gym_id: gymId, subscription_id: s.id, coach_user_id: b.coachUserId === undefined ? s.coach_user_id : b.coachUserId, scheduled_at: b.scheduledAt, duration_min: b.durationMin, created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        if (s.user_id) {
          const when = new Intl.DateTimeFormat("ar-EG", { timeZone: "Africa/Cairo", weekday: "long", day: "numeric", month: "long", hour: "numeric", minute: "2-digit" }).format(b.scheduledAt);
          const whenEn = new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Cairo", weekday: "long", day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" }).format(b.scheduledAt);
          await notify(tx, s.user_id, {
            type: "pt.session_booked", titleEn: "Training session booked", titleAr: "اتحجزلك سيشن",
            bodyEn: `Your session at ${s.gym}: ${whenEn}.`, bodyAr: `السيشن بتاعتك في ${s.gym}: ${when}.`, data: { gymId, sessionId: r.id }, dedupeKey: `pt.session_booked:${r.id}`,
          });
        }
        return r.id;
      });
      return reply.code(201).send(toSession(await sessionBase().where("s.id", "=", id).executeTakeFirstOrThrow()));
    },
  );

  app.post(
    "/gyms/:gymId/pt/sessions/:sessionId/mark",
    {
      schema: {
        tags: ["gym PT"], summary: "Mark a session done, no-show (both use a session) or cancelled (gives it back)", params: z.object({ gymId: Uuid, sessionId: Uuid }),
        body: z.object({ status: z.enum(["done", "no_show", "cancelled"]), note: z.string().trim().max(500).default("") }),
        response: { 200: PtSessionOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, sessionId } = req.params;
      const b = req.body;
      await db.transaction().execute(async (tx) => {
        const s = await tx.selectFrom("gym_pt_sessions").selectAll().where("id", "=", sessionId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!s) throw notFound("Session");
        canRun(req, gymId, s.coach_user_id);
        if (s.status !== "scheduled") throw conflict("This session is already marked");
        if (b.status !== "cancelled" && new Date(s.scheduled_at).getTime() > Date.now() + 3_600_000) throw conflict("This session hasn't happened yet");
        await tx.updateTable("gym_pt_sessions").set({ status: b.status, note: b.note, marked_by: req.user.id, marked_at: new Date() }).where("id", "=", s.id).execute();
        if (b.status !== "cancelled") {
          const sub = await tx.updateTable("gym_pt_subscriptions").set((eb) => ({ sessions_used: eb("sessions_used", "+", 1) })).where("id", "=", s.subscription_id)
            .returning(["id", "sessions_used", "sessions_total", "member_id", "name_en", "name_ar"]).executeTakeFirstOrThrow();
          const left = sub.sessions_total - sub.sessions_used;
          if (left === 0) await tx.updateTable("gym_pt_subscriptions").set({ status: "finished" }).where("id", "=", sub.id).execute();
          const user = (await tx.selectFrom("gym_members").select("user_id").where("id", "=", sub.member_id).executeTakeFirstOrThrow()).user_id;
          if (user && left <= 1) {
            await notify(tx, user, {
              type: "pt.low", titleEn: left === 0 ? "Your PT package is finished" : "One PT session left", titleAr: left === 0 ? "باقة التدريب الشخصي خلصت" : "فاضلك سيشن واحدة",
              bodyEn: `${sub.name_en}: ${left === 0 ? "all sessions are used. Renew at the desk to keep going." : "one session left. Renew to keep your progress going."}`,
              bodyAr: `${sub.name_ar}: ${left === 0 ? "كل السيشنات خلصت. جدد من الريسيبشن عشان تكمل." : "فاضل سيشن واحدة. جدد عشان تكمل تقدمك."}`,
              data: { gymId, subscriptionId: sub.id }, dedupeKey: `pt.low:${sub.id}:${left}`,
            });
          }
        }
      });
      return toSession(await sessionBase().where("s.id", "=", sessionId).executeTakeFirstOrThrow());
    },
  );

  app.get(
    "/gyms/:gymId/pt/sessions",
    {
      schema: {
        tags: ["gym PT"], summary: "PT sessions by day (coaches see their own)", params: GymParams,
        querystring: z.object({ from: DateStr.optional(), days: z.coerce.number().int().min(1).max(31).default(1), mine: z.coerce.boolean().default(false) }),
        response: { 200: z.object({ items: z.array(PtSessionOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("pt.session", gymId);
      const from = req.query.from ?? today();
      let q = sessionBase().where("s.gym_id", "=", gymId)
        .where(sql<boolean>`(s.scheduled_at at time zone 'Africa/Cairo')::date between ${from}::date and ${addDays(from, req.query.days - 1)}::date`);
      if (req.query.mine || !req.authz.scopeIn("pt.sell", gymId)) q = q.where("s.coach_user_id", "=", req.user.id);
      return { items: (await q.orderBy("s.scheduled_at").execute()).map(toSession) };
    },
  );

  app.get(
    "/gyms/:gymId/pt/clients",
    {
      schema: {
        tags: ["gym PT"], summary: "Active PT clients (a coach sees their own)", params: GymParams,
        response: { 200: z.object({ items: z.array(PtSubOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("pt.session", gymId);
      let q = subBase().where("sub.gym_id", "=", gymId).where("sub.status", "=", "active");
      if (!req.authz.scopeIn("pt.sell", gymId)) q = q.where("sub.coach_user_id", "=", req.user.id);
      return { items: await toSubs(await q.orderBy("sub.ends_on").limit(200).execute()) };
    },
  );

  // -------------------------------------------------------------- report
  app.get(
    "/gyms/:gymId/classes-pt/report",
    {
      schema: {
        tags: ["gym classes", "gym PT"], summary: "A month of classes (fill and attendance) and PT (sessions and sales per coach)", params: GymParams,
        querystring: z.object({ month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/).optional() }),
        response: {
          200: z.object({
            month: z.string(),
            classes: z.array(z.object({ classId: z.string(), name: z.string(), weekday: z.number(), startsAt: z.string(), capacity: z.number(), runs: z.number(), booked: z.number(), attended: z.number(), noShows: z.number(), lateCancels: z.number(), fillRate: z.number().nullable() })),
            coaches: z.array(z.object({ userId: z.string().nullable(), name: z.string().nullable(), sessionsDone: z.number(), noShows: z.number(), activeClients: z.number(), sales: z.number() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      if (!req.authz.scopeIn("reports.read", gymId)?.all) throw forbidden();
      const month = req.query.month ?? today().slice(0, 7);
      const cls = await sql<{ id: string; name: string; weekday: number; starts_at: string; capacity: number; booked: string; attended: string; no_shows: string; late: string; runs: string }>`
        select c.id, c.name, c.weekday, c.starts_at::text, c.capacity,
               count(*) filter (where b.status in ('booked', 'attended', 'no_show')) as booked,
               count(*) filter (where b.status = 'attended') as attended,
               count(*) filter (where b.status = 'no_show') as no_shows,
               count(*) filter (where b.late_cancel) as late,
               count(distinct b.class_date) filter (where b.status in ('booked', 'attended', 'no_show')) as runs
          from gym_classes c
          left join gym_class_bookings b on b.class_id = c.id and to_char(b.class_date, 'YYYY-MM') = ${month}
         where c.gym_id = ${gymId}
         group by c.id
        having count(b.id) > 0 or bool_or(c.status = 'active')
         order by c.weekday, c.starts_at`.execute(db);
      const coaches = await sql<{ coach: string | null; name: string | null; done: string; no_show: string; clients: string; sales: string }>`
        with s as (
          select coalesce(ps.coach_user_id, sub.coach_user_id) as coach,
                 count(*) filter (where ps.status = 'done') as done, count(*) filter (where ps.status = 'no_show') as no_show
            from gym_pt_sessions ps join gym_pt_subscriptions sub on sub.id = ps.subscription_id
           where ps.gym_id = ${gymId} and to_char(ps.scheduled_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month}
           group by 1),
        c as (select coach_user_id as coach, count(*) filter (where status = 'active') as clients,
                     coalesce(sum(price) filter (where to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month}), 0) as sales
                from gym_pt_subscriptions where gym_id = ${gymId} group by 1)
        select coalesce(s.coach, c.coach) as coach, p.display_name as name, coalesce(s.done, 0) as done, coalesce(s.no_show, 0) as no_show,
               coalesce(c.clients, 0) as clients, coalesce(c.sales, 0) as sales
          from s full join c on coalesce(c.coach::text, '') = coalesce(s.coach::text, '')
          left join profiles p on p.user_id = coalesce(s.coach, c.coach)
         order by 3 desc`.execute(db);
      return {
        month,
        classes: cls.rows.map((c) => {
          const runs = Number(c.runs), booked = Number(c.booked);
          return {
            classId: c.id, name: c.name, weekday: c.weekday, startsAt: c.starts_at.slice(0, 5), capacity: c.capacity, runs, booked, attended: Number(c.attended),
            noShows: Number(c.no_shows), lateCancels: Number(c.late), fillRate: runs ? Math.round((booked / (runs * c.capacity)) * 100) / 100 : null,
          };
        }),
        coaches: coaches.rows.map((c) => ({ userId: c.coach, name: c.name, sessionsDone: Number(c.done), noShows: Number(c.no_show), activeClients: Number(c.clients), sales: Number(c.sales) })),
      };
    },
  );

  // ------------------------------------------------------- member's PT
  app.get(
    "/me/gyms/:memberId/pt",
    { schema: { tags: ["my gyms"], summary: "My personal training: packages and sessions", params: z.object({ memberId: Uuid }), response: { 200: z.object({ items: z.array(PtSubOut) }), ...errorResponses } } },
    async (req) => {
      const m = await myMember(req.params.memberId, req.user.id);
      return { items: await toSubs(await subBase().where("sub.member_id", "=", m.id).where("sub.status", "in", ["active", "finished"]).orderBy("sub.created_at", "desc").limit(5).execute()) };
    },
  );
};
