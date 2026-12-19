import { z } from "zod";
import { sql, type Kysely } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { AutomationKind, DB } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { publish } from "../lib/events.js";
import { weekStartSaturday } from "../services/coaching.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses } from "./schemas.js";

// Coach part 4: keeping clients engaged. Daily habits (water, steps, sleep...)
// the coach sets and the client ticks, and messages the coach writes once that
// the app sends at the right moment (welcome, gone quiet, check-in day,
// every N workouts).

const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const ClientParams = z.object({ clientId: Uuid });
const MAX_HABITS = 10;

const HabitIn = z.object({
  title: z.string().trim().min(2).max(60),
  kind: z.enum(["check", "count"]).default("check"),
  target: z.number().positive().max(100000).default(1),
  unit: z.string().trim().max(20).default(""),
});
const HabitDay = z.object({ date: z.string(), value: z.number(), done: z.boolean() });
const HabitOut = z.object({
  id: z.string(), title: z.string(), kind: z.enum(["check", "count"]), target: z.number(), unit: z.string(), createdAt: z.date(),
  days: z.array(HabitDay), today: z.number(), pct: z.number().nullable(),
});
type HabitRow = { id: string; title: string; kind: "check" | "count"; target: string; unit: string; created_at: Date };

/**
 * Each habit's last `days` days (newest first, never before it was set) and
 * how often it was done. Today counts only once something is logged.
 */
async function withDays(db: Kysely<DB>, habits: HabitRow[], days: number, today = localDate()) {
  if (habits.length === 0) return { items: [], pct: null as number | null };
  const from = addDays(today, -(days - 1));
  const checks = await db.selectFrom("habit_checks").select(["habit_id", "on_date", "value"]).where("habit_id", "in", habits.map((h) => h.id)).where("on_date", ">=", from).execute();
  let done = 0, total = 0;
  const loggedToday = checks.some((c) => c.on_date === today);
  const items = habits.map((h) => {
    const target = h.kind === "check" ? 1 : Number(h.target);
    const start = [from, localDate("Africa/Cairo", h.created_at)].sort().at(-1)!;
    const out: z.infer<typeof HabitDay>[] = [];
    let hd = 0, ht = 0;
    for (let d = today; d >= start; d = addDays(d, -1)) {
      const v = Number(checks.find((c) => c.habit_id === h.id && c.on_date === d)?.value ?? 0);
      const ok = v >= target;
      out.push({ date: d, value: v, done: ok });
      if (d !== today || loggedToday) {
        ht++;
        if (ok) hd++;
      }
    }
    done += hd;
    total += ht;
    return {
      id: h.id, title: h.title, kind: h.kind, target, unit: h.unit, createdAt: h.created_at, days: out, today: out[0]?.value ?? 0,
      pct: ht ? Math.round((hd / ht) * 100) : null,
    };
  });
  return { items, pct: total ? Math.round((done / total) * 100) : null };
}

/** Habit completion over the last 7 days for each of a coach's clients. */
export async function habitAdherence(db: Kysely<DB>, coachId: string, clientIds: string[]) {
  const out = new Map<string, number | null>();
  if (clientIds.length === 0) return out;
  const habits = await db.selectFrom("coach_habits").select(["id", "client_user_id", "title", "kind", "target", "unit", "created_at"])
    .where("coach_user_id", "=", coachId).where("client_user_id", "in", clientIds).where("status", "=", "active").execute();
  for (const id of new Set(habits.map((h) => h.client_user_id))) {
    out.set(id, (await withDays(db, habits.filter((h) => h.client_user_id === id), 7)).pct);
  }
  return out;
}

