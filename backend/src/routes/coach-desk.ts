import { z } from "zod";
import { sql } from "kysely";
import type { FastifyRequest } from "fastify";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { CoachPaymentMethod } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { publish } from "../lib/events.js";
import { addDays, daysBetween, localDate } from "../services/memberships.js";
import { weekStartSaturday } from "../services/coaching.js";
import { ProgramIn, ProgramOut, loadProgram, writeProgramDays } from "./programs.js";
import { visibleExercises } from "./exercises.js";
import { habitAdherence } from "./coach-engagement.js";
import { nutritionAdherence } from "./coach-nutrition.js";
import { Uuid, errorResponses } from "./schemas.js";
import { baseUrl, coachReceiptPath } from "./gym-finance.js";

// The coach's daily command center: today's numbers and who needs attention,
// a client roster with compliance and paid-until dates, tags, private notes,
// payments taken outside the app, a personal program library, and one
// message to many clients.

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Month = z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/);
const METHODS = ["cash", "instapay", "wallet", "bank_transfer", "other"] as const satisfies readonly CoachPaymentMethod[];
const ClientParams = z.object({ clientId: Uuid });
const round2 = (n: number) => Math.round(n * 100) / 100;

/** Days without a workout before a client shows up as inactive. */
export const INACTIVE_DAYS = 5;
/** Days before a paid period ends when it shows up as ending soon. */
export const ENDING_SOON_DAYS = 7;

const REASONS = ["checkin_waiting", "expired", "ending_soon", "inactive", "no_program", "missed_checkin"] as const;
type Reason = (typeof REASONS)[number];

const RosterItem = z.object({
  linkId: z.string(), clientUserId: z.string(), name: z.string(), mode: z.string(), status: z.string(), startedAt: z.date().nullable(), tags: z.array(z.string()),
  lastWorkoutAt: z.date().nullable(), workouts7d: z.number(), plannedPerWeek: z.number().nullable(), compliancePct: z.number().nullable(),
  programTitleEn: z.string().nullable(), programTitleAr: z.string().nullable(),
  lastCheckinWeek: z.string().nullable(), checkinWaitingId: z.string().nullable(),
  weightKg: z.number().nullable(), weightChange30d: z.number().nullable(),
  paidUntil: z.string().nullable(), daysLeft: z.number().nullable(), unread: z.number(),
  mealPlanTitle: z.string().nullable(), nutritionPct: z.number().nullable(), habitsPct: z.number().nullable(), intakeDone: z.boolean(),
  reasons: z.array(z.enum(REASONS)),
});
type Roster = z.infer<typeof RosterItem>;

const NoteOut = z.object({ id: z.string(), body: z.string(), pinned: z.boolean(), createdAt: z.date(), updatedAt: z.date() });
const toNote = (n: { id: string; body: string; pinned: boolean; created_at: Date; updated_at: Date }) => ({ id: n.id, body: n.body, pinned: n.pinned, createdAt: n.created_at, updatedAt: n.updated_at });

const PaymentOut = z.object({
  id: z.string(), clientUserId: z.string(), clientName: z.string().nullable(), amount: z.number(), method: z.enum(METHODS), paidOn: z.string(), coversFrom: z.string(), coversTo: z.string(),
  note: z.string(), createdAt: z.date(), voided: z.boolean(), voidReason: z.string().nullable(), receiptNo: z.number().nullable(), receiptUrl: z.string().nullable(),
});
type PaymentRow = {
  id: string; client_user_id: string; amount: string; method: CoachPaymentMethod; paid_on: string; covers_from: string; covers_to: string; note: string; created_at: Date;
  voided_at: Date | null; void_reason: string | null; display_name?: string | null; receipt_no: number | null;
};
const toPaymentWith = (receiptUrl: (id: string) => string | null) => (p: PaymentRow) => ({
  id: p.id, clientUserId: p.client_user_id, clientName: p.display_name ?? null, amount: Number(p.amount), method: p.method, paidOn: p.paid_on, coversFrom: p.covers_from,
  coversTo: p.covers_to, note: p.note, createdAt: p.created_at, voided: p.voided_at !== null, voidReason: p.void_reason,
  receiptNo: p.receipt_no, receiptUrl: p.receipt_no === null ? null : receiptUrl(p.id),
});

const LibraryOut = ProgramOut.extend({ timesAssigned: z.number() });
const LibrarySummary = LibraryOut.omit({ days: true }).extend({ dayCount: z.number() });
type LibraryRow = {
  id: string; coach_user_id: string; title_en: string; title_ar: string; level: string | null; goal: string | null; days: unknown; times_assigned: number; updated_at: Date;
};
type ProgramDays = z.infer<typeof ProgramIn>["days"];

