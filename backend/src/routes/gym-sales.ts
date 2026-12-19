import { randomBytes } from "node:crypto";
import { z } from "zod";
import { sql, type Kysely, type Transaction } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { BroadcastSegment, DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { joinCode } from "../lib/qr.js";
import { addDays, daysBetween, localDate } from "../services/memberships.js";
import { Uuid, errorResponses } from "./schemas.js";

// Sales and follow-up: people interested in joining (leads), every call or
// WhatsApp with them and with members, renewal follow-up, messages to groups
// of members, and the sales report.

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Phone = z.string().regex(/^\+\d{8,15}$/);
const GymParams = z.object({ gymId: Uuid });
const SOURCES = ["walk_in", "facebook", "instagram", "tiktok", "whatsapp", "referral", "website", "app", "other"] as const;
const STATUSES = ["new", "contacted", "trial", "won", "lost"] as const;
const KINDS = ["call", "whatsapp", "visit", "trial", "note"] as const;
const OUTCOMES = ["reached", "no_answer", "interested", "not_interested", "will_join", "will_renew", "not_renewing"] as const;
const SEGMENTS = ["all", "active", "expiring", "expired", "frozen", "owing", "no_visit_14"] as const satisfies readonly BroadcastSegment[];
const OPEN = ["new", "contacted", "trial"] as const;

const LeadOut = z.object({
  id: z.string(), branchId: z.string().nullable(), fullName: z.string(), phone: z.string().nullable(), source: z.string(), interestPlanId: z.string().nullable(),
  interestPlanNameAr: z.string().nullable(), interestPlanNameEn: z.string().nullable(), status: z.string(), lostReason: z.string().nullable(),
  assignedTo: z.string().nullable(), assignedToName: z.string().nullable(), nextFollowUpOn: z.string().nullable(), trialOn: z.string().nullable(), notes: z.string(),
  memberId: z.string().nullable(), createdAt: z.date(), lastContactAt: z.date().nullable(),
  /** Follow-up date is today or past. */
  due: z.boolean(),
});
const ContactOut = z.object({
  id: z.string(), kind: z.string(), outcome: z.string().nullable(), note: z.string(), nextFollowUpOn: z.string().nullable(),
  createdBy: z.string().nullable(), createdByName: z.string().nullable(), createdAt: z.date(),
});
const ContactIn = z.object({
  kind: z.enum(KINDS),
  outcome: z.enum(OUTCOMES).nullable().default(null),
  note: z.string().trim().max(500).default(""),
  nextFollowUpOn: DateStr.nullable().optional(),
});

type Tx = Kysely<DB> | Transaction<DB>;

/** Member ids in a group, for messages. Only members not removed or banned. */
export function segmentQuery(db: Tx, gymId: string, segment: BroadcastSegment, today: string) {
  let q = db.selectFrom("gym_members as gm").select(["gm.id", "gm.user_id"]).where("gm.gym_id", "=", gymId).where("gm.status", "=", "active");
  const has = (statuses: string[], extra = sql``) =>
    sql<boolean>`exists (select 1 from memberships x where x.member_id = gm.id and x.status in (${sql.join(statuses)}) ${extra})`;
  switch (segment) {
    case "all": break;
    case "active": q = q.where(has(["active"])); break;
    case "frozen": q = q.where(has(["frozen"])); break;
    case "expiring": q = q.where(has(["active"], sql`and x.ends_on <= ${addDays(today, 7)}::date`)).where(sql<boolean>`not ${has(["pending"])}`); break;
    case "expired":
      q = q.where(sql<boolean>`not ${has(["active", "frozen", "pending", "suspended"])}`).where(has(["expired"], sql`and x.ends_on >= ${addDays(today, -60)}::date`));
      break;
    case "owing": q = q.where(has(["pending", "active", "frozen", "suspended", "expired"], sql`and x.amount_paid < x.price`)); break;
    case "no_visit_14":
      q = q.where(has(["active"])).where(sql<boolean>`not exists (select 1 from check_ins c where c.member_id = gm.id and c.result = 'ok' and c.created_at > now() - interval '14 days')`);
      break;
  }
  return q;
}

export const gymSalesRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();

  const leadBase = (gymId: string) =>
    db.selectFrom("gym_leads as l")
      .leftJoin("membership_plans as p", "p.id", "l.interest_plan_id")
      .leftJoin("profiles as pr", "pr.user_id", "l.assigned_to")
      .selectAll("l")
      .select(["p.name_ar as plan_ar", "p.name_en as plan_en", "pr.display_name as assignee"])
      .select((eb) => eb.selectFrom("gym_contacts as c").select((e) => e.fn.max("c.created_at").as("x")).whereRef("c.lead_id", "=", "l.id").as("last_contact"))
      .where("l.gym_id", "=", gymId);
  type LeadRow = Awaited<ReturnType<ReturnType<typeof leadBase>["executeTakeFirstOrThrow"]>>;
  const toLead = (l: LeadRow) => ({
    id: l.id, branchId: l.branch_id, fullName: l.full_name, phone: l.phone, source: l.source, interestPlanId: l.interest_plan_id,
    interestPlanNameAr: l.plan_ar ?? null, interestPlanNameEn: l.plan_en ?? null, status: l.status, lostReason: l.lost_reason,
    assignedTo: l.assigned_to, assignedToName: l.assignee ?? null, nextFollowUpOn: l.next_follow_up_on, trialOn: l.trial_on, notes: l.notes,
    memberId: l.member_id, createdAt: l.created_at, lastContactAt: l.last_contact ? new Date(l.last_contact) : null,
    due: (OPEN as readonly string[]).includes(l.status) && l.next_follow_up_on !== null && l.next_follow_up_on <= today(),
  });
  const loadLead = async (gymId: string, id: string) => {
    const l = await leadBase(gymId).where("l.id", "=", id).executeTakeFirst();
    if (!l) throw notFound("Lead");
    return toLead(l);
  };
  const checkPlan = async (gymId: string, planId: string | null | undefined) => {
    if (!planId) return;
    const p = await db.selectFrom("membership_plans").select("id").where("id", "=", planId).where("gym_id", "=", gymId).executeTakeFirst();
    if (!p) throw notFound("Plan");
  };
  const checkStaff = async (gymId: string, userId: string | null | undefined) => {
    if (!userId) return;
    const s = await db.selectFrom("user_roles").select("user_id").where("user_id", "=", userId).where("gym_id", "=", gymId).executeTakeFirst();
    if (!s) throw badRequest("That person doesn't work at this gym");
  };

  // ---------------------------------------------------------------- leads
  app.get(
    "/gyms/:gymId/leads",
    {
      schema: {
        tags: ["gym sales"], summary: "People interested in joining. Open ones by follow-up date first.", params: GymParams,
        querystring: z.object({
          status: z.enum([...STATUSES, "open"]).default("open"),
          q: z.string().trim().min(1).max(60).optional(),
          due: z.coerce.boolean().default(false),
          mine: z.coerce.boolean().default(false),
          limit: z.coerce.number().int().min(1).max(200).default(100),
        }),
        response: { 200: z.object({ items: z.array(LeadOut), dueCount: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("lead.manage", gymId);
      const { status, q, due, mine, limit } = req.query;
      const t = today();
      let query = leadBase(gymId);
      if (!scope.all) query = query.where((eb) => eb.or([eb("l.branch_id", "is", null), eb("l.branch_id", "in", scope.branchIds)]));
      query = status === "open" ? query.where("l.status", "in", [...OPEN]) : query.where("l.status", "=", status);
      if (q) {
        const like = `%${q.replace(/[%_\\]/g, "\\$&")}%`;
        query = query.where((eb) => eb.or([eb("l.full_name", "ilike", like), eb("l.phone", "like", like)]));
      }
      if (due) query = query.where("l.next_follow_up_on", "<=", t);
      if (mine) query = query.where("l.assigned_to", "=", req.user.id);
      const rows = await query.orderBy(sql`l.next_follow_up_on is null`).orderBy("l.next_follow_up_on").orderBy("l.created_at", "desc").limit(limit).execute();
      let dq = db.selectFrom("gym_leads").select((eb) => eb.fn.countAll<string>().as("n")).where("gym_id", "=", gymId).where("status", "in", [...OPEN]).where("next_follow_up_on", "<=", t);
      if (!scope.all) dq = dq.where((eb) => eb.or([eb("branch_id", "is", null), eb("branch_id", "in", scope.branchIds)]));
      return { items: rows.map(toLead), dueCount: Number((await dq.executeTakeFirstOrThrow()).n) };
    },
  );

  const LeadIn = z.object({
    fullName: z.string().trim().min(2).max(80),
    phone: Phone.nullable().default(null),
    source: z.enum(SOURCES).default("walk_in"),
    interestPlanId: Uuid.nullable().default(null),
    branchId: Uuid.nullable().default(null),
    assignedTo: Uuid.nullable().optional(),
    nextFollowUpOn: DateStr.nullable().optional(),
    trialOn: DateStr.nullable().default(null),
    notes: z.string().trim().max(1000).default(""),
  });

  app.post(
    "/gyms/:gymId/leads",
    {
      schema: {
        tags: ["gym sales"], summary: "Add someone interested in joining", description: "Refuses a phone that's already an open lead or a member, and says which.",
        params: GymParams, body: LeadIn, response: { 201: LeadOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("lead.manage", gymId);
      const b = req.body;
      const branchId = b.branchId ?? (scope.all ? null : scope.branchIds[0]!);
      req.authz.require("lead.manage", gymId, branchId);
      await checkPlan(gymId, b.interestPlanId);
      await checkStaff(gymId, b.assignedTo);
      if (b.phone) {
        const member = await db.selectFrom("gym_members").select(["id", "full_name"]).where("gym_id", "=", gymId).where("phone", "=", b.phone).where("status", "<>", "removed").executeTakeFirst();
        if (member) throw new ApiError(409, "already_member", `${member.full_name} is already a member with this phone`, { memberId: member.id });
        const lead = await db.selectFrom("gym_leads").select(["id", "full_name"]).where("gym_id", "=", gymId).where("phone", "=", b.phone).where("status", "in", [...OPEN]).executeTakeFirst();
        if (lead) throw new ApiError(409, "already_lead", `${lead.full_name} is already on the list with this phone`, { leadId: lead.id });
      }
      const id = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_leads").values({
          gym_id: gymId, branch_id: branchId, full_name: b.fullName, phone: b.phone, source: b.source, interest_plan_id: b.interestPlanId,
          assigned_to: b.assignedTo === undefined ? req.user.id : b.assignedTo,
          // A new lead is called back the next day unless told otherwise.
          next_follow_up_on: b.nextFollowUpOn === undefined ? addDays(today(), 1) : b.nextFollowUpOn,
          trial_on: b.trialOn, status: b.trialOn ? "trial" : "new", notes: b.notes, created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "lead.created", entityType: "gym_lead", entityId: r.id, gymId, after: { fullName: b.fullName, source: b.source } });
        return r.id;
      });
      return reply.code(201).send(await loadLead(gymId, id));
    },
  );

  const LParams = z.object({ gymId: Uuid, leadId: Uuid });
  const lockLead = async (tx: Transaction<DB>, req: { params: { gymId: string; leadId: string }; authz: { require: (p: string, g: string, b?: string | null) => void } }) => {
    const l = await tx.selectFrom("gym_leads").selectAll().where("id", "=", req.params.leadId).where("gym_id", "=", req.params.gymId).forUpdate().executeTakeFirst();
    if (!l) throw notFound("Lead");
    req.authz.require("lead.manage", req.params.gymId, l.branch_id);
    return l;
  };

  app.get(
    "/gyms/:gymId/leads/:leadId",
    { schema: { tags: ["gym sales"], params: LParams, response: { 200: LeadOut.extend({ contacts: z.array(ContactOut) }), ...errorResponses } } },
    async (req) => {
      const { gymId, leadId } = req.params;
      const lead = await loadLead(gymId, leadId);
      req.authz.require("lead.manage", gymId, lead.branchId);
      return { ...lead, contacts: await contactsFor("lead_id", leadId) };
    },
  );

  app.patch(
    "/gyms/:gymId/leads/:leadId",
    {
      schema: {
        tags: ["gym sales"], summary: "Change a lead: details, who follows up, when, trial day, or mark lost / reopen", params: LParams,
        // Written out without defaults, so leaving a field out leaves it alone.
        body: z.object({
          fullName: z.string().trim().min(2).max(80), phone: Phone.nullable(), source: z.enum(SOURCES), interestPlanId: Uuid.nullable(),
          assignedTo: Uuid.nullable(), nextFollowUpOn: DateStr.nullable(), trialOn: DateStr.nullable(), notes: z.string().trim().max(1000),
        }).partial().extend({
          status: z.enum(["new", "contacted", "trial", "lost"]).optional(),
          lostReason: z.string().trim().max(200).nullable().optional(),
        }).strict(),
        response: { 200: LeadOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, leadId } = req.params;
      const b = req.body;
      await checkPlan(gymId, b.interestPlanId);
      await checkStaff(gymId, b.assignedTo);
      await db.transaction().execute(async (tx) => {
        const l = await lockLead(tx, req);
        if (l.status === "won") throw conflict("This lead already joined");
        await tx.updateTable("gym_leads").set({
          ...(b.fullName !== undefined && { full_name: b.fullName }), ...(b.phone !== undefined && { phone: b.phone }),
          ...(b.source !== undefined && { source: b.source }), ...(b.interestPlanId !== undefined && { interest_plan_id: b.interestPlanId }),
          ...(b.assignedTo !== undefined && { assigned_to: b.assignedTo }), ...(b.nextFollowUpOn !== undefined && { next_follow_up_on: b.nextFollowUpOn }),
          ...(b.trialOn !== undefined && { trial_on: b.trialOn, ...(b.trialOn && b.status === undefined && { status: "trial" as const }) }),
          ...(b.notes !== undefined && { notes: b.notes }),
          ...(b.status !== undefined && { status: b.status }),
          ...(b.status === "lost" && { lost_reason: b.lostReason ?? null, next_follow_up_on: null }),
          ...(b.status !== undefined && b.status !== "lost" && { lost_reason: null }),
        }).where("id", "=", l.id).execute();
        await audit(tx, req.auditCtx, { action: b.status && b.status !== l.status ? `lead.${b.status}` : "lead.updated", entityType: "gym_lead", entityId: l.id, gymId, before: { status: l.status }, after: b });
      });
      return loadLead(gymId, leadId);
    },
  );

  app.post(
    "/gyms/:gymId/leads/:leadId/contacts",
    {
      schema: {
        tags: ["gym sales"], summary: "Log a call, WhatsApp, visit or trial with a lead, and when to follow up next", params: LParams, body: ContactIn,
        response: { 201: LeadOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, leadId } = req.params;
      const b = req.body;
      if (b.nextFollowUpOn && b.nextFollowUpOn < today()) throw badRequest("The next follow-up can't be in the past");
      await db.transaction().execute(async (tx) => {
        const l = await lockLead(tx, req);
        if (l.status === "won" || l.status === "lost") throw conflict(`This lead is ${l.status === "won" ? "already a member" : "closed"}; reopen it first`);
        await tx.insertInto("gym_contacts").values({ gym_id: gymId, lead_id: l.id, kind: b.kind, outcome: b.outcome, note: b.note, next_follow_up_on: b.nextFollowUpOn ?? null, created_by: req.user.id }).execute();
        const status = b.kind === "trial" ? "trial" : l.status === "new" && b.kind !== "note" ? "contacted" : l.status;
        await tx.updateTable("gym_leads").set({
          status,
          ...(b.kind === "trial" && { trial_on: today() }),
          ...(b.nextFollowUpOn !== undefined && { next_follow_up_on: b.nextFollowUpOn }),
          ...(b.outcome === "not_interested" && b.nextFollowUpOn === undefined && { next_follow_up_on: null }),
        }).where("id", "=", l.id).execute();
      });
      return reply.code(201).send(await loadLead(gymId, leadId));
    },
  );

  app.post(
    "/gyms/:gymId/leads/:leadId/convert",
    {
      schema: {
        tags: ["gym sales"], summary: "The lead joins: makes them a member (then sell a plan to the new member)", params: LParams,
        response: { 200: z.object({ memberId: z.string(), lead: LeadOut }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, leadId } = req.params;
      req.authz.requireScope("member.write", gymId);
      const memberId = await db.transaction().execute(async (tx) => {
        const l = await lockLead(tx, req);
        if (l.status === "won" && l.member_id) return l.member_id;
        let id: string | undefined;
        if (l.phone) {
          id = (await tx.selectFrom("gym_members").select("id").where("gym_id", "=", gymId).where("phone", "=", l.phone).where("status", "<>", "removed").executeTakeFirst())?.id;
        }
        if (!id) {
          id = (await tx.insertInto("gym_members").values({
            gym_id: gymId, full_name: l.full_name, phone: l.phone, home_branch_id: l.branch_id, notes: l.notes, join_code: joinCode(randomBytes), created_by: req.user.id,
          }).returning("id").executeTakeFirstOrThrow()).id;
          await audit(tx, req.auditCtx, { action: "member.created", entityType: "gym_member", entityId: id, gymId, after: { fromLead: l.id } });
        }
        await tx.updateTable("gym_leads").set({ status: "won", member_id: id, won_at: new Date(), next_follow_up_on: null }).where("id", "=", l.id).execute();
        await audit(tx, req.auditCtx, { action: "lead.won", entityType: "gym_lead", entityId: l.id, gymId, after: { memberId: id } });
        return id;
      });
      return { memberId, lead: await loadLead(gymId, leadId) };
    },
  );

  // ------------------------------------------------------------ contacts
  const contactsFor = async (col: "lead_id" | "member_id", id: string) =>
    (await db.selectFrom("gym_contacts as c").leftJoin("profiles as pr", "pr.user_id", "c.created_by").selectAll("c").select("pr.display_name")
      .where(`c.${col}`, "=", id).orderBy("c.created_at", "desc").limit(50).execute())
      .map((c) => ({ id: c.id, kind: c.kind, outcome: c.outcome, note: c.note, nextFollowUpOn: c.next_follow_up_on, createdBy: c.created_by, createdByName: c.display_name ?? null, createdAt: c.created_at }));

  const MemberParams = z.object({ gymId: Uuid, memberId: Uuid });
  app.get(
    "/gyms/:gymId/members/:memberId/contacts",
    { schema: { tags: ["gym sales"], summary: "Calls and messages with a member", params: MemberParams, response: { 200: z.object({ followUpOn: z.string().nullable(), items: z.array(ContactOut) }), ...errorResponses } } },
    async (req) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.read", gymId);
      const m = await db.selectFrom("gym_members").select(["id", "follow_up_on"]).where("id", "=", memberId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!m) throw notFound("Member");
      return { followUpOn: m.follow_up_on, items: await contactsFor("member_id", memberId) };
    },
  );

  app.post(
    "/gyms/:gymId/members/:memberId/contacts",
    {
      schema: {
        tags: ["gym sales"], summary: "Log a call or message with a member (renewal follow-up) and when to call again", params: MemberParams, body: ContactIn,
        response: { 201: z.object({ followUpOn: z.string().nullable(), items: z.array(ContactOut) }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId, memberId } = req.params;
      req.authz.requireScope("member.write", gymId);
      const b = req.body;
      if (b.nextFollowUpOn && b.nextFollowUpOn < today()) throw badRequest("The next follow-up can't be in the past");
      const followUpOn = await db.transaction().execute(async (tx) => {
        const m = await tx.selectFrom("gym_members").select(["id", "follow_up_on"]).where("id", "=", memberId).where("gym_id", "=", gymId).where("status", "<>", "removed").forUpdate().executeTakeFirst();
        if (!m) throw notFound("Member");
        await tx.insertInto("gym_contacts").values({ gym_id: gymId, member_id: m.id, kind: b.kind, outcome: b.outcome, note: b.note, next_follow_up_on: b.nextFollowUpOn ?? null, created_by: req.user.id }).execute();
        // A logged contact clears today's follow-up unless a new date is set.
        const next = b.nextFollowUpOn !== undefined ? b.nextFollowUpOn : m.follow_up_on && m.follow_up_on <= today() ? null : m.follow_up_on;
        await tx.updateTable("gym_members").set({ follow_up_on: next }).where("id", "=", m.id).execute();
        return next;
      });
      return reply.code(201).send({ followUpOn, items: await contactsFor("member_id", memberId) });
    },
  );

  // ------------------------------------------------------------- renewals
  app.get(
    "/gyms/:gymId/renewals",
    {
      schema: {
        tags: ["gym sales"], summary: "Members to call about renewing: ending in 7 days, or ended in the last 30 days without renewing", params: GymParams,
        response: {
          200: z.object({
            items: z.array(z.object({
              memberId: z.string(), fullName: z.string(), phone: z.string().nullable(), linked: z.boolean(), planNameAr: z.string(), planNameEn: z.string(),
              endsOn: z.string(), daysLeft: z.number(), kind: z.enum(["ending", "lapsed"]), followUpOn: z.string().nullable(),
              lastContactAt: z.date().nullable(), lastOutcome: z.string().nullable(), due: z.boolean(),
            })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.requireScope("member.write", gymId);
      const t = today();
      const rows = await sql<{
        member_id: string; full_name: string; phone: string | null; user_id: string | null; name_ar: string; name_en: string; ends_on: string; status: string;
        follow_up_on: string | null; last_at: Date | null; last_outcome: string | null;
      }>`
        select distinct on (gm.id) gm.id as member_id, gm.full_name, gm.phone, gm.user_id, p.name_ar, p.name_en, m.ends_on::text, m.status, gm.follow_up_on::text,
               lc.created_at as last_at, lc.outcome as last_outcome
          from gym_members gm
          join memberships m on m.member_id = gm.id
          join membership_plans p on p.id = m.plan_id
          left join lateral (select created_at, outcome from gym_contacts c where c.member_id = gm.id order by created_at desc limit 1) lc on true
         where gm.gym_id = ${gymId} and gm.status = 'active'
           and not exists (select 1 from memberships n where n.member_id = gm.id and n.status = 'pending')
           and (
             (m.status = 'active' and m.ends_on <= ${addDays(t, 7)}::date)
             or (m.status = 'expired' and m.ends_on >= ${addDays(t, -30)}::date
                 and not exists (select 1 from memberships r where r.member_id = gm.id and r.status in ('active', 'frozen', 'suspended')))
           )
         order by gm.id, m.ends_on desc`.execute(db);
      const items = rows.rows
        // Someone who said they won't renew drops off until a new follow-up date is set.
        .filter((r) => !(r.last_outcome === "not_renewing" && !r.follow_up_on))
        .map((r) => ({
          memberId: r.member_id, fullName: r.full_name, phone: r.phone, linked: r.user_id !== null, planNameAr: r.name_ar, planNameEn: r.name_en, endsOn: r.ends_on,
          daysLeft: daysBetween(t, r.ends_on), kind: r.status === "active" ? ("ending" as const) : ("lapsed" as const), followUpOn: r.follow_up_on,
          lastContactAt: r.last_at, lastOutcome: r.last_outcome, due: r.follow_up_on === null ? r.last_at === null : r.follow_up_on <= t,
        }))
        // Due first; then ending soonest, then the most recently lapsed.
        .sort((a, b) => Number(b.due) - Number(a.due) || (a.kind === b.kind ? (a.kind === "ending" ? a.daysLeft - b.daysLeft : b.daysLeft - a.daysLeft) : a.kind === "ending" ? -1 : 1));
      return { items };
    },
  );

  // ----------------------------------------------------------- broadcasts
  app.get(
    "/gyms/:gymId/broadcasts/audience",
    {
      schema: {
        tags: ["gym sales"], summary: "How many members a group has, and how many of them get app messages", params: GymParams,
        querystring: z.object({ segment: z.enum(SEGMENTS) }),
        response: { 200: z.object({ members: z.number(), reachable: z.number(), phones: z.array(z.object({ fullName: z.string(), phone: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("broadcast.send", gymId);
      const rows = await segmentQuery(db, gymId, req.query.segment, today()).select(["gm.full_name", "gm.phone"]).execute();
      return {
        members: rows.length, reachable: rows.filter((r) => r.user_id).length,
        // For members without the app: WhatsApp one by one from the phone.
        phones: rows.filter((r) => !r.user_id && r.phone).slice(0, 500).map((r) => ({ fullName: r.full_name, phone: r.phone! })),
      };
    },
  );

  const BroadcastOut = z.object({ id: z.string(), segment: z.string(), title: z.string(), body: z.string(), audience: z.number(), delivered: z.number(), createdByName: z.string().nullable(), createdAt: z.date() });

  app.get(
    "/gyms/:gymId/broadcasts",
    { schema: { tags: ["gym sales"], params: GymParams, response: { 200: z.object({ items: z.array(BroadcastOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.require("broadcast.send", req.params.gymId);
      const rows = await db.selectFrom("gym_broadcasts as b").leftJoin("profiles as pr", "pr.user_id", "b.created_by").selectAll("b").select("pr.display_name")
        .where("b.gym_id", "=", req.params.gymId).orderBy("b.created_at", "desc").limit(50).execute();
      return { items: rows.map((b) => ({ id: b.id, segment: b.segment, title: b.title, body: b.body, audience: b.audience, delivered: b.delivered, createdByName: b.display_name ?? null, createdAt: b.created_at })) };
    },
  );

  app.post(
    "/gyms/:gymId/broadcasts",
    {
      schema: {
        tags: ["gym sales"], summary: "Send a message to a group of members (in the app, with a push)", params: GymParams,
        description: "Goes to members of the group who linked the app. Up to 5 messages a day per gym.",
        body: z.object({ segment: z.enum(SEGMENTS), title: z.string().trim().min(2).max(80), body: z.string().trim().min(2).max(600) }),
        response: { 201: BroadcastOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("broadcast.send", gymId);
      const gym = await db.selectFrom("gyms").select(["id", "name", "status"]).where("id", "=", gymId).executeTakeFirst();
      if (!gym) throw notFound("Gym");
      if (gym.status !== "active") throw forbidden("This gym isn't active");
      const b = req.body;
      const row = await db.transaction().execute(async (tx) => {
        await sql`select pg_advisory_xact_lock(hashtext(${`broadcast:${gymId}`}))`.execute(tx);
        const sent = await tx.selectFrom("gym_broadcasts").select((eb) => eb.fn.countAll<string>().as("n")).where("gym_id", "=", gymId)
          .where("created_at", ">", sql<Date>`now() - interval '24 hours'`).executeTakeFirstOrThrow();
        if (Number(sent.n) >= 5) throw new ApiError(429, "too_many_messages", "Up to 5 group messages a day; try again tomorrow");
        const members = await segmentQuery(tx, gymId, b.segment, today()).execute();
        const users = [...new Set(members.map((m) => m.user_id).filter((u): u is string => u !== null))];
        const r = await tx.insertInto("gym_broadcasts").values({
          gym_id: gymId, segment: b.segment, title: b.title, body: b.body, audience: members.length, delivered: users.length, created_by: req.user.id,
        }).returningAll().executeTakeFirstOrThrow();
        for (let i = 0; i < users.length; i += 500) {
          await tx.insertInto("notifications").values(users.slice(i, i + 500).map((u) => ({
            user_id: u, type: "gym.message", title_en: `${gym.name}: ${b.title}`, title_ar: `${gym.name}: ${b.title}`, body_en: b.body, body_ar: b.body,
            data: JSON.stringify({ gymId, broadcastId: r.id }), dedupe_key: `gym.message:${r.id}`,
          }))).onConflict((oc) => oc.columns(["user_id", "dedupe_key"]).where("dedupe_key", "is not", null).doNothing()).execute();
        }
        await audit(tx, req.auditCtx, { action: "broadcast.sent", entityType: "gym_broadcast", entityId: r.id, gymId, after: { segment: b.segment, delivered: users.length } });
        return r;
      });
      return reply.code(201).send({ id: row.id, segment: row.segment, title: row.title, body: row.body, audience: row.audience, delivered: row.delivered, createdByName: null, createdAt: row.created_at });
    },
  );

  // --------------------------------------------------------------- report
  app.get(
    "/gyms/:gymId/sales/report",
    {
      schema: {
        tags: ["gym sales"], summary: "Leads and conversions for a month: by source and by staff, plus renewals", params: GymParams,
        querystring: z.object({ month: z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/).optional() }),
        response: {
          200: z.object({
            month: z.string(),
            leads: z.number(), won: z.number(), lost: z.number(), open: z.number(), conversionRate: z.number().nullable(), avgDaysToJoin: z.number().nullable(),
            bySource: z.array(z.object({ source: z.string(), leads: z.number(), won: z.number() })),
            byStaff: z.array(z.object({ userId: z.string().nullable(), name: z.string().nullable(), won: z.number(), contacts: z.number() })),
            lostReasons: z.array(z.object({ reason: z.string(), count: z.number() })),
            renewals: z.object({ ended: z.number(), renewed: z.number(), rate: z.number().nullable() }),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      if (!req.authz.scopeIn("reports.read", gymId)?.all) throw forbidden();
      const month = req.query.month ?? today().slice(0, 7);
      const inMonth = (col: string) => sql<boolean>`to_char(${sql.ref(col)} at time zone 'Africa/Cairo', 'YYYY-MM') = ${month}`;
      const leads = await db.selectFrom("gym_leads").select(["source", "status", "created_at", "won_at"]).where("gym_id", "=", gymId).where(inMonth("created_at")).execute();
      const wonInMonth = await db.selectFrom("gym_leads").select(["assigned_to", "created_at", "won_at"]).where("gym_id", "=", gymId).where("status", "=", "won").where(inMonth("won_at")).execute();
      const contacts = await db.selectFrom("gym_contacts").select(["created_by", (eb) => eb.fn.countAll<string>().as("n")]).where("gym_id", "=", gymId).where(inMonth("created_at")).groupBy("created_by").execute();
      const staffIds = [...new Set([...wonInMonth.map((w) => w.assigned_to), ...contacts.map((c) => c.created_by)])];
      const names = new Map((staffIds.filter((x): x is string => !!x).length
        ? await db.selectFrom("profiles").select(["user_id", "display_name"]).where("user_id", "in", staffIds.filter((x): x is string => !!x)).execute() : []).map((p) => [p.user_id, p.display_name]));
      const bySource = new Map<string, { leads: number; won: number }>();
      for (const l of leads) {
        const s = bySource.get(l.source) ?? { leads: 0, won: 0 };
        s.leads++;
        if (l.status === "won") s.won++;
        bySource.set(l.source, s);
      }
      const byStaff = new Map<string | null, { won: number; contacts: number }>();
      for (const w of wonInMonth) { const s = byStaff.get(w.assigned_to) ?? { won: 0, contacts: 0 }; s.won++; byStaff.set(w.assigned_to, s); }
      for (const c of contacts) { const s = byStaff.get(c.created_by) ?? { won: 0, contacts: 0 }; s.contacts += Number(c.n); byStaff.set(c.created_by, s); }
      const lost = await db.selectFrom("gym_leads").select([sql<string>`coalesce(nullif(lost_reason, ''), 'other')`.as("reason"), (eb) => eb.fn.countAll<string>().as("n")])
        .where("gym_id", "=", gymId).where("status", "=", "lost").where(inMonth("updated_at")).groupBy(sql`1`).orderBy(sql`2`, "desc").limit(10).execute();
      const won = leads.filter((l) => l.status === "won").length;
      const days = wonInMonth.map((w) => (w.won_at!.getTime() - w.created_at.getTime()) / 86_400_000);
      const renew = await sql<{ ended: string; renewed: string }>`
        select count(*) as ended,
               count(*) filter (where exists (select 1 from memberships n where n.member_id = m.member_id and n.id <> m.id and n.starts_on >= m.starts_on and n.status <> 'cancelled')) as renewed
          from memberships m where m.gym_id = ${gymId} and m.status in ('active', 'expired') and to_char(m.ends_on, 'YYYY-MM') = ${month}`.execute(db);
      const ended = Number(renew.rows[0]?.ended ?? 0), renewed = Number(renew.rows[0]?.renewed ?? 0);
      return {
        month, leads: leads.length, won, lost: leads.filter((l) => l.status === "lost").length, open: leads.filter((l) => (OPEN as readonly string[]).includes(l.status)).length,
        conversionRate: leads.length ? Math.round((won / leads.length) * 100) / 100 : null,
        avgDaysToJoin: days.length ? Math.round((days.reduce((a, b) => a + b, 0) / days.length) * 10) / 10 : null,
        bySource: [...bySource].map(([source, s]) => ({ source, ...s })).sort((a, b) => b.leads - a.leads),
        byStaff: [...byStaff].map(([userId, s]) => ({ userId, name: userId ? names.get(userId) ?? null : null, ...s })).sort((a, b) => b.won - a.won || b.contacts - a.contacts),
        lostReasons: lost.map((l) => ({ reason: l.reason, count: Number(l.n) })),
        renewals: { ended, renewed, rate: ended ? Math.round((renewed / ended) * 100) / 100 : null },
      };
    },
  );
};
