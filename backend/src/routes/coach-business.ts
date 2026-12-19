import { z } from "zod";
import { sql, type Kysely } from "kysely";
import type { FastifyPluginAsync } from "fastify";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { publish } from "../lib/events.js";
import { addDays, localDate } from "../services/memberships.js";
import { coachCodeDiscount, notify } from "../services/payments.js";
import { esc, sigOk } from "./gym-finance.js";
import { Uuid, errorResponses } from "./schemas.js";

// The coach's business tools: settings (intake questions, how clients pay),
// the client intake form, discount codes on packages, renewal reminders and
// the public receipt page for payments taken outside the app.

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const ClientParams = z.object({ clientId: Uuid });
const txt = (max: number) => z.string().trim().max(max).optional();

export const IntakeIn = z.object({
  goal: z.enum(["lose_fat", "build_muscle", "tone", "strength", "health", "sport"]).optional(),
  targetWeightKg: z.number().min(30).max(300).optional(),
  injuries: txt(500),
  medical: txt(500),
  experience: z.enum(["none", "beginner", "intermediate", "advanced"]).optional(),
  daysPerWeek: z.number().int().min(1).max(7).optional(),
  sessionMinutes: z.number().int().min(15).max(240).optional(),
  place: z.enum(["gym", "home", "both"]).optional(),
  equipment: txt(300),
  bestTime: z.enum(["morning", "afternoon", "evening", "night", "varies"]).optional(),
  mealsPerDay: z.number().int().min(1).max(8).optional(),
  foodsAvoided: txt(300),
  foodBudget: z.enum(["low", "medium", "high"]).optional(),
  sleepHours: z.number().min(0).max(16).optional(),
  job: txt(120),
  notes: txt(1000),
  custom: z.array(z.object({ question: z.string().trim().min(1).max(200), answer: z.string().trim().max(1000) })).max(10).default([]),
});

const CodeOut = z.object({
  id: z.string(), code: z.string(), kind: z.enum(["percent", "amount"]), value: z.number(), packageIds: z.array(z.string()), endsOn: z.string().nullable(),
  maxUses: z.number().nullable(), uses: z.number(), status: z.string(), createdAt: z.date(),
});
const toCode = (c: { id: string; code: string; kind: "percent" | "amount"; value: string; package_ids: string[]; ends_on: string | null; max_uses: number | null; uses: number; status: string; created_at: Date }) => ({
  id: c.id, code: c.code, kind: c.kind, value: Number(c.value), packageIds: c.package_ids, endsOn: c.ends_on, maxUses: c.max_uses, uses: c.uses, status: c.status, createdAt: c.created_at,
});

/** Paid-until per open coaching link: the later of app subscriptions and payments recorded by the coach. */
async function paidUntilByLink(db: Kysely<DB>, where: { coachId?: string; clientId?: string }) {
  const r = await sql<{ link_id: string; coach_user_id: string; client_user_id: string; until: string | null; from_app: boolean; name: string; coach_name: string; instructions: string }>`
    SELECT l.id AS link_id, l.coach_user_id, l.client_user_id,
           greatest(s.until, p.until)::text AS until, coalesce(s.until >= p.until OR p.until IS NULL, false) AS from_app,
           coalesce(nullif(pr.display_name, ''), 'عميل') AS name, cp.display_name AS coach_name, cp.payment_instructions AS instructions
      FROM coach_clients l
      JOIN coach_profiles cp ON cp.user_id = l.coach_user_id
      LEFT JOIN profiles pr ON pr.user_id = l.client_user_id
      LEFT JOIN LATERAL (SELECT max(ends_on) AS until FROM coach_subscriptions WHERE coach_client_id = l.id AND status IN ('active', 'ended')) s ON true
      LEFT JOIN LATERAL (SELECT max(covers_to) AS until FROM coach_client_payments WHERE coach_user_id = l.coach_user_id AND client_user_id = l.client_user_id AND voided_at IS NULL) p ON true
     WHERE l.status = 'active'
       ${where.coachId ? sql`AND l.coach_user_id = ${where.coachId}` : sql``}
       ${where.clientId ? sql`AND l.client_user_id = ${where.clientId}` : sql``}`.execute(db);
  return r.rows;
}

/**
 * Renewal reminders. Three days before a client's paid period ends, the
 * client (for payments taken outside the app; the app's own subscriptions
 * already remind them) and the coach are told; the day after it ends, the
 * coach is told. Each goes once.
 */