// ------------------------------------------------------------ automations
const KINDS: AutomationKind[] = ["welcome", "inactive", "checkin_day", "milestone"];
const DEFAULTS: Record<AutomationKind, { param: number; body: string }> = {
  welcome: { param: 0, body: "أهلاً بيك يا {name} 👋 مبسوط إننا هنشتغل سوا. املا فورم البيانات من صفحة الكوتش، وأنا هجهزلك البرنامج ونظام الأكل." },
  inactive: { param: 3, body: "إزيك يا {name}؟ بقالك كام يوم ما اتمرنتش. كل حاجة تمام؟ لو فيه حاجة واقفة قدامك قولّي ونظبطها سوا 💪" },
  checkin_day: { param: 5, body: "صباح الخير يا {name} ☀️ النهارده يوم المتابعة الأسبوعية. ابعتلي وزنك وإحساسك الأسبوع ده من زرار المتابعة." },
  milestone: { param: 10, body: "برافو يا {name} 🔥 كمّلت {count} تمرين معايا. استمر كده!" },
};
const AutomationOut = z.object({
  kind: z.enum(["welcome", "inactive", "checkin_day", "milestone"]), enabled: z.boolean(), param: z.number(), body: z.string(), sentLast30d: z.number(),
});
const PARAM_RANGE: Record<AutomationKind, [number, number]> = { welcome: [0, 0], inactive: [2, 30], checkin_day: [0, 6], milestone: [5, 100] };

const firstName = (n: string) => n.trim().split(/\s+/)[0] || "يا بطل";
const fill = (body: string, vars: Record<string, string | number>) => body.replace(/\{(\w+)\}/g, (m, k: string) => (k in vars ? String(vars[k]) : m));

