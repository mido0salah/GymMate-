import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsync } from "fastify";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import writeXlsxFile from "write-excel-file/node";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { conflict, forbidden } from "../lib/errors.js";
import { localDate } from "../services/memberships.js";
import { baseUrl, sig, sigOk } from "./gym-finance.js";
import { payroll } from "./gym-staff.js";
import { Uuid, errorResponses } from "./schemas.js";

// Deeper reports for the owner: branches side by side, retention month by
// month, when members come (weekday x hour), who sells, Excel exports, and
// the first-run setup checklist with starter plans.

const Month = z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/);
const GymParams = z.object({ gymId: Uuid });
const EXPORT_TTL_S = 600;
const round2 = (n: number) => Math.round(n * 100) / 100;
const prevMonth = (m: string, n = 1) => {
  const [y, mo] = m.split("-").map(Number) as [number, number];
  const d = new Date(Date.UTC(y, mo - 1 - n, 1));
  return d.toISOString().slice(0, 7);
};
const inMonth = (col: string, m: string) => sql<boolean>`to_char(${sql.ref(col)} at time zone 'Africa/Cairo', 'YYYY-MM') = ${m}`;

export const EXPORT_KINDS = ["payments", "expenses", "checkins", "attendance", "payroll"] as const;
type ExportKind = (typeof EXPORT_KINDS)[number];

