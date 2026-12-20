import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import type { GymEquipmentTable } from "../db/types.js";
import type { Selectable } from "kysely";
import { audit } from "../lib/audit.js";
import { badRequest, forbidden, notFound } from "../lib/errors.js";
import { addDays, localDate } from "../services/memberships.js";
import { notify } from "../services/payments.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";

// The gym's equipment: what each branch has, what's broken (anyone at the desk
// or on the floor can report it; managers are told), and what's due for
// service. Members' AI programs are built with what their gym really has.

export const EQUIPMENT_KINDS = ["barbell", "dumbbell", "machine", "cable", "bodyweight", "kettlebell", "band", "smith", "cardio", "other"] as const;

const GymParams = z.object({ gymId: Uuid });
const ItemParams = GymParams.extend({ equipmentId: Uuid });

const EquipmentIn = z.object({
  name: z.string().trim().min(2).max(80),
  kind: z.enum(EQUIPMENT_KINDS),
  branchId: Uuid.nullable().default(null),
  quantity: z.number().int().min(1).max(500).default(1),
  serviceEveryDays: z.number().int().min(7).max(730).nullable().default(null),
  lastServicedOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).nullable().default(null),
  note: z.string().trim().max(300).default(""),
});
const EquipmentOut = z.object({
  id: z.string(), branchId: z.string().nullable(), branchName: z.string().nullable(), name: z.string(), kind: z.string(), quantity: z.number(),
  status: z.enum(["working", "out_of_order", "retired"]), issue: z.string(), reportedAt: z.date().nullable(), reportedByName: z.string().nullable(),
  serviceEveryDays: z.number().nullable(), lastServicedOn: z.string().nullable(), nextServiceOn: z.string().nullable(), serviceDue: z.boolean(), note: z.string(),
});

type Row = Selectable<GymEquipmentTable> & { branch_name: string | null; reporter: string | null };
const toOut = (e: Row, today: string) => {
  const next = e.service_every_days ? addDays(e.last_serviced_on ?? localDate("Africa/Cairo", e.created_at), e.service_every_days) : null;
  return {
    id: e.id, branchId: e.branch_id, branchName: e.branch_name, name: e.name, kind: e.kind, quantity: e.quantity, status: e.status, issue: e.issue,
    reportedAt: e.reported_at, reportedByName: e.reporter, serviceEveryDays: e.service_every_days, lastServicedOn: e.last_serviced_on, nextServiceOn: next,
    serviceDue: e.status !== "retired" && next !== null && next <= addDays(today, 7), note: e.note,
  };
};

/** Kinds of working equipment at a gym (all branches, or one), for the AI program builder. */
export async function gymEquipment(db: Db, gymId: string, branchId: string | null) {
  let q = db.selectFrom("gym_equipment").select(["name", "kind", "quantity"]).where("gym_id", "=", gymId).where("status", "=", "working");
  if (branchId) q = q.where((eb) => eb.or([eb("branch_id", "=", branchId), eb("branch_id", "is", null)]));
  return q.orderBy("kind").orderBy("name").limit(300).execute();
}