export const coachDeskRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string; publicApiUrl?: string | undefined }> = async (app, { db, qrSecret, publicApiUrl }) => {
  app.addHook("onRequest", app.authenticate);
  const payOut = (req: FastifyRequest) => toPaymentWith((id) => `${baseUrl(req, publicApiUrl)}${coachReceiptPath(qrSecret, id)}`);

  const coachOnly = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").select(["user_id", "status", "max_clients", "display_name"]).where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };

  /** The open link between this coach and client (active or paused). */
  const openLink = async (coachId: string, clientId: string, statuses: ("active" | "paused")[] = ["active", "paused"]) => {
    const l = await db
      .selectFrom("coach_clients")
      .select(["id", "status", "client_user_id"])
      .where("coach_user_id", "=", coachId)
      .where("client_user_id", "=", clientId)
      .where("status", "in", statuses)
      .executeTakeFirst();
    if (!l) throw notFound("Client");
    return l;
  };

  // ------------------------------------------------------------- roster
  /** Every open client with the numbers a coach scans each morning. */
  const roster = async (coachId: string): Promise<Roster[]> => {
    const today = localDate();
    const links = await db
      .selectFrom("coach_clients as l")
      .innerJoin("profiles as p", "p.user_id", "l.client_user_id")
      .innerJoin("users as u", "u.id", "l.client_user_id")
      .select(["l.id", "l.client_user_id", "l.mode", "l.status", "l.started_at", "l.tags"])
      .select(sql<string>`coalesce(nullif(p.display_name, ''), u.email, u.phone, '?')`.as("display_name"))
      .where("l.coach_user_id", "=", coachId)
      .where("l.status", "in", ["active", "paused"])
      .orderBy("p.display_name")
      .execute();
    if (links.length === 0) return [];
    const clientIds = links.map((l) => l.client_user_id);
    const linkIds = links.map((l) => l.id);
    const weekAgo = new Date(Date.now() - 7 * 86_400_000);

    const [workouts, programs, checkins, weights, paidApp, paidOff, unread, nutrition, intakes, habits] = await Promise.all([
      db
        .selectFrom("workout_sessions")
        .select(["user_id"])
        .select((eb) => [eb.fn.max("started_at").as("last"), eb.fn.countAll<string>().filterWhere("started_at", ">=", weekAgo).as("week")])
        .where("user_id", "in", clientIds)
        .groupBy("user_id")
        .execute(),
      db
        .selectFrom("workout_programs as w")
        .select(["w.owner_user_id", "w.title_en", "w.title_ar"])
        .select((eb) => eb.selectFrom("workout_days as d").select((e2) => e2.fn.countAll<string>().as("n")).whereRef("d.program_id", "=", "w.id").as("days"))
        .where("w.owner_user_id", "in", clientIds)
        .where("w.is_active", "=", true)
        .execute(),
      db
        .selectFrom("coach_checkins")
        .select(["id", "coach_client_id", "week_start", "coach_reply"])
        .where("coach_client_id", "in", linkIds)
        .where("week_start", ">=", addDays(today, -70))
        .orderBy("week_start", "desc")
        .execute(),
      sql<{ user_id: string; on: string; kg: string }>`
        SELECT user_id, measured_on::text AS on, weight_kg::text AS kg FROM measurements
         WHERE user_id IN (${sql.join(clientIds)}) AND weight_kg IS NOT NULL AND measured_on >= ${addDays(today, -120)}::date
        UNION ALL
        SELECT l.client_user_id, c.week_start::text, c.weight_kg::text FROM coach_checkins c JOIN coach_clients l ON l.id = c.coach_client_id
         WHERE c.coach_client_id IN (${sql.join(linkIds)}) AND c.weight_kg IS NOT NULL AND c.week_start >= ${addDays(today, -120)}::date
        ORDER BY 2 DESC`.execute(db),
      db
        .selectFrom("coach_subscriptions")
        .select(["coach_client_id"])
        .select((eb) => eb.fn.max("ends_on").as("until"))
        .where("coach_client_id", "in", linkIds)
        .where("status", "=", "active")
        .groupBy("coach_client_id")
        .execute(),
      db
        .selectFrom("coach_client_payments")
        .select(["client_user_id"])
        .select((eb) => eb.fn.max("covers_to").as("until"))
        .where("coach_user_id", "=", coachId)
        .where("client_user_id", "in", clientIds)
        .where("voided_at", "is", null)
        .groupBy("client_user_id")
        .execute(),
      db
        .selectFrom("conversations as c")
        .innerJoin("conversation_members as me", (j) => j.onRef("me.conversation_id", "=", "c.id").on("me.user_id", "=", coachId))
        .innerJoin("messages as m", "m.conversation_id", "c.id")
        .select(["c.coach_client_id"])
        .select((eb) => eb.fn.countAll<string>().as("n"))
        .where("c.coach_client_id", "in", linkIds)
        .where("m.sender_id", "<>", coachId)
        .whereRef("m.created_at", ">", "me.last_read_at")
        .groupBy("c.coach_client_id")
        .execute(),
      nutritionAdherence(db, coachId, clientIds),
      db
        .selectFrom("coach_intakes as i")
        .innerJoin("coach_clients as l", "l.id", "i.coach_client_id")
        .select("l.client_user_id")
        .where("l.coach_user_id", "=", coachId)
        .where("l.client_user_id", "in", clientIds)
        .execute(),
      habitAdherence(db, coachId, clientIds),
    ]);

    const lastWeek = addDays(weekStartSaturday(new Date(`${today}T12:00:00Z`)), -7);
    return links.map((l) => {
      const w = workouts.find((x) => x.user_id === l.client_user_id);
      const prog = programs.find((x) => x.owner_user_id === l.client_user_id);
      const planned = prog ? Math.min(Number(prog.days ?? 0), 7) : null;
      const week = Number(w?.week ?? 0);
      const mine = checkins.filter((c) => c.coach_client_id === l.id);
      const waiting = mine.find((c) => c.coach_reply === null) ?? null;
      const kgs = weights.rows.filter((x) => x.user_id === l.client_user_id);
      const latest = kgs[0] ?? null;
      const base = latest ? kgs.find((x) => daysBetween(x.on, latest.on) >= 28) ?? null : null;
      const untilApp = paidApp.find((x) => x.coach_client_id === l.id)?.until ?? null;
      const untilOff = paidOff.find((x) => x.client_user_id === l.client_user_id)?.until ?? null;
      const paidUntil = [untilApp, untilOff].filter((x): x is string => !!x).sort().at(-1) ?? null;
      const daysLeft = paidUntil ? daysBetween(today, paidUntil) : null;
      const last = w?.last ? new Date(w.last as unknown as string) : null;
      const startedDaysAgo = l.started_at ? (Date.now() - l.started_at.getTime()) / 86_400_000 : 0;

      const reasons: Reason[] = [];
      if (l.status === "active") {
        if (waiting) reasons.push("checkin_waiting");
        if (daysLeft !== null && daysLeft < 0) reasons.push("expired");
        else if (daysLeft !== null && daysLeft <= ENDING_SOON_DAYS) reasons.push("ending_soon");
        const idle = last ? (Date.now() - last.getTime()) / 86_400_000 : startedDaysAgo;
        if (idle >= INACTIVE_DAYS) reasons.push("inactive");
        if (!prog) reasons.push("no_program");
        if (startedDaysAgo >= 7 && l.started_at && l.started_at.toISOString().slice(0, 10) < lastWeek && !mine.some((c) => c.week_start >= lastWeek)) reasons.push("missed_checkin");
      }
      return {
        linkId: l.id, clientUserId: l.client_user_id, name: l.display_name, mode: l.mode, status: l.status, startedAt: l.started_at, tags: l.tags,
        lastWorkoutAt: last, workouts7d: week, plannedPerWeek: planned, compliancePct: planned ? Math.min(100, Math.round((week / planned) * 100)) : null,
        programTitleEn: prog?.title_en ?? null, programTitleAr: prog?.title_ar ?? null,
        lastCheckinWeek: mine[0]?.week_start ?? null, checkinWaitingId: waiting?.id ?? null,
        weightKg: latest ? Number(latest.kg) : null, weightChange30d: latest && base ? round2(Number(latest.kg) - Number(base.kg)) : null,
        paidUntil, daysLeft, unread: Number(unread.find((x) => x.coach_client_id === l.id)?.n ?? 0),
        mealPlanTitle: nutrition.get(l.client_user_id)?.title ?? null, nutritionPct: nutrition.get(l.client_user_id)?.pct ?? null,
        habitsPct: habits.get(l.client_user_id) ?? null,
        intakeDone: intakes.some((i) => i.client_user_id === l.client_user_id), reasons,
      };
    });
  };

  app.get(
    "/coach/roster",
    {
      schema: {
        tags: ["coach desk"],
        summary: "My clients with compliance, weight, check-ins, paid-until and what needs attention",
        querystring: z.object({
          filter: z.enum(["all", "attention", "ending", "inactive", "paused"]).default("all"),
          tag: z.string().trim().max(24).optional(),
          q: z.string().trim().max(60).optional(),
        }),
        response: { 200: z.object({ items: z.array(RosterItem), tags: z.array(z.string()) }), ...errorResponses },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const all = await roster(req.user.id);
      const { filter, tag, q } = req.query;
      const items = all.filter((r) => {
        if (filter === "attention" && r.reasons.length === 0) return false;
        if (filter === "ending" && !r.reasons.some((x) => x === "ending_soon" || x === "expired")) return false;
        if (filter === "inactive" && !r.reasons.includes("inactive")) return false;
        if (filter === "paused" && r.status !== "paused") return false;
        if (tag && !r.tags.includes(tag)) return false;
        if (q && !r.name.toLowerCase().includes(q.toLowerCase())) return false;
        return true;
      });
      return { items, tags: [...new Set(all.flatMap((r) => r.tags))].sort() };
    },
  );

  // ---------------------------------------------------------- dashboard
  app.get(
    "/coach/dashboard",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Today: the coach's numbers and the clients who need attention, most urgent first",
        response: {
          200: z.object({
            today: z.string(),
            activeClients: z.number(), pausedClients: z.number(), maxClients: z.number(), pendingRequests: z.number(), invitesWaiting: z.number(),
            checkinsToReply: z.number(), unreadMessages: z.number(), endingSoon: z.number(), expired: z.number(), inactive: z.number(),
            avgCompliancePct: z.number().nullable(), workoutsThisWeek: z.number(),
            month: z.string(), incomeApp: z.number(), incomeOffApp: z.number(), incomeTotal: z.number(),
            attention: z.array(RosterItem),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const coach = await coachOnly(req.user.id);
      const today = localDate();
      const month = today.slice(0, 7);
      const monthStart = `${month}-01`;
      const nextMonth = `${addDays(monthStart, 32).slice(0, 8)}01`;
      const [all, pending, app_, off] = await Promise.all([
        roster(req.user.id),
        db
          .selectFrom("coach_clients")
          .select(["source"])
          .select((eb) => eb.fn.countAll<string>().as("n"))
          .where("coach_user_id", "=", req.user.id)
          .where("status", "=", "pending")
          .groupBy("source")
          .execute(),
        db
          .selectFrom("ledger_entries")
          .select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("v"))
          .where("account_type", "=", "coach")
          .where("account_id", "=", req.user.id)
          .where("kind", "in", ["sale", "commission", "refund"])
          .where(sql<boolean>`(created_at AT TIME ZONE 'Africa/Cairo')::date >= ${monthStart}::date`)
          .where(sql<boolean>`(created_at AT TIME ZONE 'Africa/Cairo')::date < ${nextMonth}::date`)
          .executeTakeFirstOrThrow(),
        db
          .selectFrom("coach_client_payments")
          .select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("v"))
          .where("coach_user_id", "=", req.user.id)
          .where("voided_at", "is", null)
          .where("paid_on", ">=", monthStart)
          .where("paid_on", "<", nextMonth)
          .executeTakeFirstOrThrow(),
      ]);
      const active = all.filter((r) => r.status === "active");
      const withPlan = active.filter((r) => r.compliancePct !== null);
      const count = (reason: Reason) => active.filter((r) => r.reasons.includes(reason)).length;
      const rank = (r: Roster) => Math.min(...r.reasons.map((x) => REASONS.indexOf(x)));
      const incomeApp = round2(Number(app_.v));
      const incomeOffApp = round2(Number(off.v));
      return {
        today,
        activeClients: active.length,
        pausedClients: all.length - active.length,
        maxClients: coach.max_clients,
        pendingRequests: Number(pending.find((p) => p.source === "request")?.n ?? 0),
        invitesWaiting: pending.filter((p) => p.source !== "request").reduce((s, p) => s + Number(p.n), 0),
        checkinsToReply: count("checkin_waiting"),
        unreadMessages: all.reduce((s, r) => s + r.unread, 0),
        endingSoon: count("ending_soon"),
        expired: count("expired"),
        inactive: count("inactive"),
        avgCompliancePct: withPlan.length ? Math.round(withPlan.reduce((s, r) => s + r.compliancePct!, 0) / withPlan.length) : null,
        workoutsThisWeek: active.reduce((s, r) => s + r.workouts7d, 0),
        month, incomeApp, incomeOffApp, incomeTotal: round2(incomeApp + incomeOffApp),
        attention: active.filter((r) => r.reasons.length > 0).sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name)).slice(0, 30),
      };
    },
  );

  // --------------------------------------------------------------- tags
  app.put(
    "/coach/clients/:clientId/tags",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Set a client's tags",
        params: ClientParams,
        body: z.object({ tags: z.array(z.string().trim().min(1).max(24)).max(10) }),
        response: { 200: z.object({ tags: z.array(z.string()) }), ...errorResponses },
      },
    },
    async (req) => {
      const l = await openLink(req.user.id, req.params.clientId);
      const tags = [...new Set(req.body.tags)];
      await db.updateTable("coach_clients").set({ tags }).where("id", "=", l.id).execute();
      return { tags };
    },
  );

  // -------------------------------------------------------------- notes
  app.get(
    "/coach/clients/:clientId/notes",
    { schema: { tags: ["coach desk"], summary: "My private notes on a client (pinned first)", params: ClientParams, response: { 200: z.object({ items: z.array(NoteOut) }), ...errorResponses } } },
    async (req) => {
      await openLink(req.user.id, req.params.clientId);
      const rows = await db
        .selectFrom("coach_client_notes")
        .selectAll()
        .where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "=", req.params.clientId)
        .orderBy("pinned", "desc")
        .orderBy("created_at", "desc")
        .limit(200)
        .execute();
      return { items: rows.map(toNote) };
    },
  );

  app.post(
    "/coach/clients/:clientId/notes",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Add a private note (only you see it)",
        params: ClientParams,
        body: z.object({ body: z.string().trim().min(1).max(4000), pinned: z.boolean().default(false) }),
        response: { 201: NoteOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      await openLink(req.user.id, req.params.clientId);
      const row = await db
        .insertInto("coach_client_notes")
        .values({ coach_user_id: req.user.id, client_user_id: req.params.clientId, body: req.body.body, pinned: req.body.pinned })
        .returningAll()
        .executeTakeFirstOrThrow();
      return reply.code(201).send(toNote(row));
    },
  );

  app.patch(
    "/coach/notes/:id",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Edit or pin a note",
        params: z.object({ id: Uuid }),
        body: z.object({ body: z.string().trim().min(1).max(4000).optional(), pinned: z.boolean().optional() }),
        response: { 200: NoteOut, ...errorResponses },
      },
    },
    async (req) => {
      const set = { ...(req.body.body !== undefined && { body: req.body.body }), ...(req.body.pinned !== undefined && { pinned: req.body.pinned }) };
      if (Object.keys(set).length === 0) throw badRequest("Nothing to change");
      const row = await db.updateTable("coach_client_notes").set(set).where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).returningAll().executeTakeFirst();
      if (!row) throw notFound("Note");
      return toNote(row);
    },
  );

  app.delete(
    "/coach/notes/:id",
    { schema: { tags: ["coach desk"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const r = await db.deleteFrom("coach_client_notes").where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).executeTakeFirst();
      if (Number(r.numDeletedRows) === 0) throw notFound("Note");
      return reply.code(204).send(null);
    },
  );

  // ----------------------------------------------- payments outside the app
  app.get(
    "/coach/clients/:clientId/payments",
    { schema: { tags: ["coach desk"], summary: "Payments you recorded for a client", params: ClientParams, response: { 200: z.object({ items: z.array(PaymentOut) }), ...errorResponses } } },
    async (req) => {
      await openLink(req.user.id, req.params.clientId);
      const rows = await db
        .selectFrom("coach_client_payments")
        .selectAll()
        .where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "=", req.params.clientId)
        .orderBy("paid_on", "desc")
        .orderBy("created_at", "desc")
        .limit(100)
        .execute();
      return { items: rows.map(payOut(req)) };
    },
  );

  app.post(
    "/coach/clients/:clientId/payments",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Record a payment taken outside the app (cash, InstaPay, wallet...)",
        description: "Without coversFrom, the period starts the day after the client's current paid period ends (or today). Give either coversTo or days.",
        params: ClientParams,
        body: z
          .object({
            amount: z.number().positive().max(1_000_000).multipleOf(0.01),
            method: z.enum(METHODS),
            paidOn: DateStr.optional(),
            coversFrom: DateStr.optional(),
            coversTo: DateStr.optional(),
            days: z.number().int().min(1).max(366).optional(),
            note: z.string().trim().max(300).default(""),
          })
          .refine((b) => !!b.coversTo !== !!b.days, { message: "Give exactly one of coversTo or days" }),
        response: { 201: PaymentOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      await openLink(req.user.id, req.params.clientId);
      const today = localDate();
      const b = req.body;
      if (b.paidOn && b.paidOn > today) throw badRequest("paidOn can't be in the future");
      let from = b.coversFrom;
      if (!from) {
        const cur = (await roster(req.user.id)).find((r) => r.clientUserId === req.params.clientId)?.paidUntil ?? null;
        from = cur && cur >= today ? addDays(cur, 1) : today;
      }
      const to = b.coversTo ?? addDays(from, b.days! - 1);
      if (to < from) throw badRequest("coversTo must be on or after coversFrom");
      const row = await db.transaction().execute(async (tx) => {
        const no = await tx.updateTable("coach_profiles").set((eb) => ({ last_receipt_no: eb("last_receipt_no", "+", 1) })).where("user_id", "=", req.user.id).returning("last_receipt_no").executeTakeFirstOrThrow();
        const r = await tx
          .insertInto("coach_client_payments")
          .values({
            coach_user_id: req.user.id, client_user_id: req.params.clientId, amount: b.amount, method: b.method, paid_on: b.paidOn ?? today, covers_from: from, covers_to: to, note: b.note,
            receipt_no: no.last_receipt_no,
          })
          .returningAll()
          .executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "coach.payment_recorded", entityType: "coach_client_payment", entityId: r.id, after: { amount: b.amount, method: b.method, from, to } });
        return r;
      });
      return reply.code(201).send(payOut(req)(row));
    },
  );

  app.post(
    "/coach/payments/:id/void",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Cancel a payment you recorded by mistake (it stays in the history)",
        params: z.object({ id: Uuid }),
        body: z.object({ reason: z.string().trim().min(2).max(200) }),
        response: { 200: PaymentOut, ...errorResponses },
      },
    },
    async (req) => {
      const row = await db.transaction().execute(async (tx) => {
        const p = await tx.selectFrom("coach_client_payments").selectAll().where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).forUpdate().executeTakeFirst();
        if (!p) throw notFound("Payment");
        if (p.voided_at) throw conflict("Already cancelled");
        const r = await tx.updateTable("coach_client_payments").set({ voided_at: new Date(), void_reason: req.body.reason }).where("id", "=", p.id).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "coach.payment_voided", entityType: "coach_client_payment", entityId: p.id, after: { reason: req.body.reason } });
        return r;
      });
      return payOut(req)(row);
    },
  );

  app.get(
    "/coach/income",
    {
      schema: {
        tags: ["coach desk"],
        summary: "A month's income: app sales (after the GymMate fee) and payments outside the app",
        querystring: z.object({ month: Month.optional() }),
        response: {
          200: z.object({
            month: z.string(), app: z.number(), offApp: z.number(), total: z.number(),
            byMethod: z.object({ cash: z.number(), instapay: z.number(), wallet: z.number(), bank_transfer: z.number(), other: z.number() }),
            payments: z.array(PaymentOut),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const month = req.query.month ?? localDate().slice(0, 7);
      const start = `${month}-01`;
      const end = `${addDays(start, 32).slice(0, 8)}01`;
      const [payments, ledger] = await Promise.all([
        db
          .selectFrom("coach_client_payments as p")
          .leftJoin("profiles as pr", "pr.user_id", "p.client_user_id")
          .selectAll("p")
          .select("pr.display_name")
          .where("p.coach_user_id", "=", req.user.id)
          .where("p.paid_on", ">=", start)
          .where("p.paid_on", "<", end)
          .orderBy("p.paid_on", "desc")
          .orderBy("p.created_at", "desc")
          .execute(),
        db
          .selectFrom("ledger_entries")
          .select((eb) => eb.fn.coalesce(eb.fn.sum<string>("amount"), eb.lit(0)).as("v"))
          .where("account_type", "=", "coach")
          .where("account_id", "=", req.user.id)
          .where("kind", "in", ["sale", "commission", "refund"])
          .where(sql<boolean>`(created_at AT TIME ZONE 'Africa/Cairo')::date >= ${start}::date`)
          .where(sql<boolean>`(created_at AT TIME ZONE 'Africa/Cairo')::date < ${end}::date`)
          .executeTakeFirstOrThrow(),
      ]);
      const byMethod = { cash: 0, instapay: 0, wallet: 0, bank_transfer: 0, other: 0 };
      for (const p of payments) if (!p.voided_at) byMethod[p.method] = round2(byMethod[p.method] + Number(p.amount));
      const offApp = round2(Object.values(byMethod).reduce((s, v) => s + v, 0));
      const appIncome = round2(Number(ledger.v));
      return { month, app: appIncome, offApp, total: round2(appIncome + offApp), byMethod, payments: payments.map(payOut(req)) };
    },
  );

  // ------------------------------------------------------- program library
  const resolveLibrary = async (row: LibraryRow) => {
    const days = row.days as ProgramDays;
    const ids = [...new Set(days.flatMap((d) => d.exercises.map((e) => e.exerciseId)))];
    const ex = ids.length
      ? await db.selectFrom("exercises").select(["id", "slug", "name_en", "name_ar", "tracked_movement"]).where("id", "in", ids).execute()
      : [];
    return {
      id: row.id, source: "library", titleEn: row.title_en, titleAr: row.title_ar, level: row.level, goal: row.goal, isActive: false, version: 1,
      createdBy: row.coach_user_id, updatedAt: row.updated_at, timesAssigned: row.times_assigned,
      days: days.map((d, i) => ({
        id: `${row.id}:${i}`, index: i, titleEn: d.titleEn, titleAr: d.titleAr,
        exercises: d.exercises.flatMap((e) => {
          const x = ex.find((y) => y.id === e.exerciseId);
          return x
            ? [{
                exerciseId: x.id, slug: x.slug, nameEn: x.name_en, nameAr: x.name_ar, trackedMovement: x.tracked_movement, sets: e.sets, repsMin: e.repsMin,
                repsMax: e.repsMax, weightKg: e.weightKg ?? null, restSeconds: e.restSeconds ?? null, notes: e.notes ?? "",
              }]
            : [];
        }),
      })),
    };
  };

  const checkExercises = async (userId: string, days: ProgramDays) => {
    const ids = [...new Set(days.flatMap((d) => d.exercises.map((e) => e.exerciseId)))];
    const found = await visibleExercises(db, userId).select("id").where("id", "in", ids).execute();
    if (found.length !== ids.length) throw badRequest("Unknown exercise in program");
  };

  const myLibrary = async (userId: string, id: string) => {
    const row = await db.selectFrom("coach_library_programs").selectAll().where("id", "=", id).where("coach_user_id", "=", userId).executeTakeFirst();
    if (!row) throw notFound("Library program");
    return row;
  };

  app.get(
    "/coach/library",
    { schema: { tags: ["coach desk"], summary: "My program library", response: { 200: z.object({ items: z.array(LibrarySummary) }), ...errorResponses } } },
    async (req) => {
      await coachOnly(req.user.id);
      const rows = await db.selectFrom("coach_library_programs").selectAll().where("coach_user_id", "=", req.user.id).orderBy("updated_at", "desc").limit(200).execute();
      return {
        items: rows.map((r) => ({
          id: r.id, source: "library", titleEn: r.title_en, titleAr: r.title_ar, level: r.level, goal: r.goal, isActive: false, version: 1, createdBy: r.coach_user_id,
          updatedAt: r.updated_at, timesAssigned: r.times_assigned, dayCount: (r.days as unknown[]).length,
        })),
      };
    },
  );

  app.get(
    "/coach/library/:id",
    { schema: { tags: ["coach desk"], params: z.object({ id: Uuid }), response: { 200: LibraryOut, ...errorResponses } } },
    async (req) => resolveLibrary(await myLibrary(req.user.id, req.params.id)),
  );

  app.post(
    "/coach/library",
    { schema: { tags: ["coach desk"], summary: "Save a program to my library", body: ProgramIn, response: { 201: LibraryOut, ...errorResponses } } },
    async (req, reply) => {
      await coachOnly(req.user.id);
      await checkExercises(req.user.id, req.body.days);
      const n = await db.selectFrom("coach_library_programs").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_user_id", "=", req.user.id).executeTakeFirstOrThrow();
      if (Number(n.n) >= 200) throw conflict("Up to 200 programs in your library");
      const b = req.body;
      const row = await db
        .insertInto("coach_library_programs")
        .values({ coach_user_id: req.user.id, title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, days: JSON.stringify(b.days) })
        .returningAll()
        .executeTakeFirstOrThrow();
      return reply.code(201).send(await resolveLibrary(row));
    },
  );

  app.put(
    "/coach/library/:id",
    { schema: { tags: ["coach desk"], params: z.object({ id: Uuid }), body: ProgramIn, response: { 200: LibraryOut, ...errorResponses } } },
    async (req) => {
      await myLibrary(req.user.id, req.params.id);
      await checkExercises(req.user.id, req.body.days);
      const b = req.body;
      const row = await db
        .updateTable("coach_library_programs")
        .set({ title_en: b.titleEn, title_ar: b.titleAr, level: b.level, goal: b.goal, days: JSON.stringify(b.days) })
        .where("id", "=", req.params.id)
        .returningAll()
        .executeTakeFirstOrThrow();
      return resolveLibrary(row);
    },
  );

  app.delete(
    "/coach/library/:id",
    { schema: { tags: ["coach desk"], params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      await myLibrary(req.user.id, req.params.id);
      await db.deleteFrom("coach_library_programs").where("id", "=", req.params.id).execute();
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/coach/clients/:clientId/programs/:programId/save-to-library",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Copy a program you made for a client into your library",
        params: z.object({ clientId: Uuid, programId: Uuid }),
        response: { 201: LibraryOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      await openLink(req.user.id, req.params.clientId);
      const p = await loadProgram(db, req.params.programId);
      if (!p || p.ownerUserId !== req.params.clientId || p.source !== "coach" || p.createdBy !== req.user.id) throw notFound("Program");
      const days: ProgramDays = p.days.map((d) => ({
        titleEn: d.titleEn, titleAr: d.titleAr,
        exercises: d.exercises.map((e) => ({ exerciseId: e.exerciseId, sets: e.sets, repsMin: e.repsMin, repsMax: e.repsMax, weightKg: e.weightKg, restSeconds: e.restSeconds, notes: e.notes })),
      }));
      const row = await db
        .insertInto("coach_library_programs")
        .values({ coach_user_id: req.user.id, title_en: p.titleEn, title_ar: p.titleAr, level: p.level as "beginner" | null, goal: p.goal as "lose_fat" | null, days: JSON.stringify(days) })
        .returningAll()
        .executeTakeFirstOrThrow();
      return reply.code(201).send(await resolveLibrary(row));
    },
  );

  app.post(
    "/coach/library/:id/assign",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Give a library program to one or more active clients (it becomes each one's current plan)",
        params: z.object({ id: Uuid }),
        body: z.object({ clientIds: z.array(Uuid).min(1).max(100) }),
        response: { 200: z.object({ assigned: z.array(z.object({ clientUserId: z.string(), programId: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const lib = await myLibrary(req.user.id, req.params.id);
      const clientIds = [...new Set(req.body.clientIds)];
      const links = await db
        .selectFrom("coach_clients")
        .select(["id", "client_user_id"])
        .where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "in", clientIds)
        .where("status", "=", "active")
        .execute();
      if (links.length !== clientIds.length) throw badRequest("Every client must be one of your active clients");
      const days = lib.days as ProgramDays;
      const assigned = await db.transaction().execute(async (tx) => {
        const out: { clientUserId: string; programId: string }[] = [];
        for (const l of links) {
          await tx.updateTable("workout_programs").set({ is_active: false }).where("owner_user_id", "=", l.client_user_id).where("is_active", "=", true).execute();
          const p = await tx
            .insertInto("workout_programs")
            .values({
              owner_user_id: l.client_user_id, created_by: req.user.id, source: "coach", coach_client_id: l.id, template_id: null,
              title_en: lib.title_en, title_ar: lib.title_ar, level: lib.level, goal: lib.goal, is_active: true,
            })
            .returning("id")
            .executeTakeFirstOrThrow();
          await writeProgramDays(tx, db, p.id, req.user.id, days);
          await publish(tx, { type: "program.assigned", userIds: [l.client_user_id], programId: p.id });
          out.push({ clientUserId: l.client_user_id, programId: p.id });
        }
        await tx.updateTable("coach_library_programs").set((eb) => ({ times_assigned: eb("times_assigned", "+", links.length) })).where("id", "=", lib.id).execute();
        await audit(tx, req.auditCtx, { action: "coach.library_assigned", entityType: "coach_library_program", entityId: lib.id, after: { clients: out.length } });
        return out;
      });
      return { assigned };
    },
  );

  // ------------------------------------------------ one message, many clients
  app.post(
    "/coach/broadcast",
    {
      schema: {
        tags: ["coach desk"],
        summary: "Send one message to many active clients (each gets it in their own chat with you)",
        description: "Without clientIds, it goes to every active client, or to those with `tag`.",
        body: z.object({ body: z.string().trim().min(1).max(4000), clientIds: z.array(Uuid).min(1).max(1000).optional(), tag: z.string().trim().max(24).optional() }),
        response: { 200: z.object({ sent: z.number() }), ...errorResponses },
      },
      config: { rateLimit: { max: 10, timeWindow: "1 minute" } },
    },
    async (req) => {
      const coach = await coachOnly(req.user.id);
      let q = db
        .selectFrom("coach_clients as l")
        .innerJoin("conversations as c", "c.coach_client_id", "l.id")
        .innerJoin("conversation_members as m", (j) => j.onRef("m.conversation_id", "=", "c.id").on("m.user_id", "=", req.user.id))
        .select(["c.id as conversation_id", "l.client_user_id"])
        .where("l.coach_user_id", "=", req.user.id)
        .where("l.status", "=", "active")
        .where("m.can_write", "=", true);
      if (req.body.clientIds) q = q.where("l.client_user_id", "in", req.body.clientIds);
      if (req.body.tag) q = q.where(sql<boolean>`${req.body.tag} = any(l.tags)`);
      const targets = await q.execute();
      if (targets.length === 0) throw badRequest("No active clients to send to");
      const now = new Date();
      const text = req.body.body.length > 140 ? `${req.body.body.slice(0, 139)}…` : req.body.body;
      const name = coach.display_name;
      await db.transaction().execute(async (tx) => {
        await tx
          .insertInto("messages")
          .values(targets.map((t) => ({ conversation_id: t.conversation_id, sender_id: req.user.id, client_id: crypto.randomUUID(), body: req.body.body })))
          .execute();
        await tx
          .updateTable("conversation_members")
          .set({ last_read_at: now })
          .where("user_id", "=", req.user.id)
          .where("conversation_id", "in", targets.map((t) => t.conversation_id))
          .execute();
        await tx
          .insertInto("notifications")
          .values(targets.map((t) => ({
            user_id: t.client_user_id, type: "chat.message", title_en: name, title_ar: name, body_en: text, body_ar: text,
            data: JSON.stringify({ conversationId: t.conversation_id }), dedupe_key: `chat:${t.conversation_id}:${Math.floor(now.getTime() / 600_000)}`, read_at: now,
          })))
          .onConflict((oc) => oc.columns(["user_id", "dedupe_key"]).where("dedupe_key", "is not", null).doNothing())
          .execute();
        await audit(tx, req.auditCtx, { action: "coach.broadcast", entityType: "coach_profile", entityId: req.user.id, after: { recipients: targets.length } });
      });
      return { sent: targets.length };
    },
  );
};