export async function runCoachJobs(db: Kysely<DB>, today = localDate()) {
  const rows = await paidUntilByLink(db, {});
  let reminded = 0;
  for (const r of rows) {
    if (!r.until) continue;
    if (r.until === addDays(today, 3)) {
      if (!r.from_app) {
        await notify(db, r.client_user_id, {
          type: "coach.renewal_due", titleEn: "Coaching ends in 3 days", titleAr: "اشتراكك مع الكوتش هيخلص بعد 3 أيام",
          bodyEn: `Renew with ${r.coach_name} to keep going.${r.instructions ? ` ${r.instructions}` : ""}`,
          bodyAr: `جدّد مع ${r.coach_name} عشان تكمّل.${r.instructions ? ` ${r.instructions}` : ""}`,
          data: { linkId: r.link_id }, dedupeKey: `coachpaid:${r.link_id}:${r.until}:client3d`,
        });
      }
      await notify(db, r.coach_user_id, {
        type: "coach.client_renewal_due", titleEn: `${r.name}: renewal in 3 days`, titleAr: `${r.name}: التجديد بعد 3 أيام`,
        bodyEn: `Paid until ${r.until}`, bodyAr: `مدفوع لحد ${r.until}`, data: { clientId: r.client_user_id }, dedupeKey: `coachpaid:${r.link_id}:${r.until}:coach3d`,
      });
      reminded++;
    } else if (r.until === addDays(today, -1)) {
      await notify(db, r.coach_user_id, {
        type: "coach.client_expired", titleEn: `${r.name}'s paid period ended`, titleAr: `اشتراك ${r.name} خلص`,
        bodyEn: "Send a renewal reminder from their page", bodyAr: "ابعتله تذكير تجديد من صفحته", data: { clientId: r.client_user_id }, dedupeKey: `coachpaid:${r.link_id}:${r.until}:ended`,
      });
      reminded++;
    }
  }
  return { reminded };
}