export const gymEquipmentRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const load = (gymId: string) =>
    db.selectFrom("gym_equipment as e").leftJoin("gym_branches as b", "b.id", "e.branch_id").leftJoin("profiles as p", "p.user_id", "e.reported_by")
      .selectAll("e").select(["b.name as branch_name", "p.display_name as reporter"]).where("e.gym_id", "=", gymId);

  const checkBranch = async (gymId: string, branchId: string | null) => {
    if (!branchId) return;
    const b = await db.selectFrom("gym_branches").select("id").where("id", "=", branchId).where("gym_id", "=", gymId).executeTakeFirst();
    if (!b) throw badRequest("That branch isn't in this gym");
  };

  app.get(
    "/gyms/:gymId/equipment",
    {
      schema: {
        tags: ["gym equipment"], summary: "The gym's equipment, with what's broken and what's due for service", params: GymParams,
        querystring: z.object({ status: z.enum(["working", "out_of_order", "retired", "active"]).default("active").describe("active = working and out of order") }),
        response: {
          200: z.object({ items: z.array(EquipmentOut), outOfOrder: z.number(), serviceDue: z.number(), canManage: z.boolean() }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      const scope = req.authz.scopeIn("equipment.manage", gymId) ?? req.authz.scopeIn("equipment.report", gymId);
      if (!scope) throw forbidden();
      let q = load(gymId);
      q = req.query.status === "active" ? q.where("e.status", "in", ["working", "out_of_order"]) : q.where("e.status", "=", req.query.status);
      if (!scope.all) q = q.where((eb) => eb.or([eb("e.branch_id", "in", scope.branchIds), eb("e.branch_id", "is", null)]));
      const today = localDate();
      const items = (await q.orderBy("e.status", "desc").orderBy("e.kind").orderBy("e.name").limit(500).execute()).map((e) => toOut(e, today));
      return {
        items, outOfOrder: items.filter((i) => i.status === "out_of_order").length, serviceDue: items.filter((i) => i.serviceDue).length,
        canManage: req.authz.scopeIn("equipment.manage", gymId) !== null,
      };
    },
  );

  app.post(
    "/gyms/:gymId/equipment",
    {
      schema: { tags: ["gym equipment"], summary: "Add equipment", params: GymParams, body: EquipmentIn, response: { 201: EquipmentOut, ...errorResponses } },
    },
    async (req, reply) => {
      const { gymId } = req.params;
      const b = req.body;
      req.authz.require("equipment.manage", gymId, b.branchId);
      await checkBranch(gymId, b.branchId);
      if (b.lastServicedOn && b.lastServicedOn > localDate()) throw badRequest("Last service can't be in the future");
      const id = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_equipment").values({
          gym_id: gymId, branch_id: b.branchId, name: b.name, kind: b.kind, quantity: b.quantity, service_every_days: b.serviceEveryDays, last_serviced_on: b.lastServicedOn,
          note: b.note, created_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "equipment.added", entityType: "gym_equipment", entityId: r.id, gymId, after: { name: b.name, kind: b.kind, quantity: b.quantity } });
        return r.id;
      });
      return reply.code(201).send(toOut(await load(gymId).where("e.id", "=", id).executeTakeFirstOrThrow(), localDate()));
    },
  );

  app.patch(
    "/gyms/:gymId/equipment/:equipmentId",
    {
      schema: {
        tags: ["gym equipment"], summary: "Edit equipment, mark it fixed or serviced, or retire it", params: ItemParams,
        body: patchOf(EquipmentIn).extend({
          status: z.enum(["working", "retired"]).optional().describe("working = fixed"),
          serviced: z.boolean().optional().describe("Serviced today"),
        }),
        response: { 200: EquipmentOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, equipmentId } = req.params;
      const e = await db.selectFrom("gym_equipment").selectAll().where("id", "=", equipmentId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!e) throw notFound("Equipment");
      req.authz.require("equipment.manage", gymId, e.branch_id);
      const b = req.body;
      if (b.branchId !== undefined) {
        req.authz.require("equipment.manage", gymId, b.branchId);
        await checkBranch(gymId, b.branchId);
      }
      const today = localDate();
      if (b.lastServicedOn && b.lastServicedOn > today) throw badRequest("Last service can't be in the future");
      await db.transaction().execute(async (tx) => {
        await tx.updateTable("gym_equipment").set({
          ...(b.name !== undefined && { name: b.name }), ...(b.kind !== undefined && { kind: b.kind }), ...(b.branchId !== undefined && { branch_id: b.branchId }),
          ...(b.quantity !== undefined && { quantity: b.quantity }), ...(b.serviceEveryDays !== undefined && { service_every_days: b.serviceEveryDays }),
          ...(b.lastServicedOn !== undefined && { last_serviced_on: b.lastServicedOn }), ...(b.note !== undefined && { note: b.note }),
          ...(b.serviced && { last_serviced_on: today }),
          ...(b.status !== undefined && { status: b.status, ...(b.status === "working" && { issue: "", reported_by: null, reported_at: null }) }),
        }).where("id", "=", e.id).execute();
        await audit(tx, req.auditCtx, {
          action: b.status === "working" && e.status === "out_of_order" ? "equipment.fixed" : b.status === "retired" ? "equipment.retired" : b.serviced ? "equipment.serviced" : "equipment.updated",
          entityType: "gym_equipment", entityId: e.id, gymId, before: { status: e.status, name: e.name }, after: b,
        });
      });
      return toOut(await load(gymId).where("e.id", "=", e.id).executeTakeFirstOrThrow(), today);
    },
  );

  app.post(
    "/gyms/:gymId/equipment/:equipmentId/report",
    {
      schema: {
        tags: ["gym equipment"], summary: "Report equipment as out of order; the gym's managers are told", params: ItemParams,
        body: z.object({ issue: z.string().trim().min(3).max(300) }),
        response: { 200: EquipmentOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, equipmentId } = req.params;
      const e = await db.selectFrom("gym_equipment").selectAll().where("id", "=", equipmentId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!e) throw notFound("Equipment");
      const can = e.branch_id ? req.authz.can("equipment.report", gymId, e.branch_id) : req.authz.scopeIn("equipment.report", gymId) !== null;
      if (!can) throw forbidden();
      if (e.status === "retired") throw badRequest("This equipment is retired");
      await db.transaction().execute(async (tx) => {
        await tx.updateTable("gym_equipment").set({ status: "out_of_order", issue: req.body.issue, reported_by: req.user.id, reported_at: new Date() }).where("id", "=", e.id).execute();
        // Owners and managers of the gym, and the branch's manager.
        const managers = await tx.selectFrom("user_roles").select("user_id").distinct().where("gym_id", "=", gymId)
          .where((eb) => eb.or([eb("role_code", "in", ["gym_owner", "gym_manager"]), ...(e.branch_id ? [eb.and([eb("role_code", "=", "branch_manager"), eb("branch_id", "=", e.branch_id)])] : [])]))
          .where("user_id", "<>", req.user.id).execute();
        for (const m of managers) {
          await notify(tx, m.user_id, {
            type: "gym.equipment_broken", titleEn: `Out of order: ${e.name}`, titleAr: `عطلان: ${e.name}`, bodyEn: req.body.issue, bodyAr: req.body.issue,
            data: { gymId, equipmentId: e.id }, dedupeKey: `equipment:${e.id}:${Date.now()}`,
          });
        }
        await audit(tx, req.auditCtx, { action: "equipment.reported", entityType: "gym_equipment", entityId: e.id, gymId, after: { issue: req.body.issue } });
      });
      return toOut(await load(gymId).where("e.id", "=", e.id).executeTakeFirstOrThrow(), localDate());
    },
  );

  app.get(
    "/me/gyms/:memberId/equipment",
    {
      schema: {
        tags: ["my gyms"], summary: "What my gym has (working equipment), for planning my workouts", params: z.object({ memberId: Uuid }),
        response: { 200: z.object({ gymName: z.string(), items: z.array(z.object({ name: z.string(), kind: z.string(), quantity: z.number() })) }), ...errorResponses },
      },
    },
    async (req) => {
      const m = await db.selectFrom("gym_members as m").innerJoin("gyms as g", "g.id", "m.gym_id").select(["m.gym_id", "m.home_branch_id", "g.name"])
        .where("m.id", "=", req.params.memberId).where("m.user_id", "=", req.user.id).where("m.status", "=", "active").executeTakeFirst();
      if (!m) throw notFound("Membership");
      return { gymName: m.name, items: await gymEquipment(db, m.gym_id, m.home_branch_id) };
    },
  );
};
