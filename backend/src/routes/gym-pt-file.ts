import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { FastifyRequest } from "fastify";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { Uuid, errorResponses } from "./schemas.js";

// The digital PT client file (instead of the paper file at the desk): who the
// member is, their goals and injuries, assessments over time, every package,
// session and payment, and what their coach earns. Managers open any file;
// a coach opens the files of members they train.

const round2 = (n: number) => Math.round(n * 100) / 100;
const num = (v: string | null) => (v === null ? null : Number(v));
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const MParams = z.object({ gymId: Uuid, memberId: Uuid });

const Measures = {
  weightKg: z.number().min(20).max(400).nullable(), bodyFatPct: z.number().min(2).max(75).nullable(), muscleKg: z.number().min(5).max(200).nullable(),
  waistCm: z.number().min(30).max(250).nullable(), chestCm: z.number().min(30).max(250).nullable(), hipsCm: z.number().min(30).max(250).nullable(),
  armCm: z.number().min(10).max(100).nullable(), thighCm: z.number().min(20).max(150).nullable(), restingHr: z.number().int().min(30).max(220).nullable(),
};
const AssessmentIn = z.object({
  kind: z.enum(["initial", "check"]).default("check"), takenOn: DateStr.optional(),
  weightKg: Measures.weightKg.optional(), bodyFatPct: Measures.bodyFatPct.optional(), muscleKg: Measures.muscleKg.optional(), waistCm: Measures.waistCm.optional(),
  chestCm: Measures.chestCm.optional(), hipsCm: Measures.hipsCm.optional(), armCm: Measures.armCm.optional(), thighCm: Measures.thighCm.optional(), restingHr: Measures.restingHr.optional(),
  goals: z.string().trim().max(500).default(""), injuries: z.string().trim().max(500).default(""), notes: z.string().trim().max(1000).default(""),
});
const AssessmentOut = z.object({
  id: z.string(), kind: z.string(), takenOn: z.string(), coachName: z.string().nullable(), ...Measures,
  goals: z.string(), injuries: z.string(), notes: z.string(), createdAt: z.date(),
});
type AssessmentRow = {
  id: string; kind: string; taken_on: string; display_name: string | null; weight_kg: string | null; body_fat_pct: string | null; muscle_kg: string | null; waist_cm: string | null;
  chest_cm: string | null; hips_cm: string | null; arm_cm: string | null; thigh_cm: string | null; resting_hr: number | null; goals: string; injuries: string; notes: string; created_at: Date;
};
const toAssessment = (a: AssessmentRow) => ({
  id: a.id, kind: a.kind, takenOn: a.taken_on, coachName: a.display_name, weightKg: num(a.weight_kg), bodyFatPct: num(a.body_fat_pct), muscleKg: num(a.muscle_kg),
  waistCm: num(a.waist_cm), chestCm: num(a.chest_cm), hipsCm: num(a.hips_cm), armCm: num(a.arm_cm), thighCm: num(a.thigh_cm), restingHr: a.resting_hr,
  goals: a.goals, injuries: a.injuries, notes: a.notes, createdAt: a.created_at,
});

const SessionOut = z.object({ id: z.string(), scheduledAt: z.date(), status: z.string(), note: z.string(), coachName: z.string().nullable() });
const PackageOut = z.object({
  id: z.string(), nameEn: z.string(), nameAr: z.string(), coachUserId: z.string().nullable(), coachName: z.string().nullable(), status: z.string(),
  sessionsTotal: z.number(), sessionsUsed: z.number(), sessionsLeft: z.number(), startsOn: z.string(), endsOn: z.string(),
  price: z.number().nullable(), amountPaid: z.number().nullable(), balance: z.number().nullable(), coachEarned: z.number().nullable(),
  sessions: z.array(SessionOut),
});
const FileOut = z.object({
  member: z.object({
    id: z.string(), name: z.string(), phone: z.string().nullable(), gender: z.string().nullable(), birthDate: z.string().nullable(), memberSince: z.date(),
    usesApp: z.boolean(), appWorkouts30d: z.number().nullable(),
  }),
  goals: z.string(), injuries: z.string(),
  initial: AssessmentOut.nullable(), latest: AssessmentOut.nullable(),
  change: z.object({ weightKg: z.number().nullable(), bodyFatPct: z.number().nullable(), muscleKg: z.number().nullable(), waistCm: z.number().nullable() }).nullable(),
  assessments: z.array(AssessmentOut),
  packages: z.array(PackageOut),
  renewal: z.object({ endsOn: z.string(), sessionsLeft: z.number(), due: z.boolean() }).nullable(),
  payments: z.array(z.object({ id: z.string(), amount: z.number(), method: z.string(), receiptNo: z.number(), createdAt: z.date() })).nullable(),
  canEdit: z.boolean(), seesMoney: z.boolean(),
});