export const coachBusinessRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const coachOnly = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").selectAll().where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };

  // ------------------------------------------------------------ settings
  const SettingsOut = z.object({ intakeQuestions: z.array(z.string()), paymentInstructions: z.string() });
  app.get(
    "/coach/settings",
    { schema: { tags: ["coach business"], summary: "My intake questions and how clients pay me", response: { 200: SettingsOut, ...errorResponses } } },
    async (req) => {
      const p = await coachOnly(req.user.id);
      return { intakeQuestions: p.intake_questions as string[], paymentInstructions: p.payment_instructions };
    },
  );

  app.put(
    "/coach/settings",
    {
      schema: {
        tags: ["coach business"],
        summary: "Set my own intake questions (up to 10) and payment instructions (shown in renewal reminders)",
        body: z.object({ intakeQuestions: z.array(z.string().trim().min(3).max(200)).max(10), paymentInstructions: z.string().trim().max(500) }),
        response: { 200: SettingsOut, ...errorResponses },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const p = await db
        .updateTable("coach_profiles")
        .set({ intake_questions: JSON.stringify(req.body.intakeQuestions), payment_instructions: req.body.paymentInstructions })
        .where("user_id", "=", req.user.id)
        .returningAll()
        .executeTakeFirstOrThrow();
      return { intakeQuestions: p.intake_questions as string[], paymentInstructions: p.payment_instructions };
    },
  );

  // -------------------------------------------------------------- intake
  const IntakeOut = z.object({ answers: IntakeIn.nullable(), submittedAt: z.date().nullable(), updatedAt: z.date().nullable(), questions: z.array(z.string()) });

  app.get(
    "/me/coaches/:linkId/intake",
    { schema: { tags: ["my coaches"], summary: "My intake form for this coach (their questions and my answers)", params: z.object({ linkId: Uuid }), response: { 200: IntakeOut, ...errorResponses } } },
    async (req) => {
      const l = await db
        .selectFrom("coach_clients as l")
        .innerJoin("coach_profiles as cp", "cp.user_id", "l.coach_user_id")
        .select(["l.id", "cp.intake_questions"])
        .where("l.id", "=", req.params.linkId)
        .where("l.client_user_id", "=", req.user.id)
        .where("l.status", "in", ["active", "paused"])
        .executeTakeFirst();
      if (!l) throw notFound("Coach");
      const i = await db.selectFrom("coach_intakes").selectAll().where("coach_client_id", "=", l.id).executeTakeFirst();
      return { answers: (i?.answers as z.infer<typeof IntakeIn>) ?? null, submittedAt: i?.submitted_at ?? null, updatedAt: i?.updated_at ?? null, questions: l.intake_questions as string[] };
    },
  );

  app.put(
    "/me/coaches/:linkId/intake",
    { schema: { tags: ["my coaches"], summary: "Send or update my intake form", params: z.object({ linkId: Uuid }), body: IntakeIn, response: { 200: IntakeOut, ...errorResponses } } },
    async (req) => {
      const l = await db
        .selectFrom("coach_clients as l")
        .innerJoin("coach_profiles as cp", "cp.user_id", "l.coach_user_id")
        .leftJoin("profiles as pr", "pr.user_id", "l.client_user_id")
        .select(["l.id", "l.coach_user_id", "cp.intake_questions", "pr.display_name"])
        .where("l.id", "=", req.params.linkId)
        .where("l.client_user_id", "=", req.user.id)
        .where("l.status", "=", "active")
        .executeTakeFirst();
      if (!l) throw notFound("Coach");
      const answers = JSON.stringify(req.body);
      const row = await db.transaction().execute(async (tx) => {
        const r = await tx
          .insertInto("coach_intakes")
          .values({ coach_client_id: l.id, answers })
          .onConflict((oc) => oc.column("coach_client_id").doUpdateSet({ answers }))
          .returningAll()
          .executeTakeFirstOrThrow();
        const first = r.submitted_at.getTime() === r.updated_at.getTime();
        const name = l.display_name || "عميل";
        await notify(tx, l.coach_user_id, {
          type: "coach.intake_submitted", titleEn: first ? `${name} filled in the intake form` : `${name} updated the intake form`,
          titleAr: first ? `${name} ملا فورم البيانات` : `${name} عدّل فورم البيانات`, data: { clientId: req.user.id }, dedupeKey: `intake:${l.id}:${r.updated_at.toISOString().slice(0, 13)}`,
        });
        await publish(tx, { type: "coach.intake_submitted", userIds: [l.coach_user_id], clientId: req.user.id });
        return r;
      });
      return { answers: row.answers as z.infer<typeof IntakeIn>, submittedAt: row.submitted_at, updatedAt: row.updated_at, questions: l.intake_questions as string[] };
    },
  );

  app.get(
    "/coach/clients/:clientId/intake",
    { schema: { tags: ["coach business"], summary: "A client's intake form (latest)", params: ClientParams, response: { 200: IntakeOut, ...errorResponses } } },
    async (req) => {
      const coach = await coachOnly(req.user.id);
      const open = await db.selectFrom("coach_clients").select("id").where("coach_user_id", "=", req.user.id).where("client_user_id", "=", req.params.clientId)
        .where("status", "in", ["active", "paused"]).executeTakeFirst();
      if (!open) throw notFound("Client");
      const i = await db
        .selectFrom("coach_intakes as i")
        .innerJoin("coach_clients as l", "l.id", "i.coach_client_id")
        .selectAll("i")
        .where("l.coach_user_id", "=", req.user.id)
        .where("l.client_user_id", "=", req.params.clientId)
        .orderBy("i.updated_at", "desc")
        .executeTakeFirst();
      return { answers: (i?.answers as z.infer<typeof IntakeIn>) ?? null, submittedAt: i?.submitted_at ?? null, updatedAt: i?.updated_at ?? null, questions: coach.intake_questions as string[] };
    },
  );

  // ----------------------------------------------------- discount codes
  app.get(
    "/coach/discount-codes",
    { schema: { tags: ["coach business"], querystring: z.object({ all: z.coerce.boolean().default(false) }), response: { 200: z.object({ items: z.array(CodeOut) }), ...errorResponses } } },
    async (req) => {
      await coachOnly(req.user.id);
      let q = db.selectFrom("coach_discount_codes").selectAll().where("coach_user_id", "=", req.user.id);
      if (!req.query.all) q = q.where("status", "=", "active");
      return { items: (await q.orderBy("created_at", "desc").limit(200).execute()).map(toCode) };
    },
  );

  app.post(
    "/coach/discount-codes",
    {
      schema: {
        tags: ["coach business"],
        summary: "Create a discount code for my packages",
        body: z
          .object({
            code: z.string().trim().toUpperCase().regex(/^[A-Z0-9]{3,20}$/, "3 to 20 letters or digits"),
            kind: z.enum(["percent", "amount"]),
            value: z.number().positive().max(100_000).multipleOf(0.01),
            packageIds: z.array(Uuid).max(10).default([]),
            endsOn: DateStr.nullable().default(null),
            maxUses: z.number().int().min(1).max(100_000).nullable().default(null),
          })
          .refine((b) => b.kind !== "percent" || b.value <= 90, { message: "A percent code can take off up to 90%" }),
        response: { 201: CodeOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      const b = req.body;
      if (b.endsOn && b.endsOn < localDate()) throw badRequest("endsOn is in the past");
      if (b.packageIds.length) {
        const mine = await db.selectFrom("coach_packages").select("id").where("coach_user_id", "=", req.user.id).where("id", "in", b.packageIds).execute();
        if (mine.length !== new Set(b.packageIds).size) throw badRequest("Unknown package");
      }
      const row = await db
        .insertInto("coach_discount_codes")
        .values({ coach_user_id: req.user.id, code: b.code, kind: b.kind, value: b.value, package_ids: b.packageIds, ends_on: b.endsOn, max_uses: b.maxUses })
        .onConflict((oc) => oc.columns(["coach_user_id", "code"]).where("status", "=", "active").doNothing())
        .returningAll()
        .executeTakeFirst();
      if (!row) throw conflict("You already have an active code with that name");
      await audit(db, req.auditCtx, { action: "coach.code_created", entityType: "coach_discount_code", entityId: row.id, after: b });
      return reply.code(201).send(toCode(row));
    },
  );

  app.post(
    "/coach/discount-codes/:id/end",
    { schema: { tags: ["coach business"], summary: "Stop a code", params: z.object({ id: Uuid }), response: { 200: CodeOut, ...errorResponses } } },
    async (req) => {
      const row = await db.updateTable("coach_discount_codes").set({ status: "archived" }).where("id", "=", req.params.id).where("coach_user_id", "=", req.user.id).returningAll().executeTakeFirst();
      if (!row) throw notFound("Code");
      return toCode(row);
    },
  );

  app.get(
    "/coaches/:userId/packages/:packageId/quote",
    {
      schema: {
        tags: ["coaches"],
        summary: "The price of a coach's package with a discount code",
        params: z.object({ userId: Uuid, packageId: Uuid }),
        querystring: z.object({ code: z.string().trim().min(3).max(20) }),
        response: { 200: z.object({ code: z.string(), listPrice: z.number(), discount: z.number(), price: z.number() }), ...errorResponses },
      },
      config: { rateLimit: { max: 30, timeWindow: "1 minute" } },
    },
    async (req) => {
      const p = await db
        .selectFrom("coach_packages as p")
        .innerJoin("coach_profiles as c", "c.user_id", "p.coach_user_id")
        .select(["p.id", "p.price"])
        .where("p.id", "=", req.params.packageId)
        .where("p.coach_user_id", "=", req.params.userId)
        .where("p.status", "=", "active")
        .where("c.status", "=", "published")
        .executeTakeFirst();
      if (!p) throw notFound("Package");
      const d = await coachCodeDiscount(db, req.params.userId, p.id, Number(p.price), req.query.code);
      return { code: d.code, listPrice: Number(p.price), discount: d.discount, price: d.price };
    },
  );

  // ------------------------------------------------------ renewal reminder
  app.post(
    "/coach/clients/:clientId/remind-renewal",
    {
      schema: {
        tags: ["coach business"],
        summary: "Send a client a renewal reminder in your chat (with your payment instructions)",
        params: ClientParams,
        body: z.object({ body: z.string().trim().min(1).max(2000).optional() }),
        response: { 200: z.object({ body: z.string() }), ...errorResponses },
      },
      config: { rateLimit: { max: 20, timeWindow: "1 minute" } },
    },
    async (req) => {
      const coach = await coachOnly(req.user.id);
      const [r] = await paidUntilByLink(db, { coachId: req.user.id, clientId: req.params.clientId });
      if (!r) throw notFound("Client");
      const conv = await db
        .selectFrom("conversations as c")
        .innerJoin("conversation_members as m", (j) => j.onRef("m.conversation_id", "=", "c.id").on("m.user_id", "=", req.user.id))
        .select(["c.id", "m.can_write"])
        .where("c.coach_client_id", "=", r.link_id)
        .executeTakeFirst();
      if (!conv?.can_write) throw conflict("The chat with this client is closed");
      const when = r.until ? (r.until < localDate() ? `خلص يوم ${r.until}` : `بيخلص يوم ${r.until}`) : "محتاج يتجدد";
      const body =
        req.body.body ??
        [`أهلاً ${r.name} 👋`, `اشتراكك معايا ${when}.`, coach.payment_instructions ? `للتجديد: ${coach.payment_instructions}` : "ابعتلي لما تحب تجدد.", "مستنيك نكمّل 💪"].join("\n");
      await db.transaction().execute(async (tx) => {
        await tx.insertInto("messages").values({ conversation_id: conv.id, sender_id: req.user.id, client_id: crypto.randomUUID(), body }).execute();
        await tx.updateTable("conversation_members").set({ last_read_at: new Date() }).where("conversation_id", "=", conv.id).where("user_id", "=", req.user.id).execute();
        await notify(tx, req.params.clientId, {
          type: "coach.renewal_due", titleEn: `${coach.display_name}: time to renew`, titleAr: `${coach.display_name}: وقت التجديد`,
          bodyEn: body.slice(0, 140), bodyAr: body.slice(0, 140), data: { conversationId: conv.id },
        });
      });
      return { body };
    },
  );
};

const METHOD_AR: Record<string, string> = { cash: "كاش", instapay: "InstaPay", wallet: "محفظة موبايل", bank_transfer: "تحويل بنكي", other: "أخرى" };

/** The receipt page for a payment a coach recorded, opened from a signed link. */
export const publicCoachRoutes: FastifyPluginAsync<{ db: Db; qrSecret: string }> = async (app, { db, qrSecret }) => {
  app.get<{ Params: { id: string; sig: string } }>("/cr/:id/:sig", { schema: { hide: true } }, async (req, reply) => {
    const { id, sig: given } = req.params;
    if (!/^[0-9a-f-]{36}$/.test(id) || !sigOk(qrSecret, `crcpt:${id}`, given)) return reply.code(404).type("text/plain").send("Not found");
    const p = await db
      .selectFrom("coach_client_payments as p")
      .innerJoin("coach_profiles as c", "c.user_id", "p.coach_user_id")
      .leftJoin("profiles as pr", "pr.user_id", "p.client_user_id")
      .select(["p.receipt_no", "p.amount", "p.method", "p.paid_on", "p.covers_from", "p.covers_to", "p.note", "p.voided_at", "c.display_name as coach", "pr.display_name as client"])
      .where("p.id", "=", id)
      .executeTakeFirst();
    if (!p) return reply.code(404).type("text/plain").send("Not found");
    const egp = (n: string | number) => `${Number(n).toLocaleString("ar-EG", { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ج.م`;
    const rows: [string, string][] = [
      ["التاريخ", p.paid_on], ...(p.client ? [["العميل", p.client] as [string, string]] : []), ["مدة التدريب", `${p.covers_from} ← ${p.covers_to}`],
      ["طريقة الدفع", METHOD_AR[p.method] ?? p.method], ...(p.note ? [["ملاحظة", p.note] as [string, string]] : []),
    ];
    const html = `<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>إيصال ${p.receipt_no ?? ""} - ${esc(p.coach)}</title><style>
body{font-family:system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif;background:#f3f4f6;margin:0;padding:24px;color:#111}
.r{max-width:420px;margin:auto;background:#fff;border-radius:16px;padding:24px;box-shadow:0 2px 12px #0001}
h1{font-size:20px;margin:0}.n{color:#6b7280;font-size:14px;margin-top:4px}.a{font-size:32px;font-weight:700;margin:20px 0;color:#16a34a}.v{color:#dc2626;font-weight:700}
table{width:100%;border-collapse:collapse;font-size:15px}td{padding:8px 0;border-top:1px solid #eee}td:last-child{text-align:left;font-weight:600}
.f{color:#9ca3af;font-size:12px;text-align:center;margin-top:16px}@media print{body{background:#fff}.r{box-shadow:none}}
</style></head><body><div class="r"><h1>الكوتش ${esc(p.coach)}</h1><div class="n">إيصال رقم ${p.receipt_no ?? "-"}</div>${p.voided_at ? '<div class="v">الإيصال ده اتلغى</div>' : ""}<div class="a">${egp(p.amount)}</div>
<table>${rows.map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join("")}</table><div class="f">GymMate</div></div></body></html>`;
    return reply.type("text/html; charset=utf-8").header("cache-control", "private, max-age=300").header("x-robots-tag", "noindex").send(html);
  });
};
