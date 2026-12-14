import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { Uuid, errorResponses } from "./schemas.js";

const STAFF_ROLES = ["gym_manager", "branch_manager", "receptionist", "gym_coach"] as const;

const StaffOut = z.object({
  grantId: z.string(),
  userId: z.string(),
  displayName: z.string(),
  email: z.string().nullable(),
  phone: z.string().nullable(),
  role: z.string(),
  branchId: z.string().nullable(),
  createdAt: z.date(),
});

const StaffIn = z
  .object({
    email: z.string().email().optional(),
    phone: z.string().regex(/^\+\d{8,15}$/).optional(),
    role: z.enum(STAFF_ROLES),
    branchId: Uuid.optional(),
  })
  .refine((b) => !!b.email !== !!b.phone, { message: "Give exactly one of email or phone" });

export const staffRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  const staffQuery = (gymId: string) =>
    db
      .selectFrom("user_roles as ur")
      .innerJoin("roles as r", "r.code", "ur.role_code")
      .innerJoin("users as u", "u.id", "ur.user_id")
      .innerJoin("profiles as p", "p.user_id", "ur.user_id")
      .select(["ur.id", "ur.user_id", "ur.role_code", "ur.branch_id", "ur.created_at", "r.rank", "u.email", "u.phone", "p.display_name"])
      .where("ur.gym_id", "=", gymId);

  const toStaff = (s: { id: string; user_id: string; role_code: string; branch_id: string | null; created_at: Date; email: string | null; phone: string | null; display_name: string }) => ({
    grantId: s.id, userId: s.user_id, displayName: s.display_name, email: s.email, phone: s.phone, role: s.role_code, branchId: s.branch_id, createdAt: s.created_at,
  });

  app.get(
    "/gyms/:gymId/staff",
    { schema: { tags: ["staff"], params: z.object({ gymId: Uuid }), response: { 200: z.object({ items: z.array(StaffOut) }), ...errorResponses } } },
    async (req) => {
      const scope = req.authz.requireScope("staff.read", req.params.gymId);
      let q = staffQuery(req.params.gymId);
      if (!scope.all) q = q.where((eb) => eb.or([eb("ur.branch_id", "in", scope.branchIds), eb("ur.branch_id", "is", null)]));
      const rows = await q.orderBy("r.rank", "desc").orderBy("p.display_name").execute();
      return { items: rows.map(toStaff) };
    },
  );

  app.post(
    "/gyms/:gymId/staff",
    {
      schema: {
        tags: ["staff"],
        summary: "Give an existing GymMate account a staff role",
        description: "The person must have signed up in the app first. You can only grant roles below your own.",
        params: z.object({ gymId: Uuid }),
        body: StaffIn,
        response: { 201: StaffOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const { gymId } = req.params;
      req.authz.require("staff.manage", gymId);
      const { role, branchId, email, phone } = req.body;

      const roleRow = await db.selectFrom("roles").selectAll().where("code", "=", role).executeTakeFirstOrThrow();
      if (roleRow.rank >= req.authz.rankIn(gymId)) throw forbidden("You can only grant roles below your own");
      if (roleRow.scope === "branch" && !branchId) throw badRequest("This role needs a branchId");
      if (roleRow.scope === "gym" && branchId) throw badRequest("This role applies to the whole gym; omit branchId");
      if (branchId) {
        const b = await db.selectFrom("gym_branches").select("id").where("id", "=", branchId).where("gym_id", "=", gymId).executeTakeFirst();
        if (!b) throw notFound("Branch");
      }

      let q = db.selectFrom("users").select(["id", "status"]);
      q = email ? q.where("email", "=", email.toLowerCase()) : q.where("phone", "=", phone!);
      const target = await q.executeTakeFirst();
      if (!target) throw new ApiError(404, "user_not_registered", "No GymMate account with that email or phone. Ask them to sign up first.");
      if (target.status !== "active") throw forbidden("That account is not active");

      const grantId = await db.transaction().execute(async (tx) => {
        const row = await tx
          .insertInto("user_roles")
          .values({ user_id: target.id, role_code: role, gym_id: gymId, branch_id: branchId ?? null, granted_by: req.user.id })
          .onConflict((oc) => oc.doNothing())
          .returning("id")
          .executeTakeFirst();
        if (!row) throw conflict("They already have this role");
        await audit(tx, req.auditCtx, {
          action: "staff.role_granted", entityType: "user_role", entityId: row.id, gymId,
          after: { userId: target.id, role, branchId: branchId ?? null },
        });
        return row.id;
      });
      const created = await staffQuery(gymId).where("ur.id", "=", grantId).executeTakeFirstOrThrow();
      return reply.code(201).send(toStaff(created));
    },
  );

  app.delete(
    "/gyms/:gymId/staff/:grantId",
    { schema: { tags: ["staff"], params: z.object({ gymId: Uuid, grantId: Uuid }), response: { 204: z.null(), ...errorResponses } } },
    async (req, reply) => {
      const { gymId, grantId } = req.params;
      req.authz.require("staff.manage", gymId);
      await db.transaction().execute(async (tx) => {
        const grant = await tx
          .selectFrom("user_roles as ur")
          .innerJoin("roles as r", "r.code", "ur.role_code")
          .select(["ur.id", "ur.user_id", "ur.role_code", "ur.branch_id", "r.rank"])
          .where("ur.id", "=", grantId)
          .where("ur.gym_id", "=", gymId)
          .forUpdate()
          .executeTakeFirst();
        if (!grant) throw notFound("Staff role");
        if (grant.role_code === "gym_owner") throw forbidden("The owner role can't be removed");
        if (grant.rank >= req.authz.rankIn(gymId)) throw forbidden("You can only remove roles below your own");
        await tx.deleteFrom("user_roles").where("id", "=", grant.id).execute();
        await audit(tx, req.auditCtx, {
          action: "staff.role_revoked", entityType: "user_role", entityId: grant.id, gymId,
          before: { userId: grant.user_id, role: grant.role_code, branchId: grant.branch_id },
        });
      });
      return reply.code(204).send(null);
    },
  );
};