const ClientOut = z.object({
  memberId: z.string(), name: z.string(), phone: z.string().nullable(), packageName: z.string(), sessionsLeft: z.number(), endsOn: z.string(),
  nextSession: z.date().nullable(), lastSession: z.date().nullable(), lastAssessment: z.string().nullable(), needs: z.array(z.enum(["assessment", "renewal", "no_upcoming"])),
});

export const gymPtFileRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  /** Who may open this member's file: managers with pt.files, or a coach who trains them. */
  const fileAccess = async (req: FastifyRequest, gymId: string, memberId: string) => {
    const member = await db.selectFrom("gym_members").selectAll().where("id", "=", memberId).where("gym_id", "=", gymId).where("status", "<>", "removed").executeTakeFirst();
    if (req.authz.scopeIn("pt.files", gymId)) {
      if (!member) throw notFound("Member");
      return { member, manager: true };
    }
    if (!req.authz.scopeIn("pt.session", gymId)) throw forbidden();
    const trains = member && await db.selectFrom("gym_pt_subscriptions").select("id").where("gym_id", "=", gymId).where("member_id", "=", memberId)
      .where("coach_user_id", "=", req.user.id).executeTakeFirst();
    if (!member || !trains) throw forbidden("You can open the files of members you train");
    return { member, manager: false };
  };

  const assessmentsOf = (memberId: string) =>
    db.selectFrom("gym_pt_assessments as a").leftJoin("profiles as p", "p.user_id", "a.coach_user_id")
      .select(["a.id", "a.kind", "a.taken_on", "p.display_name", "a.weight_kg", "a.body_fat_pct", "a.muscle_kg", "a.waist_cm", "a.chest_cm", "a.hips_cm", "a.arm_cm", "a.thigh_cm",
        "a.resting_hr", "a.goals", "a.injuries", "a.notes", "a.created_at"])
      .where("a.member_id", "=", memberId).orderBy("a.taken_on", "desc").orderBy("a.created_at", "desc").limit(100).execute();

  // ---------------------------------------------------------------- the file
  app.get(
    "/gyms/:gymId/members/:memberId/pt-file",
    { schema: { tags: ["gym PT"], summary: "A member's training file: goals, assessments, packages, sessions, payments and renewal", params: MParams, response: { 200: FileOut, ...errorResponses } } },
    async (req) => {
      const { gymId, memberId } = req.params;
      const { member, manager } = await fileAccess(req, gymId, memberId);
      const seesMoney = manager || Boolean(req.authz.scopeIn("pt.sell", gymId));
      const assessments = (await assessmentsOf(memberId)).map(toAssessment);
      const initial = [...assessments].reverse().find((a) => a.kind === "initial") ?? assessments.at(-1) ?? null;
      const latest = assessments[0] ?? null;
      const diff = (k: "weightKg" | "bodyFatPct" | "muscleKg" | "waistCm") =>
        initial && latest && initial.id !== latest.id && initial[k] !== null && latest[k] !== null ? round2(latest[k]! - initial[k]!) : null;

      const subs = await db.selectFrom("gym_pt_subscriptions as sub").leftJoin("profiles as p", "p.user_id", "sub.coach_user_id")
        .selectAll("sub").select("p.display_name").where("sub.gym_id", "=", gymId).where("sub.member_id", "=", memberId).orderBy("sub.created_at", "desc").limit(50).execute();
      const sessions = subs.length
        ? await db.selectFrom("gym_pt_sessions as s").leftJoin("profiles as p", "p.user_id", "s.coach_user_id")
          .select(["s.id", "s.subscription_id", "s.scheduled_at", "s.status", "s.note", "p.display_name"]).where("s.subscription_id", "in", subs.map((x) => x.id))
          .orderBy("s.scheduled_at", "desc").execute()
        : [];
      const packages = subs.map((x) => {
        const mine = x.coach_user_id === req.user.id;
        const earned = round2((Number(x.price) * Number(x.coach_share_pct) / 100) * (x.sessions_used / x.sessions_total));
        return {
          id: x.id, nameEn: x.name_en, nameAr: x.name_ar, coachUserId: x.coach_user_id, coachName: x.display_name ?? null, status: x.status,
          sessionsTotal: x.sessions_total, sessionsUsed: x.sessions_used, sessionsLeft: x.sessions_total - x.sessions_used, startsOn: x.starts_on, endsOn: x.ends_on,
          price: seesMoney ? Number(x.price) : null, amountPaid: seesMoney ? Number(x.amount_paid) : null, balance: seesMoney ? round2(Number(x.price) - Number(x.amount_paid)) : null,
          coachEarned: seesMoney || mine ? earned : null,
          sessions: sessions.filter((s) => s.subscription_id === x.id).map((s) => ({ id: s.id, scheduledAt: new Date(s.scheduled_at), status: s.status, note: s.note, coachName: s.display_name ?? null })),
        };
      });
      const active = packages.find((p) => p.status === "active");
      const today = localDate();
      const payments = seesMoney && subs.length
        ? (await db.selectFrom("gym_payments").select(["id", "amount", "method", "receipt_no", "created_at"]).where("gym_id", "=", gymId).where("pt_subscription_id", "in", subs.map((x) => x.id))
          .orderBy("created_at", "desc").execute()).map((p) => ({ id: p.id, amount: Number(p.amount), method: p.method, receiptNo: p.receipt_no, createdAt: p.created_at }))
        : null;
      let appWorkouts30d: number | null = null;
      if (member.user_id) {
        const w = await db.selectFrom("workout_sessions").select((eb) => eb.fn.countAll<string>().as("n")).where("user_id", "=", member.user_id)
          .where("started_at", ">", sql<Date>`now() - interval '30 days'`).executeTakeFirstOrThrow();
        appWorkouts30d = Number(w.n);
      }
      return {
        member: {
          id: member.id, name: member.full_name, phone: member.phone, gender: member.gender, birthDate: member.birth_date, memberSince: member.created_at,
          usesApp: member.user_id !== null, appWorkouts30d,
        },
        goals: assessments.find((a) => a.goals)?.goals ?? "", injuries: assessments.find((a) => a.injuries)?.injuries ?? "",
        initial, latest, change: initial && latest && initial.id !== latest.id ? { weightKg: diff("weightKg"), bodyFatPct: diff("bodyFatPct"), muscleKg: diff("muscleKg"), waistCm: diff("waistCm") } : null,
        assessments, packages,
        renewal: active ? { endsOn: active.endsOn, sessionsLeft: active.sessionsLeft, due: active.sessionsLeft <= 2 || active.endsOn <= addDays(today, 7) } : null,
        payments, canEdit: true, seesMoney,
      };
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/pt-file/assessments",
    { schema: { tags: ["gym PT"], summary: "Add an assessment: measurements, InBody numbers, goals, injuries", params: MParams, body: AssessmentIn, response: { 201: AssessmentOut, ...errorResponses } } },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      await fileAccess(req, gymId, memberId);
      const b = req.body;
      const takenOn = b.takenOn ?? localDate();
      if (takenOn > localDate() || takenOn < addDays(localDate(), -365)) throw badRequest("The date must be within the last year");
      const hasData = [b.weightKg, b.bodyFatPct, b.muscleKg, b.waistCm, b.chestCm, b.hipsCm, b.armCm, b.thighCm, b.restingHr].some((v) => v != null) || b.goals || b.injuries || b.notes;
      if (!hasData) throw badRequest("Add at least one measurement or note");
      const id = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_pt_assessments").values({
          gym_id: gymId, member_id: memberId, coach_user_id: req.user.id, kind: b.kind, taken_on: takenOn,
          weight_kg: b.weightKg ?? null, body_fat_pct: b.bodyFatPct ?? null, muscle_kg: b.muscleKg ?? null, waist_cm: b.waistCm ?? null, chest_cm: b.chestCm ?? null,
          hips_cm: b.hipsCm ?? null, arm_cm: b.armCm ?? null, thigh_cm: b.thighCm ?? null, resting_hr: b.restingHr ?? null, goals: b.goals, injuries: b.injuries, notes: b.notes, created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "pt.assessment_added", entityType: "gym_member", entityId: memberId, gymId, after: { kind: b.kind, takenOn } });
        return r.id;
      });
      return reply.code(201).send(toAssessment((await assessmentsOf(memberId)).find((a) => a.id === id)!));
    },
  );

  // ---------------------------------------------------------------- coach desk
  app.get(
    "/gyms/:gymId/pt/my-desk",
    {
      schema: {
        tags: ["gym PT"], summary: "A coach's day: active clients with what each needs, sessions this week, and earnings this month",
        params: z.object({ gymId: Uuid }), querystring: z.object({ coachUserId: Uuid.optional().describe("Managers can look at another coach") }),
        response: {
          200: z.object({
            clients: z.array(ClientOut), sessionsThisWeek: z.number(), doneThisMonth: z.number(), earnedThisMonth: z.number(), activeClients: z.number(),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      req.authz.requireScope("pt.session", gymId);
      let coach = req.user.id;
      if (req.query.coachUserId && req.query.coachUserId !== req.user.id) {
        if (!req.authz.scopeIn("pt.files", gymId)) throw forbidden();
        coach = req.query.coachUserId;
      }
      const subs = await db.selectFrom("gym_pt_subscriptions as sub").innerJoin("gym_members as gm", "gm.id", "sub.member_id")
        .select((eb) => [
          "sub.id", "sub.member_id", "gm.full_name", "gm.phone", "sub.name_en", "sub.name_ar", "sub.sessions_total", "sub.sessions_used", "sub.ends_on",
          eb.selectFrom("gym_pt_sessions as s").select((e) => e.fn.min("s.scheduled_at").as("x")).whereRef("s.subscription_id", "=", "sub.id").where("s.status", "=", "scheduled")
            .where("s.scheduled_at", ">=", sql<Date>`now()`).as("next_session"),
          eb.selectFrom("gym_pt_sessions as s").select((e) => e.fn.max("s.scheduled_at").as("x")).whereRef("s.subscription_id", "=", "sub.id").where("s.status", "=", "done").as("last_session"),
          eb.selectFrom("gym_pt_assessments as a").select((e) => e.fn.max("a.taken_on").as("x")).whereRef("a.member_id", "=", "sub.member_id").as("last_assessment"),
        ])
        .where("sub.gym_id", "=", gymId).where("sub.coach_user_id", "=", coach).where("sub.status", "=", "active").orderBy("sub.ends_on").execute();
      const soon = addDays(localDate(), 7);
      const clients = subs.map((s) => {
        const left = s.sessions_total - s.sessions_used;
        const needs: ("assessment" | "renewal" | "no_upcoming")[] = [];
        if (!s.last_assessment || String(s.last_assessment) < addDays(localDate(), -30)) needs.push("assessment");
        if (left <= 2 || s.ends_on <= soon) needs.push("renewal");
        if (!s.next_session && left > 0) needs.push("no_upcoming");
        return {
          memberId: s.member_id, name: s.full_name, phone: s.phone, packageName: s.name_en, sessionsLeft: left, endsOn: s.ends_on,
          nextSession: s.next_session ? new Date(s.next_session as unknown as string) : null, lastSession: s.last_session ? new Date(s.last_session as unknown as string) : null,
          lastAssessment: s.last_assessment ? String(s.last_assessment) : null, needs,
        };
      });
      const stats = await db.selectFrom("gym_pt_sessions as s").innerJoin("gym_pt_subscriptions as sub", "sub.id", "s.subscription_id")
        .select([
          sql<string>`count(*) filter (where s.status = 'scheduled' and s.scheduled_at >= date_trunc('week', now()) and s.scheduled_at < date_trunc('week', now()) + interval '7 days')`.as("week"),
          sql<string>`count(*) filter (where s.status in ('done', 'no_show') and s.scheduled_at >= date_trunc('month', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo')`.as("done"),
          sql<string>`coalesce(sum(sub.price * sub.coach_share_pct / 100 / sub.sessions_total) filter (where s.status in ('done', 'no_show') and s.scheduled_at >= date_trunc('month', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo'), 0)`.as("earned"),
        ])
        .where("s.gym_id", "=", gymId).where("s.coach_user_id", "=", coach).executeTakeFirstOrThrow();
      return { clients, sessionsThisWeek: Number(stats.week), doneThisMonth: Number(stats.done), earnedThisMonth: round2(Number(stats.earned)), activeClients: clients.length };
    },
  );
};
