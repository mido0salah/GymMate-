import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { MIN_REPORT_GROUP, currentContract, grantCorporateCredits, periodOf, revokeCorporateCredits, seatsTaken } from "../services/corporate.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";

// Corporate wellness: a company buys GymMate Pass seats for its employees.
// GymMate (platform billing admins) sets up the company, its contract and its
// invoices; company managers invite employees and see totals only.

const Phone = z.string().regex(/^\+\d{8,15}$/);
const Contact = z.object({ email: z.string().trim().email().max(120).optional(), phone: Phone.optional() })
  .refine((b) => !!b.email !== !!b.phone, { message: "Give exactly one of email or phone" });

const AccountIn = z.object({
  name: z.string().trim().min(2).max(80), contactName: z.string().trim().max(80).default(""),
  contactPhone: Phone.nullable().default(null), contactEmail: z.string().trim().email().max(120).nullable().default(null),
});
const AccountOut = z.object({ id: z.string(), name: z.string(), contactName: z.string(), contactPhone: z.string().nullable(), contactEmail: z.string().nullable(), status: z.string(), createdAt: z.date() });
type AccountRow = { id: string; name: string; contact_name: string; contact_phone: string | null; contact_email: string | null; status: string; created_at: Date };
const toAccount = (a: AccountRow) => ({ id: a.id, name: a.name, contactName: a.contact_name, contactPhone: a.contact_phone, contactEmail: a.contact_email, status: a.status, createdAt: a.created_at });

const ContractOut = z.object({
  id: z.string(), planId: z.string(), planNameEn: z.string(), planNameAr: z.string(), creditsPerPeriod: z.number(), periodDays: z.number(),
  seats: z.number(), pricePerSeat: z.number(), startsOn: z.string(), endsOn: z.string(), status: z.string(), note: z.string(), current: z.boolean(),
});
const InvoiceOut = z.object({
  id: z.string(), contractId: z.string(), periodStart: z.string(), periodEnd: z.string(), seats: z.number(), amount: z.number(), dueOn: z.string(),
  status: z.string(), overdue: z.boolean(), paidAt: z.date().nullable(), method: z.string().nullable(), reference: z.string().nullable(),
});
type InvoiceRow = {
  id: string; contract_id: string; period_start: string; period_end: string; seats: number; amount: string; due_on: string; status: string;
  paid_at: Date | null; method: string | null; reference: string | null;
};
const toInvoice = (i: InvoiceRow, today: string) => ({
  id: i.id, contractId: i.contract_id, periodStart: i.period_start, periodEnd: i.period_end, seats: i.seats, amount: Number(i.amount), dueOn: i.due_on,
  status: i.status, overdue: i.status === "due" && i.due_on < today, paidAt: i.paid_at, method: i.method, reference: i.reference,
});
const EmployeeOut = z.object({
  id: z.string(), fullName: z.string(), email: z.string().nullable(), phone: z.string().nullable(), status: z.string(), joinedAt: z.date().nullable(), createdAt: z.date(),
});

const CompanyOut = z.object({
  account: AccountOut,
  managers: z.array(z.object({ userId: z.string(), name: z.string() })),
  contracts: z.array(ContractOut),
  seats: z.object({ total: z.number(), taken: z.number() }),
  employees: z.object({ invited: z.number(), active: z.number(), items: z.array(EmployeeOut) }),
  usage: z.object({
    periodStart: z.string().nullable(), periodEnd: z.string().nullable(),
    hidden: z.boolean().describe(`True when fewer than ${MIN_REPORT_GROUP} employees are active: numbers would point at people`),
    visits: z.number().nullable(), creditsGiven: z.number().nullable(), creditsUsed: z.number().nullable(), employeesVisited: z.number().nullable(),
    allTimeVisits: z.number().nullable(), byGym: z.array(z.object({ gymName: z.string(), visits: z.number() })),
  }),
  invoices: z.array(InvoiceOut),
});