/** The hour (0–23) in Cairo, so messages don't go out at night. */
const cairoHour = (at: Date) => Number(new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Cairo", hour: "2-digit", hourCycle: "h23" }).format(at));

/**
 * Sends the coaches' automatic messages into each client's chat, as the
 * coach, between 9:00 and 21:00 Cairo time. Each goes once per period: the
 * welcome once per link, "gone quiet" once per quiet spell, the check-in
 * reminder once a week (not if this week's check-in is in), and a milestone
 * once per N workouts.
 */
export async function runCoachAutomations(db: Kysely<DB>, now = new Date()) {
  const hour = cairoHour(now);
  if (hour < 9 || hour >= 21) return { sent: 0 };
  const today = localDate("Africa/Cairo", now);
  const weekday = new Date(`${today}T00:00:00Z`).getUTCDay();
  const rules = await db.selectFrom("coach_automations").selectAll().where("enabled", "=", true).execute();
  if (rules.length === 0) return { sent: 0 };
  const coachIds = [...new Set(rules.map((r) => r.coach_user_id))];
  const links = await sql<{
    link_id: string; coach_user_id: string; client_user_id: string; started_at: Date | null; name: string; conversation_id: string | null;
    last_workout: Date | null; workouts: number; checkin_this_week: boolean;
  }>`
    SELECT l.id AS link_id, l.coach_user_id, l.client_user_id, l.started_at, coalesce(nullif(p.display_name, ''), '') AS name,
           (SELECT c.id FROM conversations c JOIN conversation_members m ON m.conversation_id = c.id AND m.user_id = l.coach_user_id AND m.can_write
             WHERE c.coach_client_id = l.id LIMIT 1) AS conversation_id,
           (SELECT max(started_at) FROM workout_sessions w WHERE w.user_id = l.client_user_id) AS last_workout,
           (SELECT count(*)::int FROM workout_sessions w WHERE w.user_id = l.client_user_id AND w.started_at >= l.started_at AND w.ended_at IS NOT NULL) AS workouts,
           EXISTS (SELECT 1 FROM coach_checkins k WHERE k.coach_client_id = l.id AND k.week_start = ${weekStartSaturday(new Date(`${today}T12:00:00Z`))}) AS checkin_this_week
      FROM coach_clients l
      LEFT JOIN profiles p ON p.user_id = l.client_user_id
     WHERE l.status = 'active' AND l.coach_user_id IN (${sql.join(coachIds)})`.execute(db);

  let sent = 0;
  for (const l of links.rows) {
    if (!l.conversation_id || !l.started_at) continue;
    for (const r of rules.filter((x) => x.coach_user_id === l.coach_user_id)) {
      let key: string | null = null;
      const vars: Record<string, string | number> = { name: firstName(l.name) };
      if (r.kind === "welcome") {
        // Only for links that started recently, so turning it on doesn't greet old clients.
        if (now.getTime() - l.started_at.getTime() < 3 * 86400_000) key = "once";
      } else if (r.kind === "inactive") {
        const since = l.last_workout && l.last_workout > l.started_at ? l.last_workout : l.started_at;
        if (now.getTime() - since.getTime() >= r.param * 86400_000) key = since.toISOString();
      } else if (r.kind === "checkin_day") {
        if (weekday === r.param && !l.checkin_this_week) key = today;
      } else if (r.kind === "milestone") {
        if (r.param > 0 && l.workouts >= r.param) {
          const n = Math.floor(l.workouts / r.param) * r.param;
          key = String(n);
          vars.count = n;
        }
      }
      if (!key) continue;
      const body = fill(r.body, vars);
      const did = await db.transaction().execute(async (tx) => {
        const claimed = await tx.insertInto("coach_automation_sends").values({ coach_client_id: l.link_id, kind: r.kind, period_key: key })
          .onConflict((oc) => oc.doNothing()).returning("kind").executeTakeFirst();
        if (!claimed) return false;
        await tx.insertInto("messages").values({ conversation_id: l.conversation_id!, sender_id: l.coach_user_id, client_id: crypto.randomUUID(), body }).execute();
        await notify(tx, l.client_user_id, {
          type: "chat.message", titleEn: "Your coach", titleAr: "الكوتش بتاعك", bodyEn: body.slice(0, 140), bodyAr: body.slice(0, 140),
          data: { conversationId: l.conversation_id }, dedupeKey: `auto:${l.link_id}:${r.kind}:${key}`,
        });
        return true;
      });
      if (did) sent++;
    }
  }
  return { sent };
}

export const coachEngagementRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const coachOnly = async (userId: string) => {
    const p = await db.selectFrom("coach_profiles").select(["user_id", "status", "display_name"]).where("user_id", "=", userId).executeTakeFirst();
    if (!p) throw notFound("Coach profile");
    if (p.status === "suspended") throw forbidden("Your coach profile is suspended");
    return p;
  };
  const activeLink = async (coachId: string, clientId: string) => {
    const l = await db.selectFrom("coach_clients").select(["id"]).where("coach_user_id", "=", coachId).where("client_user_id", "=", clientId).where("status", "=", "active").executeTakeFirst();
    if (!l) throw notFound("Client");
    return l.id;
  };
  const myHabit = async (coachId: string, id: string) => {
    const h = await db.selectFrom("coach_habits").selectAll().where("id", "=", id).where("coach_user_id", "=", coachId).where("status", "=", "active").executeTakeFirst();
    if (!h) throw notFound("Habit");
    return h;
  };
  const habitCols = ["id", "title", "kind", "target", "unit", "created_at"] as const;

  // --------------------------------------------------------- coach: habits
  app.get(
    "/coach/clients/:clientId/habits",
    {
      schema: {
        tags: ["coach engagement"], summary: "This client's daily habits with the last 14 days", params: ClientParams,
        response: { 200: z.object({ items: z.array(HabitOut), pct: z.number().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      await activeLink(req.user.id, req.params.clientId);
      const habits = await db.selectFrom("coach_habits").select([...habitCols]).where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "=", req.params.clientId).where("status", "=", "active").orderBy("created_at").execute();
      return withDays(db, habits, 14);
    },
  );

  app.post(
    "/coach/clients/:clientId/habits",
    {
      schema: {
        tags: ["coach engagement"], summary: `Give a client a daily habit (up to ${MAX_HABITS})`, params: ClientParams, body: HabitIn,
        response: { 201: z.object({ id: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      await coachOnly(req.user.id);
      const linkId = await activeLink(req.user.id, req.params.clientId);
      const b = req.body;
      const id = await db.transaction().execute(async (tx) => {
        const n = await tx.selectFrom("coach_habits").select((eb) => eb.fn.countAll<string>().as("n")).where("coach_client_id", "=", linkId).where("status", "=", "active").executeTakeFirstOrThrow();
        if (Number(n.n) >= MAX_HABITS) throw conflict(`A client can have up to ${MAX_HABITS} habits`);
        const row = await tx.insertInto("coach_habits")
          .values({ coach_client_id: linkId, coach_user_id: req.user.id, client_user_id: req.params.clientId, title: b.title, kind: b.kind, target: String(b.kind === "check" ? 1 : b.target), unit: b.unit })
          .returning("id").executeTakeFirstOrThrow();
        await publish(tx, { type: "habits.updated", userIds: [req.params.clientId] });
        return row.id;
      });
      return reply.code(201).send({ id });
    },
  );

  app.patch(
    "/coach/habits/:id",
    {
      schema: {
        tags: ["coach engagement"], summary: "Change a habit's name, target or unit", params: z.object({ id: Uuid }),
        body: z.object({ title: z.string().trim().min(2).max(60).optional(), target: z.number().positive().max(100000).optional(), unit: z.string().trim().max(20).optional() }),
        response: { 204: z.null(), ...errorResponses },
      },
    },
    async (req, reply) => {
      const h = await myHabit(req.user.id, req.params.id);
      const b = req.body;
      await db.updateTable("coach_habits").set({
        ...(b.title !== undefined && { title: b.title }), ...(b.unit !== undefined && { unit: b.unit }), ...(b.target !== undefined && h.kind === "count" && { target: String(b.target) }),
      }).where("id", "=", h.id).execute();
      await publish(db, { type: "habits.updated", userIds: [h.client_user_id] });
      return reply.code(204).send(null);
    },
  );

  app.post(
    "/coach/habits/:id/archive",
    { schema: { tags: ["coach engagement"], summary: "Stop a habit (its history stays)", params: z.object({ id: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const h = await myHabit(req.user.id, req.params.id);
      await db.updateTable("coach_habits").set({ status: "archived" }).where("id", "=", h.id).execute();
      await publish(db, { type: "habits.updated", userIds: [h.client_user_id] });
      return reply.code(204).send(null);
    },
  );

  // --------------------------------------------------------- member: habits
  app.get(
    "/me/habits",
    {
      schema: {
        tags: ["my coaches"], summary: "The daily habits my coach gave me, with today and the last 7 days",
        response: { 200: z.object({ today: z.string(), items: z.array(HabitOut.extend({ coachName: z.string() })), pct: z.number().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      const today = localDate();
      const habits = await db.selectFrom("coach_habits as h")
        .innerJoin("coach_clients as l", "l.id", "h.coach_client_id")
        .innerJoin("coach_profiles as cp", "cp.user_id", "h.coach_user_id")
        .select(["h.id", "h.title", "h.kind", "h.target", "h.unit", "h.created_at", "cp.display_name as coach_name"])
        .where("h.client_user_id", "=", req.user.id).where("h.status", "=", "active").where("l.status", "=", "active")
        .orderBy("h.created_at").execute();
      const r = await withDays(db, habits, 7, today);
      return { today, pct: r.pct, items: r.items.map((x, i) => ({ ...x, coachName: habits[i]!.coach_name })) };
    },
  );

  app.put(
    "/me/habits/:id/checks/:date",
    {
      schema: {
        tags: ["my coaches"], summary: "Log a habit for a day (today or the 6 days before); 0 clears it",
        params: z.object({ id: Uuid, date: DateStr }), body: z.object({ value: z.number().min(0).max(100000) }),
        response: { 200: z.object({ value: z.number(), done: z.boolean() }), ...errorResponses },
      },
    },
    async (req) => {
      const today = localDate();
      const d = req.params.date;
      if (d > today || d < addDays(today, -6)) throw badRequest("You can log habits for today and the 6 days before");
      const h = await db.selectFrom("coach_habits as h").innerJoin("coach_clients as l", "l.id", "h.coach_client_id")
        .select(["h.id", "h.kind", "h.target", "h.coach_user_id"])
        .where("h.id", "=", req.params.id).where("h.client_user_id", "=", req.user.id).where("h.status", "=", "active").where("l.status", "=", "active")
        .executeTakeFirst();
      if (!h) throw notFound("Habit");
      const value = h.kind === "check" ? (req.body.value > 0 ? 1 : 0) : Math.round(req.body.value * 10) / 10;
      if (value > 0) {
        await db.insertInto("habit_checks").values({ habit_id: h.id, on_date: d, value })
          .onConflict((oc) => oc.columns(["habit_id", "on_date"]).doUpdateSet({ value })).execute();
      } else {
        await db.deleteFrom("habit_checks").where("habit_id", "=", h.id).where("on_date", "=", d).execute();
      }
      return { value, done: value >= (h.kind === "check" ? 1 : Number(h.target)) };
    },
  );

  // ---------------------------------------------------- coach: automations
  app.get(
    "/coach/automations",
    {
      schema: {
        tags: ["coach engagement"],
        summary: "My automatic messages (welcome, gone quiet, check-in day, every N workouts)",
        description: "`{name}` in a message becomes the client's first name; `{count}` the workouts done (milestone). Messages go out between 9:00 and 21:00 Cairo time.",
        response: { 200: z.object({ items: z.array(AutomationOut) }), ...errorResponses },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const [rows, counts] = await Promise.all([
        db.selectFrom("coach_automations").selectAll().where("coach_user_id", "=", req.user.id).execute(),
        db.selectFrom("coach_automation_sends as s").innerJoin("coach_clients as l", "l.id", "s.coach_client_id")
          .select(["s.kind", (eb) => eb.fn.countAll<string>().as("n")])
          .where("l.coach_user_id", "=", req.user.id).where("s.sent_at", ">", new Date(Date.now() - 30 * 86400_000)).groupBy("s.kind").execute(),
      ]);
      return {
        items: KINDS.map((k) => {
          const r = rows.find((x) => x.kind === k);
          return { kind: k, enabled: r?.enabled ?? false, param: r?.param ?? DEFAULTS[k].param, body: r?.body ?? DEFAULTS[k].body, sentLast30d: Number(counts.find((c) => c.kind === k)?.n ?? 0) };
        }),
      };
    },
  );

  app.put(
    "/coach/automations/:kind",
    {
      schema: {
        tags: ["coach engagement"], summary: "Turn an automatic message on or off and set its text and timing",
        params: z.object({ kind: z.enum(["welcome", "inactive", "checkin_day", "milestone"]) }),
        body: z.object({ enabled: z.boolean(), param: z.number().int().min(0).max(100).optional(), body: z.string().trim().min(1).max(1000).optional() }),
        response: { 200: AutomationOut, ...errorResponses },
      },
    },
    async (req) => {
      await coachOnly(req.user.id);
      const k = req.params.kind;
      const [lo, hi] = PARAM_RANGE[k];
      const param = req.body.param ?? DEFAULTS[k].param;
      if (param < lo || param > hi) throw badRequest(`For this message the number must be between ${lo} and ${hi}`);
      const body = req.body.body ?? DEFAULTS[k].body;
      const r = await db.insertInto("coach_automations").values({ coach_user_id: req.user.id, kind: k, enabled: req.body.enabled, param, body })
        .onConflict((oc) => oc.columns(["coach_user_id", "kind"]).doUpdateSet({ enabled: req.body.enabled, param, body }))
        .returningAll().executeTakeFirstOrThrow();
      await audit(db, req.auditCtx, { action: "coach.automation_set", entityType: "coach_automation", entityId: req.user.id, after: { kind: k, enabled: r.enabled } });
      return { kind: r.kind, enabled: r.enabled, param: r.param, body: r.body, sentLast30d: 0 };
    },
  );
};