export const gymReportRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string; publicApiUrl?: string | undefined }> = async (app, { db, qrSecret, publicApiUrl }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();
  const owner = (req: { authz: { scopeIn: (p: string, g: string) => { all: boolean } | null } }, gymId: string) => {
    if (!req.authz.scopeIn("reports.read", gymId)?.all) throw forbidden();
  };

  // ------------------------------------------------------------ branches
  const BranchRow = z.object({
    branchId: z.string().nullable(), name: z.string().nullable(), activeMembers: z.number(), newMembers: z.number(), visits: z.number(), avgDailyVisits: z.number(),
    revenue: z.number(), expenses: z.number(), profit: z.number(), renewalRate: z.number().nullable(),
  });
  app.get(
    "/gyms/:gymId/reports/branches",
    {
      schema: {
        tags: ["gym reports"], summary: "Each branch's month side by side (unassigned money in a row without a branch)", params: GymParams,
        querystring: z.object({ month: Month.optional() }), response: { 200: z.object({ month: z.string(), items: z.array(BranchRow) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      owner(req, gymId);
      const month = req.query.month ?? today().slice(0, 7);
      const days = month === today().slice(0, 7) ? Number(today().slice(8, 10)) : new Date(Date.UTC(Number(month.slice(0, 4)), Number(month.slice(5, 7)), 0)).getUTCDate();
      const r = await sql<{ id: string | null; name: string | null; active: string; new_m: string; visits: string; revenue: string; expenses: string; ended: string; renewed: string }>`
        with b as (select id, name from gym_branches where gym_id = ${gymId} and status = 'active' union all select null, null),
        mem as (select gm.home_branch_id as id,
                       count(distinct gm.id) filter (where exists (select 1 from memberships m where m.member_id = gm.id and m.status in ('active', 'frozen'))) as active,
                       count(*) filter (where to_char(gm.created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month}) as new_m
                  from gym_members gm where gm.gym_id = ${gymId} and gm.status <> 'removed' group by 1),
        v as (select branch_id as id, count(*) as visits from check_ins where gym_id = ${gymId} and result = 'ok'
                and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
        p as (select branch_id as id, sum(amount) as revenue from gym_payments where gym_id = ${gymId}
                and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
        e as (select branch_id as id, sum(amount) as expenses from gym_expenses where gym_id = ${gymId} and voided_at is null
                and to_char(spent_on, 'YYYY-MM') = ${month} group by 1),
        rn as (select gm.home_branch_id as id, count(*) as ended,
                      count(*) filter (where exists (select 1 from memberships n where n.member_id = m.member_id and n.id <> m.id
                                                     and n.created_at > m.created_at and n.status <> 'cancelled')) as renewed
                 from memberships m join gym_members gm on gm.id = m.member_id
                where m.gym_id = ${gymId} and to_char(m.ends_on, 'YYYY-MM') = ${month} and m.status <> 'cancelled' group by 1)
        select b.id, b.name, coalesce(mem.active, 0) as active, coalesce(mem.new_m, 0) as new_m, coalesce(v.visits, 0) as visits,
               coalesce(p.revenue, 0) as revenue, coalesce(e.expenses, 0) as expenses, coalesce(rn.ended, 0) as ended, coalesce(rn.renewed, 0) as renewed
          from b
          left join mem on mem.id is not distinct from b.id
          left join v on v.id is not distinct from b.id
          left join p on p.id is not distinct from b.id
          left join e on e.id is not distinct from b.id
          left join rn on rn.id is not distinct from b.id
         order by b.name nulls last`.execute(db);
      const items = r.rows
        .map((x) => {
          const revenue = Number(x.revenue), expenses = Number(x.expenses), visits = Number(x.visits), ended = Number(x.ended);
          return {
            branchId: x.id, name: x.name, activeMembers: Number(x.active), newMembers: Number(x.new_m), visits, avgDailyVisits: round2(visits / Math.max(1, days)),
            revenue: round2(revenue), expenses: round2(expenses), profit: round2(revenue - expenses), renewalRate: ended ? round2(Number(x.renewed) / ended) : null,
          };
        })
        // The "no branch" row only when something is in it.
        .filter((x) => x.branchId !== null || x.activeMembers || x.newMembers || x.visits || x.revenue || x.expenses);
      return { month, items };
    },
  );

  // ----------------------------------------------------------- retention
  app.get(
    "/gyms/:gymId/reports/retention",
    {
      schema: {
        tags: ["gym reports"], summary: "Month by month: memberships that ended, how many renewed, new members, and active members at month end", params: GymParams,
        querystring: z.object({ months: z.coerce.number().int().min(3).max(24).default(6) }),
        response: {
          200: z.object({
            items: z.array(z.object({ month: z.string(), ended: z.number(), renewed: z.number(), lapsed: z.number(), renewalRate: z.number().nullable(), newMembers: z.number(), activeAtEnd: z.number() })),
            avgMonthsStayed: z.number().nullable(),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      owner(req, gymId);
      const cur = today().slice(0, 7);
      const months = Array.from({ length: req.query.months }, (_, i) => prevMonth(cur, req.query.months - 1 - i));
      const r = await sql<{ month: string; ended: string; renewed: string; new_m: string; active: string }>`
        select mo as month,
               (select count(*) from memberships m where m.gym_id = ${gymId} and to_char(m.ends_on, 'YYYY-MM') = mo and m.status <> 'cancelled') as ended,
               (select count(*) from memberships m where m.gym_id = ${gymId} and to_char(m.ends_on, 'YYYY-MM') = mo and m.status <> 'cancelled'
                   and exists (select 1 from memberships n where n.member_id = m.member_id and n.id <> m.id and n.created_at > m.created_at and n.status <> 'cancelled')) as renewed,
               (select count(*) from gym_members gm where gm.gym_id = ${gymId} and to_char(gm.created_at at time zone 'Africa/Cairo', 'YYYY-MM') = mo) as new_m,
               (select count(distinct m.member_id) from memberships m where m.gym_id = ${gymId} and m.status <> 'cancelled'
                   and m.starts_on <= least((mo || '-01')::date + interval '1 month' - interval '1 day', ${today()}::date)
                   and m.ends_on >= least((mo || '-01')::date + interval '1 month' - interval '1 day', ${today()}::date)) as active
          from unnest(${months}::text[]) as mo order by mo`.execute(db);
      const stay = await sql<{ avg: string | null }>`
        select avg(span) as avg from (
          select (max(ends_on) - min(starts_on)) / 30.0 as span from memberships where gym_id = ${gymId} and status <> 'cancelled' group by member_id) s`.execute(db);
      return {
        items: r.rows.map((x) => {
          const ended = Number(x.ended), renewed = Number(x.renewed);
          return { month: x.month, ended, renewed, lapsed: Math.max(0, ended - renewed), renewalRate: ended ? round2(renewed / ended) : null, newMembers: Number(x.new_m), activeAtEnd: Number(x.active) };
        }),
        avgMonthsStayed: stay.rows[0]?.avg == null ? null : round2(Number(stay.rows[0].avg)),
      };
    },
  );

  // ------------------------------------------------------------- heatmap
  app.get(
    "/gyms/:gymId/reports/heatmap",
    {
      schema: {
        tags: ["gym reports"], summary: "Visits by weekday (0 = Sunday) and hour over the last N days", params: GymParams,
        querystring: z.object({ days: z.coerce.number().int().min(7).max(180).default(30), branchId: Uuid.optional() }),
        response: { 200: z.object({ days: z.number(), max: z.number(), cells: z.array(z.object({ weekday: z.number(), hour: z.number(), visits: z.number() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const scope = req.authz.requireScope("reports.read", gymId);
      const b = req.query.branchId;
      if (b && !scope.all && !scope.branchIds.includes(b)) throw forbidden();
      const branchFilter = b ? sql`and branch_id = ${b}` : scope.all ? sql`` : sql`and branch_id = any(${scope.branchIds}::uuid[])`;
      const r = await sql<{ wd: number; h: number; n: string }>`
        select extract(dow from created_at at time zone 'Africa/Cairo')::int as wd, extract(hour from created_at at time zone 'Africa/Cairo')::int as h, count(*) as n
          from check_ins where gym_id = ${gymId} and result = 'ok' and created_at > now() - make_interval(days => ${req.query.days}) ${branchFilter}
         group by 1, 2`.execute(db);
      const cells = r.rows.map((x) => ({ weekday: x.wd, hour: x.h, visits: Number(x.n) }));
      return { days: req.query.days, max: cells.reduce((m, c) => Math.max(m, c.visits), 0), cells };
    },
  );

  // ---------------------------------------------------------- staff sales
  app.get(
    "/gyms/:gymId/reports/staff",
    {
      schema: {
        tags: ["gym reports"], summary: "What each person took in and sold this month", params: GymParams, querystring: z.object({ month: Month.optional() }),
        response: {
          200: z.object({
            month: z.string(),
            items: z.array(z.object({ userId: z.string().nullable(), name: z.string().nullable(), received: z.number(), payments: z.number(), memberships: z.number(), newMembers: z.number(), ptSold: z.number(), leadsWon: z.number() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      owner(req, gymId);
      const month = req.query.month ?? today().slice(0, 7);
      const r = await sql<{ uid: string | null; name: string | null; received: string; payments: string; memberships: string; new_m: string; pt: string; won: string }>`
        with p as (select received_by as uid, sum(amount) as received, count(*) as payments from gym_payments
                    where gym_id = ${gymId} and method <> 'online' and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
             m as (select created_by as uid, count(*) as memberships from memberships
                    where gym_id = ${gymId} and status <> 'cancelled' and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
             n as (select created_by as uid, count(*) as new_m from gym_members
                    where gym_id = ${gymId} and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
             t as (select created_by as uid, count(*) as pt from gym_pt_subscriptions
                    where gym_id = ${gymId} and status <> 'cancelled' and to_char(created_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
             w as (select assigned_to as uid, count(*) as won from gym_leads
                    where gym_id = ${gymId} and status = 'won' and to_char(updated_at at time zone 'Africa/Cairo', 'YYYY-MM') = ${month} group by 1),
             u as (select uid from p union select uid from m union select uid from n union select uid from t union select uid from w)
        select u.uid, pr.display_name as name, coalesce(p.received, 0) as received, coalesce(p.payments, 0) as payments, coalesce(m.memberships, 0) as memberships,
               coalesce(n.new_m, 0) as new_m, coalesce(t.pt, 0) as pt, coalesce(w.won, 0) as won
          from u left join p on p.uid is not distinct from u.uid left join m on m.uid is not distinct from u.uid left join n on n.uid is not distinct from u.uid
          left join t on t.uid is not distinct from u.uid left join w on w.uid is not distinct from u.uid left join profiles pr on pr.user_id = u.uid
         where u.uid is not null
         order by 3 desc`.execute(db);
      return {
        month,
        items: r.rows.map((x) => ({
          userId: x.uid, name: x.name, received: round2(Number(x.received)), payments: Number(x.payments), memberships: Number(x.memberships), newMembers: Number(x.new_m),
          ptSold: Number(x.pt), leadsWon: Number(x.won),
        })),
      };
    },
  );

  // ------------------------------------------------------------- exports
  app.post(
    "/gyms/:gymId/reports/export",
    {
      schema: {
        tags: ["gym reports"], summary: "A link (valid 10 minutes) to a month of payments, expenses, visits, staff attendance or payroll as Excel", params: GymParams,
        body: z.object({ kind: z.enum(EXPORT_KINDS), month: Month }),
        response: { 200: z.object({ url: z.string(), expiresAt: z.date() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      const { kind, month } = req.body;
      if (kind === "payroll") req.authz.require("payroll.manage", gymId);
      else owner(req, gymId);
      const exp = Math.floor(Date.now() / 1000) + EXPORT_TTL_S;
      await db.transaction().execute((tx) => audit(tx, req.auditCtx, { action: "report.exported", entityType: "gym", entityId: gymId, gymId, after: { kind, month } }));
      return { url: `${baseUrl(req, publicApiUrl)}/x/report/${gymId}/${kind}/${month}/${exp}/${sig(qrSecret, `xr:${gymId}:${kind}:${month}:${exp}`)}/${kind}-${month}.xlsx`, expiresAt: new Date(exp * 1000) };
    },
  );

  // ------------------------------------------------------- setup wizard
  const Step = z.object({ key: z.string(), done: z.boolean(), count: z.number(), optional: z.boolean() });
  app.get(
    "/gyms/:gymId/setup",
    {
      schema: {
        tags: ["gym reports"], summary: "What's left to set up the gym: branch location and photos, plans, members, team, classes, PT", params: GymParams,
        response: { 200: z.object({ steps: z.array(Step), done: z.number(), total: z.number() }), ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("gym.read", gymId);
      const n = await sql<{ located: string; photos: string; plans: string; members: string; staff: string; classes: string; pt: string; offers: string }>`
        select (select count(*) from gym_branches where gym_id = ${gymId} and status = 'active' and latitude is not null) as located,
               (select count(*) from gym_branches where gym_id = ${gymId} and status = 'active' and cardinality(photo_urls) > 0) as photos,
               (select count(*) from membership_plans where gym_id = ${gymId} and status = 'active') as plans,
               (select count(*) from gym_members where gym_id = ${gymId} and status <> 'removed') as members,
               (select count(distinct user_id) from user_roles where gym_id = ${gymId} and role_code <> 'gym_owner') as staff,
               (select count(*) from gym_classes where gym_id = ${gymId} and status = 'active') as classes,
               (select count(*) from gym_pt_packages where gym_id = ${gymId} and status = 'active') as pt,
               (select count(*) from gym_offers where gym_id = ${gymId} and status = 'active') as offers`.execute(db);
      const x = n.rows[0]!;
      const steps = [
        { key: "location", count: Number(x.located), optional: false },
        { key: "plans", count: Number(x.plans), optional: false },
        { key: "members", count: Number(x.members), optional: false },
        { key: "team", count: Number(x.staff), optional: false },
        { key: "photos", count: Number(x.photos), optional: true },
        { key: "classes", count: Number(x.classes), optional: true },
        { key: "pt", count: Number(x.pt), optional: true },
        { key: "offers", count: Number(x.offers), optional: true },
      ].map((s) => ({ ...s, done: s.count > 0 }));
      const required = steps.filter((s) => !s.optional);
      return { steps, done: required.filter((s) => s.done).length, total: required.length };
    },
  );

  app.post(
    "/gyms/:gymId/plans/starter",
    {
      schema: {
        tags: ["gym reports"], summary: "Make the usual 1, 3, 6 and 12 month plans from the monthly price (longer ones a bit cheaper per month)", params: GymParams,
        body: z.object({ monthlyPrice: z.number().min(1).max(100_000) }),
        response: { 201: z.object({ created: z.number() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("plan.manage", gymId);
      const p = req.body.monthlyPrice;
      const has = await db.selectFrom("membership_plans").select("id").where("gym_id", "=", gymId).where("status", "=", "active").executeTakeFirst();
      if (has) throw conflict("This gym already has plans");
      const round5 = (v: number) => Math.round(v / 5) * 5;
      const plans = [
        { name_en: "1 month", name_ar: "شهر", duration_days: 30, price: round5(p), max_freeze_days: 0 },
        { name_en: "3 months", name_ar: "٣ شهور", duration_days: 90, price: round5(p * 3 * 0.9), max_freeze_days: 7 },
        { name_en: "6 months", name_ar: "٦ شهور", duration_days: 180, price: round5(p * 6 * 0.8), max_freeze_days: 14 },
        { name_en: "12 months", name_ar: "سنة", duration_days: 365, price: round5(p * 12 * 0.7), max_freeze_days: 30 },
      ];
      await db.transaction().execute(async (tx) => {
        await tx.insertInto("membership_plans").values(plans.map((x) => ({ ...x, gym_id: gymId }))).execute();
        await audit(tx, req.auditCtx, { action: "plan.starter_created", entityType: "gym", entityId: gymId, gymId, after: { monthlyPrice: p } });
      });
      return reply.code(201).send({ created: plans.length });
    },
  );
};

// ---------------------------------------------------------------- Excel
type Cell = { value: string | number; type?: StringConstructor | NumberConstructor };
const s = (v: unknown): Cell => ({ value: v == null ? "" : String(v) });
const n = (v: unknown): Cell => ({ value: v == null ? 0 : Number(v), type: Number });
const head = (cols: string[]): Cell[] => cols.map((c) => ({ value: c, fontWeight: "bold" }) as Cell);
const cairo = (d: Date | string | null) => (d ? new Date(d).toLocaleString("en-GB", { timeZone: "Africa/Cairo", hour12: false }).replace(",", "") : "");
const METHOD_AR: Record<string, string> = { cash: "كاش", card: "فيزا", wallet: "محفظة", bank_transfer: "تحويل", online: "أونلاين" };

async function exportRows(db: Db, gymId: string, kind: ExportKind, month: string): Promise<Cell[][]> {
  switch (kind) {
    case "payments": {
      const r = await db.selectFrom("gym_payments as gp").leftJoin("gym_members as gm", "gm.id", "gp.member_id").leftJoin("memberships as m", "m.id", "gp.membership_id")
        .leftJoin("membership_plans as p", "p.id", "m.plan_id").leftJoin("gym_pt_subscriptions as pt", "pt.id", "gp.pt_subscription_id")
        .leftJoin("gym_branches as b", "b.id", "gp.branch_id").leftJoin("profiles as pr", "pr.user_id", "gp.received_by")
        .select(["gp.receipt_no", "gp.created_at", "gm.full_name", "gm.phone", "p.name_ar as plan", "pt.name_ar as pt", "gp.amount", "gp.method", "b.name as branch", "pr.display_name as by", "gp.note"])
        .where("gp.gym_id", "=", gymId).where(inMonth("gp.created_at", month)).orderBy("gp.created_at").execute();
      return [head(["رقم الإيصال", "الوقت", "العضو", "الموبايل", "عن", "المبلغ", "الطريقة", "الفرع", "استلم", "ملاحظة"]),
        ...r.map((x) => [n(x.receipt_no), s(cairo(x.created_at)), s(x.full_name), s(x.phone), s(x.plan ?? (x.pt ? `تدريب شخصي: ${x.pt}` : "")), n(x.amount), s(METHOD_AR[x.method] ?? x.method), s(x.branch), s(x.by), s(x.note)])];
    }
    case "expenses": {
      const r = await db.selectFrom("gym_expenses as e").leftJoin("gym_branches as b", "b.id", "e.branch_id").leftJoin("profiles as pr", "pr.user_id", "e.created_by")
        .select(["e.spent_on", "e.category", "e.amount", "e.method", "e.note", "b.name as branch", "pr.display_name as by", "e.voided_at"])
        .where("e.gym_id", "=", gymId).where(sql<boolean>`to_char(e.spent_on, 'YYYY-MM') = ${month}`).orderBy("e.spent_on").execute();
      return [head(["اليوم", "البند", "المبلغ", "الطريقة", "ملاحظة", "الفرع", "سجّله", "ملغي"]),
        ...r.map((x) => [s(x.spent_on), s(x.category), n(x.amount), s(METHOD_AR[x.method] ?? x.method), s(x.note), s(x.branch), s(x.by), s(x.voided_at ? "ملغي" : "")])];
    }
    case "checkins": {
      const r = await db.selectFrom("check_ins as c").leftJoin("gym_members as gm", "gm.id", "c.member_id").leftJoin("gym_branches as b", "b.id", "c.branch_id")
        .select(["c.created_at", "gm.full_name", "gm.phone", "b.name as branch", "c.method", "c.result"])
        .where("c.gym_id", "=", gymId).where(inMonth("c.created_at", month)).orderBy("c.created_at").limit(50_000).execute();
      return [head(["الوقت", "العضو", "الموبايل", "الفرع", "الطريقة", "النتيجة"]),
        ...r.map((x) => [s(cairo(x.created_at)), s(x.full_name), s(x.phone), s(x.branch), s(x.method), s(x.result)])];
    }
    case "attendance": {
      const r = await db.selectFrom("gym_staff_attendance as a").leftJoin("profiles as pr", "pr.user_id", "a.user_id").leftJoin("gym_branches as b", "b.id", "a.branch_id")
        .select(["pr.display_name as name", "a.clock_in", "a.clock_out", "a.late_min", "a.method", "b.name as branch", "a.note"])
        .where("a.gym_id", "=", gymId).where(inMonth("a.clock_in", month)).orderBy("a.clock_in").execute();
      return [head(["الموظف", "دخل", "خرج", "الساعات", "تأخير (دقيقة)", "الطريقة", "الفرع", "ملاحظة"]),
        ...r.map((x) => [s(x.name), s(cairo(x.clock_in)), s(cairo(x.clock_out)),
          n(x.clock_out ? round2((new Date(x.clock_out).getTime() - new Date(x.clock_in).getTime()) / 3_600_000) : 0), n(x.late_min), s(x.method === "manual" ? "يدوي" : "الأبلكيشن"), s(x.branch), s(x.note)])];
    }
    case "payroll": {
      const r = await payroll(db, gymId, month, localDate());
      return [head(["الموظف", "المرتب الثابت", "الساعات", "أجر الساعات", "جلسات PT", "عمولة PT", "حصص", "أجر الحصص", "مكافآت", "خصومات", "سلف", "الصافي", "اتصرف"]),
        ...r.map((x) => [s(x.name), n(x.monthlySalary), n(round2(x.minutes / 60)), n(x.hoursPay), n(x.ptSessions), n(x.ptCommission), n(x.classesTaught), n(x.classPay),
          n(x.bonuses), n(x.deductions), n(x.advances), n(x.total), s(x.paid ? "نعم" : "")])];
    }
  }
}

export const publicReportRoutes: FastifyPluginAsync<{ db: Db; qrSecret: string }> = async (app, { db, qrSecret }) => {
  app.get<{ Params: { gymId: string; kind: string; month: string; exp: string; sig: string; file: string } }>(
    "/x/report/:gymId/:kind/:month/:exp/:sig/:file",
    { schema: { hide: true } },
    async (req, reply) => {
      const { gymId, kind, month, exp, sig: given } = req.params;
      if (!/^[0-9a-f-]{36}$/.test(gymId) || !(EXPORT_KINDS as readonly string[]).includes(kind) || !/^\d{4}-\d{2}$/.test(month) || !/^\d{10}$/.test(exp)
        || !sigOk(qrSecret, `xr:${gymId}:${kind}:${month}:${exp}`, given)) return reply.code(404).type("text/plain").send("Not found");
      if (Number(exp) * 1000 < Date.now()) return reply.code(410).type("text/plain; charset=utf-8").send("انتهت صلاحية الرابط، صدّر تاني من التطبيق.");
      const rows = await exportRows(db, gymId, kind as ExportKind, month);
      const buf = await writeXlsxFile(rows as never, { rightToLeft: true, columns: rows[0]!.map(() => ({ width: 16 })) } as never).toBuffer();
      return reply
        .type("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
        .header("content-disposition", `attachment; filename="${kind}-${month}.xlsx"`)
        .header("cache-control", "no-store")
        .send(buf);
    },
  );
};