export const corporateRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const C = z.object({ id: Uuid });

  const isManager = async (corporateId: string, userId: string) =>
    !!(await db.selectFrom("corporate_managers").select("user_id").where("corporate_id", "=", corporateId).where("user_id", "=", userId).executeTakeFirst());
  const canAdminRead = (authz: { canPlatform(p: string): boolean }) => authz.canPlatform("platform.billing") || authz.canPlatform("platform.support");

  const managersOf = async (corporateId: string) =>
    (await db.selectFrom("corporate_managers").select("user_id").where("corporate_id", "=", corporateId).execute()).map((m) => m.user_id);

  async function company(corporateId: string) {
    const today = localDate();
    const a = await db.selectFrom("corporate_accounts").selectAll().where("id", "=", corporateId).executeTakeFirst();
    if (!a) throw notFound("Company");
    const managers = await db.selectFrom("corporate_managers as m").leftJoin("profiles as p", "p.user_id", "m.user_id")
      .select(["m.user_id", "p.display_name"]).where("m.corporate_id", "=", corporateId).orderBy("m.created_at").execute();
    const contracts = await db.selectFrom("corporate_contracts as c").innerJoin("pass_plans as p", "p.id", "c.pass_plan_id")
      .select(["c.id", "c.pass_plan_id", "p.name_en", "p.name_ar", "p.credits", "p.duration_days", "c.seats", "c.price_per_seat", "c.starts_on", "c.ends_on", "c.status", "c.note"])
      .where("c.corporate_id", "=", corporateId).orderBy("c.starts_on", "desc").execute();
    const cur = await currentContract(db, corporateId, today);
    const employees = await db.selectFrom("corporate_employees").select(["id", "full_name", "email", "phone", "status", "joined_at", "created_at"])
      .where("corporate_id", "=", corporateId).where("status", "in", ["invited", "active"]).orderBy("full_name").execute();
    const active = employees.filter((e) => e.status === "active").length;
    const hidden = active < MIN_REPORT_GROUP;
    const period = cur ? periodOf(cur, cur.duration_days, today) : null;
    const contractIds = contracts.map((c) => c.id);

    let usage = { visits: null as number | null, creditsGiven: null as number | null, creditsUsed: null as number | null, employeesVisited: null as number | null, allTimeVisits: null as number | null };
    let byGym: { gymName: string; visits: number }[] = [];
    if (!hidden && contractIds.length > 0) {
      const subs = db.selectFrom("pass_subscriptions").select("id").where("corporate_contract_id", "in", contractIds);
      if (cur && period) {
        const s = await db.selectFrom("pass_subscriptions")
          .select([sql<number>`coalesce(sum(credits_total), 0)::int`.as("given"), sql<number>`coalesce(sum(credits_used), 0)::int`.as("used")])
          .where("corporate_contract_id", "=", cur.id).where("starts_on", "=", period.start).executeTakeFirstOrThrow();
        const v = await db.selectFrom("pass_visits")
          .select([sql<number>`count(*)::int`.as("n"), sql<number>`count(distinct user_id)::int`.as("people")])
          .where("subscription_id", "in", subs).where("visited_on", ">=", period.start).where("visited_on", "<=", period.end).executeTakeFirstOrThrow();
        usage = { ...usage, visits: v.n, employeesVisited: v.people, creditsGiven: s.given, creditsUsed: s.used };
      }
      const all = await db.selectFrom("pass_visits").select(sql<number>`count(*)::int`.as("n")).where("subscription_id", "in", subs).executeTakeFirstOrThrow();
      usage.allTimeVisits = all.n;
      byGym = (await db.selectFrom("pass_visits as v").innerJoin("gyms as g", "g.id", "v.gym_id")
        .select(["g.name", sql<number>`count(*)::int`.as("n")]).where("v.subscription_id", "in", subs)
        .groupBy("g.name").orderBy(sql`count(*)`, "desc").limit(10).execute()).map((g) => ({ gymName: g.name, visits: g.n }));
    }
    const invoices = contractIds.length === 0 ? [] : await db.selectFrom("corporate_invoices").selectAll()
      .where("contract_id", "in", contractIds).where("status", "<>", "void").orderBy("period_start", "desc").limit(36).execute();
    return {
      account: toAccount(a),
      managers: managers.map((m) => ({ userId: m.user_id, name: m.display_name ?? "" })),
      contracts: contracts.map((c) => ({
        id: c.id, planId: c.pass_plan_id, planNameEn: c.name_en, planNameAr: c.name_ar, creditsPerPeriod: c.credits, periodDays: c.duration_days, seats: c.seats,
        pricePerSeat: Number(c.price_per_seat), startsOn: c.starts_on, endsOn: c.ends_on, status: c.status, note: c.note, current: c.id === cur?.id,
      })),
      seats: { total: cur?.seats ?? 0, taken: employees.length },
      employees: {
        invited: employees.length - active, active,
        items: employees.map((e) => ({ id: e.id, fullName: e.full_name, email: e.email, phone: e.phone, status: e.status, joinedAt: e.joined_at, createdAt: e.created_at })),
      },
      usage: { periodStart: period?.start ?? null, periodEnd: period?.end ?? null, hidden, ...usage, byGym },
      invoices: invoices.map((i) => toInvoice(i, today)),
    };
  }

  // ------------------------------------------------------------ employee
  app.get(
    "/me/corporate",
    {
      schema: {
        tags: ["corporate"], summary: "Company invitations for me, companies that pay my pass, and companies I manage",
        response: {
          200: z.object({
            invitations: z.array(z.object({ id: z.string(), companyName: z.string(), creditsPerPeriod: z.number().nullable(), periodDays: z.number().nullable() })),
            memberships: z.array(z.object({ id: z.string(), companyName: z.string(), joinedAt: z.date() })),
            manages: z.array(z.object({ id: z.string(), name: z.string() })),
          }),
        },
      },
    },
    async (req) => {
      const today = localDate();
      const me = await db.selectFrom("users").select(["email", "phone"]).where("id", "=", req.user.id).executeTakeFirstOrThrow();
      const rows = await db.selectFrom("corporate_employees as e").innerJoin("corporate_accounts as a", "a.id", "e.corporate_id")
        .select(["e.id", "e.corporate_id", "e.status", "e.joined_at", "a.name"])
        .where("a.status", "=", "active")
        .where((eb) => eb.or([
          eb.and([eb("e.status", "=", "active"), eb("e.user_id", "=", req.user.id)]),
          eb.and([eb("e.status", "=", "invited"), eb.or([
            ...(me.email ? [eb("e.email", "=", me.email.toLowerCase())] : []),
            ...(me.phone ? [eb("e.phone", "=", me.phone)] : []),
            eb("e.user_id", "=", req.user.id),
          ])]),
        ]))
        .orderBy("a.name").execute();
      const invitations = [];
      for (const r of rows.filter((x) => x.status === "invited")) {
        const c = await currentContract(db, r.corporate_id, today);
        invitations.push({ id: r.id, companyName: r.name, creditsPerPeriod: c?.credits ?? null, periodDays: c?.duration_days ?? null });
      }
      const manages = await db.selectFrom("corporate_managers as m").innerJoin("corporate_accounts as a", "a.id", "m.corporate_id")
        .select(["a.id", "a.name"]).where("m.user_id", "=", req.user.id).orderBy("a.name").execute();
      return {
        invitations,
        memberships: rows.filter((x) => x.status === "active").map((r) => ({ id: r.id, companyName: r.name, joinedAt: r.joined_at! })),
        manages,
      };
    },
  );

  app.post(
    "/me/corporate/invitations/:id",
    {
      schema: {
        tags: ["corporate"], summary: "Accept or decline a company's invitation",
        description: "Accepting links your account and gives you this period's credits. The company sees only totals, never your visits.",
        params: C, body: z.object({ accept: z.boolean() }), response: { 200: z.object({ status: z.string() }), ...errorResponses },
      },
    },
    async (req) => {
      const today = localDate();
      const me = await db.selectFrom("users").select(["email", "phone"]).where("id", "=", req.user.id).executeTakeFirstOrThrow();
      return db.transaction().execute(async (tx) => {
        const e = await tx.selectFrom("corporate_employees").selectAll().where("id", "=", req.params.id).forUpdate().executeTakeFirst();
        const mine = e && (e.user_id === req.user.id || (!!e.email && e.email === me.email?.toLowerCase()) || (!!e.phone && e.phone === me.phone));
        if (!e || !mine) throw notFound("Invitation");
        if (e.status !== "invited") throw conflict("This invitation was already answered");
        if (req.body.accept) {
          const dup = await tx.selectFrom("corporate_employees").select("id").where("corporate_id", "=", e.corporate_id).where("user_id", "=", req.user.id)
            .where("status", "=", "active").executeTakeFirst();
          if (dup) throw conflict("You're already on this company's pass");
        }
        const status = req.body.accept ? "active" as const : "declined" as const;
        await tx.updateTable("corporate_employees").set({ status, user_id: req.user.id, ...(req.body.accept && { joined_at: new Date() }) }).where("id", "=", e.id).execute();
        if (req.body.accept) await grantCorporateCredits(tx, req.user.id, today);
        await audit(tx, req.auditCtx, { action: `corporate.employee_${status === "active" ? "joined" : "declined"}`, entityType: "corporate_employee", entityId: e.id });
        return { status };
      });
    },
  );

  // ------------------------------------------------------------- manager
  app.get(
    "/corporate/:id",
    { schema: { tags: ["corporate"], summary: "A company's seats, employees, usage totals and invoices", params: C, response: { 200: CompanyOut, ...errorResponses } } },
    async (req) => {
      if (!(await isManager(req.params.id, req.user.id)) && !canAdminRead(req.authz)) throw forbidden();
      return company(req.params.id);
    },
  );

  app.post(
    "/corporate/:id/employees",
    {
      schema: {
        tags: ["corporate"], summary: "Invite employees by email or phone (up to the contract's seats)",
        description: "People who already have the app get a notification; others see the invitation once they sign up with that email or phone.",
        params: C,
        body: z.object({ employees: z.array(z.object({ fullName: z.string().trim().min(2).max(80), email: z.string().trim().email().max(120).optional(), phone: Phone.optional() })).min(1).max(500) }),
        response: { 200: z.object({ added: z.number(), skipped: z.array(z.object({ row: z.number(), reason: z.string() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const corporateId = req.params.id;
      if (!(await isManager(corporateId, req.user.id))) throw forbidden();
      const today = localDate();
      return db.transaction().execute(async (tx) => {
        const a = await tx.selectFrom("corporate_accounts").select(["name", "status"]).where("id", "=", corporateId).forUpdate().executeTakeFirstOrThrow();
        if (a.status !== "active") throw conflict("This company account is not active");
        const c = await currentContract(tx, corporateId, today);
        if (!c) throw conflict("No contract is running today");
        let free = c.seats - (await seatsTaken(tx, corporateId));
        const skipped: { row: number; reason: string }[] = [];
        let added = 0;
        for (const [i, e] of req.body.employees.entries()) {
          if (!!e.email === !!e.phone) { skipped.push({ row: i + 1, reason: "Give exactly one of email or phone" }); continue; }
          const email = e.email?.toLowerCase() ?? null;
          const taken = await tx.selectFrom("corporate_employees").select("id").where("corporate_id", "=", corporateId).where("status", "in", ["invited", "active"])
            .where(email ? "email" : "phone", "=", (email ?? e.phone)!).executeTakeFirst();
          if (taken) { skipped.push({ row: i + 1, reason: "Already invited" }); continue; }
          const user = await tx.selectFrom("users").select("id").where("status", "=", "active").where(email ? "email" : "phone", "=", (email ?? e.phone)!).executeTakeFirst();
          if (user) {
            const already = await tx.selectFrom("corporate_employees").select("id").where("corporate_id", "=", corporateId).where("user_id", "=", user.id)
              .where("status", "in", ["invited", "active"]).executeTakeFirst();
            if (already) { skipped.push({ row: i + 1, reason: "Already invited" }); continue; }
          }
          if (free <= 0) { skipped.push({ row: i + 1, reason: "No seats left" }); continue; }
          const row = await tx.insertInto("corporate_employees").values({
            corporate_id: corporateId, full_name: e.fullName, email, phone: email ? null : e.phone!, invited_by: req.user.id,
          }).returning("id").executeTakeFirstOrThrow();
          if (user) {
            await notify(tx, user.id, {
              type: "corporate.invited", titleEn: `${a.name} added you to GymMate Pass`, titleAr: `${a.name} ضافتك على GymMate Pass`,
              bodyEn: `${c.credits} credits every ${c.duration_days} days, paid by your company`, bodyAr: `${c.credits} كريدت كل ${c.duration_days} يوم على حساب الشركة`,
              data: { invitationId: row.id }, dedupeKey: `corporate-invite:${row.id}`,
            });
          }
          free--;
          added++;
        }
        await audit(tx, req.auditCtx, { action: "corporate.employees_invited", entityType: "corporate_account", entityId: corporateId, after: { added, skipped: skipped.length } });
        return { added, skipped };
      });
    },
  );

  app.post(
    "/corporate/:id/employees/:employeeId/remove",
    {
      schema: {
        tags: ["corporate"], summary: "Take an employee off the company pass (their remaining company credits stop today)",
        params: z.object({ id: Uuid, employeeId: Uuid }), response: { 200: EmployeeOut, ...errorResponses },
      },
    },
    async (req) => {
      const { id: corporateId, employeeId } = req.params;
      if (!(await isManager(corporateId, req.user.id)) && !req.authz.canPlatform("platform.billing")) throw forbidden();
      const today = localDate();
      return db.transaction().execute(async (tx) => {
        const e = await tx.selectFrom("corporate_employees").selectAll().where("id", "=", employeeId).where("corporate_id", "=", corporateId).forUpdate().executeTakeFirst();
        if (!e) throw notFound("Employee");
        if (e.status !== "invited" && e.status !== "active") throw conflict("Already off the pass");
        const r = await tx.updateTable("corporate_employees").set({ status: "removed", removed_at: new Date() }).where("id", "=", e.id).returningAll().executeTakeFirstOrThrow();
        if (e.user_id && e.status === "active") {
          const ids = (await tx.selectFrom("corporate_contracts").select("id").where("corporate_id", "=", corporateId).execute()).map((c) => c.id);
          await revokeCorporateCredits(tx, { contractIds: ids, userId: e.user_id }, today);
          await notify(tx, e.user_id, {
            type: "corporate.removed", titleEn: "Your company pass has ended", titleAr: "اشتراك الشركة في GymMate Pass خلص",
            bodyEn: "You can still buy your own GymMate Pass", bodyAr: "تقدر تشتري GymMate Pass بنفسك",
          });
        }
        await audit(tx, req.auditCtx, { action: "corporate.employee_removed", entityType: "corporate_employee", entityId: e.id, before: { status: e.status } });
        return { id: r.id, fullName: r.full_name, email: r.email, phone: r.phone, status: r.status, joinedAt: r.joined_at, createdAt: r.created_at };
      });
    },
  );

  // --------------------------------------------------------------- admin
  app.get(
    "/admin/corporate",
    {
      schema: {
        tags: ["admin"], summary: "Corporate accounts with seats, employees and what they owe",
        response: {
          200: z.object({
            items: z.array(AccountOut.extend({ seats: z.number(), activeEmployees: z.number(), invited: z.number(), unpaid: z.number(), overdue: z.boolean(), contractEndsOn: z.string().nullable() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      if (!canAdminRead(req.authz)) throw forbidden();
      const today = localDate();
      const rows = await db.selectFrom("corporate_accounts as a").selectAll("a")
        .select((eb) => [
          eb.selectFrom("corporate_employees as e").select(sql<number>`count(*)::int`.as("n")).whereRef("e.corporate_id", "=", "a.id").where("e.status", "=", "active").as("active_n"),
          eb.selectFrom("corporate_employees as e").select(sql<number>`count(*)::int`.as("n")).whereRef("e.corporate_id", "=", "a.id").where("e.status", "=", "invited").as("invited_n"),
          eb.selectFrom("corporate_invoices as i").innerJoin("corporate_contracts as c", "c.id", "i.contract_id").select(sql<string>`coalesce(sum(i.amount), 0)`.as("s"))
            .whereRef("c.corporate_id", "=", "a.id").where("i.status", "=", "due").as("unpaid"),
          eb.selectFrom("corporate_invoices as i").innerJoin("corporate_contracts as c", "c.id", "i.contract_id").select(sql<boolean>`count(*) > 0`.as("o"))
            .whereRef("c.corporate_id", "=", "a.id").where("i.status", "=", "due").where("i.due_on", "<", today).as("overdue"),
        ])
        .orderBy("a.name").execute();
      const items = [];
      for (const r of rows) {
        const c = await currentContract(db, r.id, today);
        items.push({
          ...toAccount(r), seats: c?.seats ?? 0, activeEmployees: r.active_n ?? 0, invited: r.invited_n ?? 0, unpaid: Number(r.unpaid ?? 0), overdue: Boolean(r.overdue),
          contractEndsOn: c?.ends_on ?? null,
        });
      }
      return { items };
    },
  );

  app.post("/admin/corporate", { schema: { tags: ["admin"], summary: "Add a company", body: AccountIn, response: { 201: AccountOut, ...errorResponses } } }, async (req, reply) => {
    req.authz.requirePlatform("platform.billing");
    const b = req.body;
    const a = await db.insertInto("corporate_accounts").values({
      name: b.name, contact_name: b.contactName, contact_phone: b.contactPhone, contact_email: b.contactEmail?.toLowerCase() ?? null, created_by: req.user.id,
    }).returningAll().executeTakeFirstOrThrow();
    await audit(db, req.auditCtx, { action: "corporate.account_created", entityType: "corporate_account", entityId: a.id, after: b });
    return reply.code(201).send(toAccount(a));
  });

  app.patch(
    "/admin/corporate/:id",
    {
      schema: {
        tags: ["admin"], summary: "Change a company's details or pause / end it (pausing stops new credits; ending also stops running ones)", params: C,
        body: patchOf(AccountIn.extend({ status: z.enum(["active", "paused", "ended"]) })).strict(), response: { 200: AccountOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      const b = req.body;
      return db.transaction().execute(async (tx) => {
        const before = await tx.selectFrom("corporate_accounts").selectAll().where("id", "=", req.params.id).forUpdate().executeTakeFirst();
        if (!before) throw notFound("Company");
        const a = await tx.updateTable("corporate_accounts").set({
          ...(b.name !== undefined && { name: b.name }), ...(b.contactName !== undefined && { contact_name: b.contactName }),
          ...(b.contactPhone !== undefined && { contact_phone: b.contactPhone }), ...(b.contactEmail !== undefined && { contact_email: b.contactEmail?.toLowerCase() ?? null }),
          ...(b.status !== undefined && { status: b.status }),
        }).where("id", "=", before.id).returningAll().executeTakeFirstOrThrow();
        if (b.status === "ended" && before.status !== "ended") {
          const ids = (await tx.selectFrom("corporate_contracts").select("id").where("corporate_id", "=", a.id).execute()).map((c) => c.id);
          await revokeCorporateCredits(tx, { contractIds: ids }, localDate());
        }
        await audit(tx, req.auditCtx, { action: "corporate.account_updated", entityType: "corporate_account", entityId: a.id, before: toAccount(before), after: b });
        return toAccount(a);
      });
    },
  );

  app.post(
    "/admin/corporate/:id/managers",
    {
      schema: {
        tags: ["admin"], summary: "Make an existing GymMate account a manager of the company", params: C, body: Contact,
        response: { 201: z.object({ userId: z.string(), name: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.billing");
      const a = await db.selectFrom("corporate_accounts").select(["id", "name"]).where("id", "=", req.params.id).executeTakeFirst();
      if (!a) throw notFound("Company");
      const { email, phone } = req.body;
      const u = await db.selectFrom("users as u").leftJoin("profiles as p", "p.user_id", "u.id").select(["u.id", "u.status", "p.display_name"])
        .where(email ? "u.email" : "u.phone", "=", email ? email.toLowerCase() : phone!).executeTakeFirst();
      if (!u) throw new ApiError(404, "user_not_registered", "No GymMate account with that email or phone. Ask them to sign up first.");
      if (u.status !== "active") throw forbidden("That account is not active");
      await db.transaction().execute(async (tx) => {
        await tx.insertInto("corporate_managers").values({ corporate_id: a.id, user_id: u.id, added_by: req.user.id }).onConflict((oc) => oc.doNothing()).execute();
        await notify(tx, u.id, {
          type: "corporate.manager_added", titleEn: `You manage ${a.name} on GymMate`, titleAr: `بقيت مسؤول ${a.name} على GymMate`,
          bodyEn: "Invite employees and see your company's pass usage", bodyAr: "ادعي الموظفين وتابع استخدام الشركة للباس", data: { corporateId: a.id },
        });
        await audit(tx, req.auditCtx, { action: "corporate.manager_added", entityType: "corporate_account", entityId: a.id, after: { userId: u.id } });
      });
      return reply.code(201).send({ userId: u.id, name: u.display_name ?? "" });
    },
  );

  app.post(
    "/admin/corporate/:id/managers/:userId/remove",
    { schema: { tags: ["admin"], summary: "Remove a company manager", params: z.object({ id: Uuid, userId: Uuid }), response: { 200: z.object({ ok: z.boolean() }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      const r = await db.deleteFrom("corporate_managers").where("corporate_id", "=", req.params.id).where("user_id", "=", req.params.userId).executeTakeFirst();
      if (Number(r.numDeletedRows) === 0) throw notFound("Manager");
      await audit(db, req.auditCtx, { action: "corporate.manager_removed", entityType: "corporate_account", entityId: req.params.id, before: { userId: req.params.userId } });
      return { ok: true };
    },
  );

  app.post(
    "/admin/corporate/:id/contracts",
    {
      schema: {
        tags: ["admin"], summary: "Add a contract: seats on a pass plan for a date range", params: C,
        body: z.object({
          passPlanId: Uuid, seats: z.number().int().min(1).max(10_000), pricePerSeat: z.number().min(0).max(100_000).multipleOf(0.01),
          startsOn: z.string().date(), endsOn: z.string().date(), note: z.string().trim().max(300).default(""),
        }).refine((b) => b.endsOn >= b.startsOn, { message: "endsOn is before startsOn" }),
        response: { 201: z.object({ id: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.billing");
      const b = req.body;
      const a = await db.selectFrom("corporate_accounts").select("id").where("id", "=", req.params.id).executeTakeFirst();
      if (!a) throw notFound("Company");
      const plan = await db.selectFrom("pass_plans").select("id").where("id", "=", b.passPlanId).executeTakeFirst();
      if (!plan) throw notFound("Pass plan");
      const c = await db.insertInto("corporate_contracts").values({
        corporate_id: a.id, pass_plan_id: plan.id, seats: b.seats, price_per_seat: b.pricePerSeat, starts_on: b.startsOn, ends_on: b.endsOn, note: b.note, created_by: req.user.id,
      }).returning("id").executeTakeFirstOrThrow();
      await audit(db, req.auditCtx, { action: "corporate.contract_created", entityType: "corporate_contract", entityId: c.id, after: b });
      return reply.code(201).send({ id: c.id });
    },
  );

  app.post(
    "/admin/corporate/contracts/:id/cancel",
    {
      schema: {
        tags: ["admin"], summary: "Cancel a contract (running company credits stop today; visits already made stay paid)", params: C,
        body: z.object({ reason: z.string().trim().min(3).max(300) }), response: { 200: z.object({ ok: z.boolean() }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      await db.transaction().execute(async (tx) => {
        const c = await tx.updateTable("corporate_contracts").set({ status: "cancelled" }).where("id", "=", req.params.id).where("status", "=", "active").returning("id").executeTakeFirst();
        if (!c) throw notFound("Active contract");
        await revokeCorporateCredits(tx, { contractIds: [c.id] }, localDate());
        await audit(tx, req.auditCtx, { action: "corporate.contract_cancelled", entityType: "corporate_contract", entityId: c.id, after: { reason: req.body.reason } });
      });
      return { ok: true };
    },
  );

  app.post(
    "/admin/corporate/contracts/:id/invoices",
    {
      schema: {
        tags: ["admin"], summary: "Issue the invoice for a contract period (seats × price per seat)",
        description: "periodStart defaults to the period running today. One invoice per period.",
        params: C, body: z.object({ periodStart: z.string().date().optional(), dueInDays: z.number().int().min(0).max(90).default(14) }),
        response: { 201: InvoiceOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      req.authz.requirePlatform("platform.billing");
      const today = localDate();
      const c = await db.selectFrom("corporate_contracts as c").innerJoin("pass_plans as p", "p.id", "c.pass_plan_id").innerJoin("corporate_accounts as a", "a.id", "c.corporate_id")
        .select(["c.id", "c.corporate_id", "c.seats", "c.price_per_seat", "c.starts_on", "c.ends_on", "c.status", "p.duration_days", "a.name"])
        .where("c.id", "=", req.params.id).executeTakeFirst();
      if (!c) throw notFound("Contract");
      if (c.status !== "active") throw conflict("The contract is cancelled");
      const at = req.body.periodStart ?? (today < c.starts_on ? c.starts_on : today);
      const p = periodOf(c, c.duration_days, at);
      if (!p) throw badRequest("That date is outside the contract");
      if (req.body.periodStart && p.start !== req.body.periodStart) throw badRequest(`Periods start on ${p.start} for that date`);
      const amount = Math.round(c.seats * Number(c.price_per_seat) * 100) / 100;
      const inv = await db.transaction().execute(async (tx) => {
        await sql`select pg_advisory_xact_lock(hashtext(${`corporate-invoice:${c.id}`}))`.execute(tx);
        const has = await tx.selectFrom("corporate_invoices").select("id").where("contract_id", "=", c.id).where("period_start", "=", p.start).where("status", "<>", "void").executeTakeFirst();
        if (has) throw conflict("This period already has an invoice");
        const r = await tx.insertInto("corporate_invoices").values({
          contract_id: c.id, period_start: p.start, period_end: p.end, seats: c.seats, amount, due_on: addDays(today, req.body.dueInDays),
        }).returningAll().executeTakeFirstOrThrow();
        for (const m of await managersOf(c.corporate_id)) {
          await notify(tx, m, {
            type: "corporate.invoice", titleEn: `GymMate invoice for ${c.name}`, titleAr: `فاتورة GymMate لـ ${c.name}`,
            bodyEn: `${amount} EGP for ${p.start} to ${p.end}, due ${r.due_on}`, bodyAr: `${amount} جنيه من ${p.start} لـ ${p.end}، الاستحقاق ${r.due_on}`,
            data: { corporateId: c.corporate_id, invoiceId: r.id }, dedupeKey: `corporate-invoice:${r.id}:${m}`,
          });
        }
        await audit(tx, req.auditCtx, { action: "corporate.invoice_issued", entityType: "corporate_invoice", entityId: r.id, after: { amount, periodStart: p.start } });
        return r;
      });
      return reply.code(201).send(toInvoice(inv, today));
    },
  );

  app.post(
    "/admin/corporate/invoices/:id/pay",
    {
      schema: {
        tags: ["admin"], summary: "Record that the company paid an invoice", params: C,
        body: z.object({ method: z.enum(["cash", "bank_transfer", "wallet", "card", "instapay"]), reference: z.string().trim().max(100).optional() }),
        response: { 200: InvoiceOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      return db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("corporate_invoices").set({ status: "paid", paid_at: new Date(), method: req.body.method, reference: req.body.reference ?? null, recorded_by: req.user.id })
          .where("id", "=", req.params.id).where("status", "=", "due").returningAll().executeTakeFirst();
        if (!r) throw notFound("Unpaid invoice");
        await audit(tx, req.auditCtx, { action: "corporate.invoice_paid", entityType: "corporate_invoice", entityId: r.id, after: req.body });
        return toInvoice(r, localDate());
      });
    },
  );

  app.post(
    "/admin/corporate/invoices/:id/void",
    {
      schema: {
        tags: ["admin"], summary: "Void an unpaid invoice", params: C, body: z.object({ reason: z.string().trim().min(3).max(300) }),
        response: { 200: InvoiceOut, ...errorResponses },
      },
    },
    async (req) => {
      req.authz.requirePlatform("platform.billing");
      return db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("corporate_invoices").set({ status: "void" }).where("id", "=", req.params.id).where("status", "=", "due").returningAll().executeTakeFirst();
        if (!r) throw notFound("Unpaid invoice");
        await audit(tx, req.auditCtx, { action: "corporate.invoice_voided", entityType: "corporate_invoice", entityId: r.id, after: req.body });
        return toInvoice(r, localDate());
      });
    },
  );
};
