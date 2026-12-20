import { timingSafeEqual } from "node:crypto";
import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, conflict, forbidden, notFound } from "../lib/errors.js";
import { notify } from "../services/payments.js";
import { OPEN_PICKUP } from "../services/pickup.js";
import { Uuid, errorResponses } from "./schemas.js";

// Gym pickup (click and collect) from the gym's side: opt branches in, see
// parcels on the way, mark them received, and hand them over against the
// member's 6-digit code. The gym earns a share of each order it hands over
// (recorded at payment, reversed on refund, paid out with the gym's wallet).

const GymParams = z.object({ gymId: Uuid });
const MAX_TRIES = 5;

const PointOut = z.object({
  branchId: z.string(), branchName: z.string(), enabled: z.boolean(), capacity: z.number(), note: z.string(), open: z.number().describe("Parcels on the way or on the shelf"),
});
const ParcelOut = z.object({
  id: z.string(), status: z.enum(["paid", "preparing", "shipped", "at_gym", "delivered", "cancelled", "refunded"]), branchId: z.string(), branchName: z.string(),
  memberName: z.string(), memberPhoneEnd: z.string().describe("Last 3 digits, to tell members apart"), sellerName: z.string(), sellerPhone: z.string(),
  items: z.array(z.object({ title: z.string(), quantity: z.number() })), tracking: z.string().nullable(), gymShare: z.number().nullable(),
  locked: z.boolean().describe("Too many wrong codes; the member must get a new code in the app"),
  createdAt: z.date(), shippedAt: z.date().nullable(), arrivedAt: z.date().nullable(), collectedAt: z.date().nullable(),
});

const sameCode = (a: string, b: string) => a.length === b.length && timingSafeEqual(Buffer.from(a), Buffer.from(b));

export const gymPickupRoutes: FastifyPluginAsyncZod<{ db: Db; pickupGymShare: number; commissionShop: number }> = async (app, { db, pickupGymShare, commissionShop }) => {
  app.addHook("onRequest", app.authenticate);

  const loadParcels = async (gymId: string, where: { branchIds?: string[] | null; status?: string[]; id?: string }, withMoney: boolean) => {
    let q = db.selectFrom("shop_orders as so").innerJoin("orders as o", "o.id", "so.order_id").innerJoin("sellers as s", "s.id", "so.seller_id")
      .innerJoin("gym_branches as gb", "gb.id", "so.pickup_branch_id")
      .select(["so.id", "so.status", "so.pickup_branch_id", "gb.name as branch_name", "so.ship_name", "so.ship_phone", "s.name as seller_name", "s.phone as seller_phone", "so.tracking",
        "o.partner_amount", "so.pickup_attempts", "so.created_at", "so.shipped_at", "so.arrived_at", "so.delivered_at"])
      .where("so.fulfilment", "=", "gym_pickup").where("so.pickup_gym_id", "=", gymId).where("so.status", "<>", "awaiting_payment");
    if (where.branchIds) q = q.where("so.pickup_branch_id", "in", where.branchIds.length ? where.branchIds : ["00000000-0000-0000-0000-000000000000"]);
    if (where.status) q = q.where("so.status", "in", where.status as never[]);
    if (where.id) q = q.where("so.id", "=", where.id);
    const rows = await q.orderBy("so.created_at", "desc").limit(200).execute();
    const items = rows.length ? await db.selectFrom("shop_order_items").select(["shop_order_id", "title", "quantity"]).where("shop_order_id", "in", rows.map((r) => r.id)).execute() : [];
    return rows.map((r) => ({
      id: r.id, status: r.status as z.infer<typeof ParcelOut>["status"], branchId: r.pickup_branch_id!, branchName: r.branch_name, memberName: r.ship_name, memberPhoneEnd: r.ship_phone.slice(-3),
      sellerName: r.seller_name, sellerPhone: r.seller_phone, items: items.filter((i) => i.shop_order_id === r.id).map((i) => ({ title: i.title, quantity: i.quantity })),
      tracking: r.tracking, gymShare: withMoney ? Number(r.partner_amount) : null, locked: r.pickup_attempts >= MAX_TRIES,
      createdAt: r.created_at, shippedAt: r.shipped_at, arrivedAt: r.arrived_at, collectedAt: r.status === "delivered" ? r.delivered_at : null,
    }));
  };

  // ---------------------------------------------------------------- settings
  app.get(
    "/gyms/:gymId/pickup",
    {
      schema: {
        tags: ["gym pickup"], summary: "Pickup branches, parcels waiting and what the gym earned (money needs revenue.read)", params: GymParams,
        response: {
          200: z.object({
            verified: z.boolean(), sharePercent: z.number(), points: z.array(PointOut),
            waiting: z.number(), incoming: z.number(), earned30d: z.number().nullable(), earnedTotal: z.number().nullable(),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      if (!req.authz.scopeIn("pickup.manage", gymId) && !req.authz.can("gym.update", gymId)) throw forbidden();
      const gym = await db.selectFrom("gyms").select(["verification_status"]).where("id", "=", gymId).executeTakeFirst();
      if (!gym) throw notFound("Gym");
      const branches = await db.selectFrom("gym_branches as gb").leftJoin("gym_pickup_points as pp", "pp.branch_id", "gb.id")
        .select((eb) => [
          "gb.id", "gb.name", "pp.enabled", "pp.capacity", "pp.note",
          eb.selectFrom("shop_orders as so").select((e) => e.fn.countAll<string>().as("n")).whereRef("so.pickup_branch_id", "=", "gb.id").where("so.status", "in", [...OPEN_PICKUP]).as("open"),
        ])
        .where("gb.gym_id", "=", gymId).where("gb.status", "=", "active").orderBy("gb.name").execute();
      const counts = await db.selectFrom("shop_orders").select([
        sql<string>`count(*) filter (where status = 'at_gym')`.as("waiting"),
        sql<string>`count(*) filter (where status in ('paid', 'preparing', 'shipped'))`.as("incoming"),
      ]).where("pickup_gym_id", "=", gymId).executeTakeFirstOrThrow();
      let earned30d: number | null = null, earnedTotal: number | null = null;
      if (req.authz.can("revenue.read", gymId)) {
        const e = await db.selectFrom("ledger_entries as l").innerJoin("orders as o", "o.id", "l.order_id").select([
          sql<string>`coalesce(sum(l.amount), 0)`.as("total"),
          sql<string>`coalesce(sum(l.amount) filter (where l.created_at > now() - interval '30 days'), 0)`.as("d30"),
        ]).where("l.account_type", "=", "gym").where("l.account_id", "=", gymId).where("o.partner_gym_id", "=", gymId).where("o.kind", "=", "shop").executeTakeFirstOrThrow();
        earned30d = Number(e.d30);
        earnedTotal = Number(e.total);
      }
      return {
        verified: gym.verification_status === "verified", sharePercent: Math.round(Math.min(pickupGymShare, commissionShop) * 10000) / 100,
        points: branches.map((b) => ({ branchId: b.id, branchName: b.name, enabled: b.enabled ?? false, capacity: b.capacity ?? 30, note: b.note ?? "", open: Number(b.open ?? 0) })),
        waiting: Number(counts.waiting), incoming: Number(counts.incoming), earned30d, earnedTotal,
      };
    },
  );

  app.put(
    "/gyms/:gymId/pickup/:branchId",
    {
      schema: {
        tags: ["gym pickup"], summary: "Turn pickup on or off for a branch, with how many parcels the desk can hold",
        params: GymParams.extend({ branchId: Uuid }),
        body: z.object({ enabled: z.boolean(), capacity: z.number().int().min(1).max(1000).default(30), note: z.string().trim().max(200).default("") }),
        response: { 200: PointOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, branchId } = req.params;
      req.authz.require("gym.update", gymId);
      const b = req.body;
      const branch = await db.selectFrom("gym_branches as gb").innerJoin("gyms as g", "g.id", "gb.gym_id").select(["gb.id", "gb.name", "g.verification_status"])
        .where("gb.id", "=", branchId).where("gb.gym_id", "=", gymId).where("gb.status", "=", "active").executeTakeFirst();
      if (!branch) throw notFound("Branch");
      if (b.enabled && branch.verification_status !== "verified") throw new ApiError(409, "gym_not_verified", "GymMate has to verify the gym before members can collect orders there");
      await db.transaction().execute(async (tx) => {
        await tx.insertInto("gym_pickup_points").values({ branch_id: branchId, gym_id: gymId, enabled: b.enabled, capacity: b.capacity, note: b.note })
          .onConflict((oc) => oc.column("branch_id").doUpdateSet({ enabled: b.enabled, capacity: b.capacity, note: b.note })).execute();
        await audit(tx, req.auditCtx, { action: "pickup.settings", entityType: "gym_branch", entityId: branchId, gymId, after: b });
      });
      const open = await db.selectFrom("shop_orders").select((eb) => eb.fn.countAll<string>().as("n")).where("pickup_branch_id", "=", branchId).where("status", "in", [...OPEN_PICKUP]).executeTakeFirstOrThrow();
      return { branchId, branchName: branch.name, enabled: b.enabled, capacity: b.capacity, note: b.note, open: Number(open.n) };
    },
  );

  // ---------------------------------------------------------------- parcels
  app.get(
    "/gyms/:gymId/pickup/parcels",
    {
      schema: {
        tags: ["gym pickup"], summary: "Parcels for members: incoming (paid, not here yet), waiting (on the shelf), done (collected or cancelled)", params: GymParams,
        querystring: z.object({ view: z.enum(["incoming", "waiting", "done"]).default("waiting"), branchId: Uuid.optional() }),
        response: { 200: z.object({ items: z.array(ParcelOut) }), ...errorResponses },
      },
    },
    async (req) => {
      const { gymId } = req.params;
      const scope = req.authz.requireScope("pickup.manage", gymId);
      let branchIds: string[] | null = scope.all ? null : scope.branchIds;
      if (req.query.branchId) {
        if (branchIds && !branchIds.includes(req.query.branchId)) throw forbidden();
        branchIds = [req.query.branchId];
      }
      const status = { incoming: ["paid", "preparing", "shipped"], waiting: ["at_gym"], done: ["delivered", "cancelled", "refunded"] }[req.query.view];
      return { items: await loadParcels(gymId, { branchIds, status }, req.authz.can("revenue.read", gymId)) };
    },
  );

  const parcelFor = async (gymId: string, id: string) => {
    const p = await db.selectFrom("shop_orders").select(["id", "status", "pickup_branch_id", "user_id", "pickup_code", "pickup_attempts"])
      .where("id", "=", id).where("pickup_gym_id", "=", gymId).where("fulfilment", "=", "gym_pickup").executeTakeFirst();
    if (!p) throw notFound("Parcel");
    return p;
  };

  app.post(
    "/gyms/:gymId/pickup/parcels/:id/arrived",
    {
      schema: {
        tags: ["gym pickup"], summary: "The parcel reached the desk; the member is told to come and collect it",
        params: GymParams.extend({ id: Uuid }), response: { 200: ParcelOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, id } = req.params;
      const p = await parcelFor(gymId, id);
      req.authz.require("pickup.manage", gymId, p.pickup_branch_id);
      await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("shop_orders").set({ status: "at_gym", arrived_at: new Date(), arrived_by: req.user.id, shipped_at: sql`coalesce(shipped_at, now())` })
          .where("id", "=", id).where("status", "in", ["paid", "preparing", "shipped"]).executeTakeFirst();
        if (!r.numUpdatedRows) throw conflict(`This parcel is ${p.status}; only paid parcels on their way can be received`);
        const g = await tx.selectFrom("gym_branches as gb").innerJoin("gyms as g", "g.id", "gb.gym_id").select(["g.name as gym", "gb.name as branch"]).where("gb.id", "=", p.pickup_branch_id!).executeTakeFirstOrThrow();
        await notify(tx, p.user_id, {
          type: "shop.at_gym", titleEn: "Your order is waiting at the gym", titleAr: "طلبك وصل الجيم",
          bodyEn: `Collect it at ${g.gym} · ${g.branch}. Show your pickup code at the desk.`, bodyAr: `استلمه من ${g.gym} · ${g.branch}. وري كود الاستلام للريسبشن.`,
          data: { shopOrderId: id }, dedupeKey: `shop:${id}:at_gym`,
        });
        await audit(tx, req.auditCtx, { action: "pickup.arrived", entityType: "shop_order", entityId: id, gymId, after: { branchId: p.pickup_branch_id } });
      });
      return (await loadParcels(gymId, { id }, req.authz.can("revenue.read", gymId)))[0]!;
    },
  );

  app.post(
    "/gyms/:gymId/pickup/parcels/:id/collect",
    {
      schema: {
        tags: ["gym pickup"], summary: "Hand the parcel to the member against the 6-digit code in their app (5 wrong tries lock it until they get a new code)",
        params: GymParams.extend({ id: Uuid }), body: z.object({ code: z.string().trim().regex(/^\d{6}$/, "6 digits") }),
        response: { 200: ParcelOut, ...errorResponses, 423: errorResponses[400] },
      },
    },
    async (req) => {
      const { gymId, id } = req.params;
      const p = await parcelFor(gymId, id);
      req.authz.require("pickup.manage", gymId, p.pickup_branch_id);
      if (p.status !== "at_gym") throw conflict("Mark the parcel received before handing it over");
      if (p.pickup_attempts >= MAX_TRIES) throw new ApiError(423, "pickup_locked", "Too many wrong codes. Ask the member to get a new code in the app.");
      if (!p.pickup_code || !sameCode(p.pickup_code, req.body.code)) {
        await db.updateTable("shop_orders").set((eb) => ({ pickup_attempts: eb("pickup_attempts", "+", 1) })).where("id", "=", id).execute();
        await audit(db, req.auditCtx, { action: "pickup.wrong_code", entityType: "shop_order", entityId: id, gymId, after: { branchId: p.pickup_branch_id } });
        throw new ApiError(400, "wrong_code", `Wrong code. ${Math.max(0, MAX_TRIES - p.pickup_attempts - 1)} tries left.`);
      }
      await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("shop_orders").set({ status: "delivered", delivered_at: new Date(), collected_by: req.user.id })
          .where("id", "=", id).where("status", "=", "at_gym").executeTakeFirst();
        if (!r.numUpdatedRows) throw conflict("This parcel was already handed over");
        await notify(tx, p.user_id, {
          type: "shop.collected", titleEn: "Order collected", titleAr: "تم استلام طلبك", data: { shopOrderId: id }, dedupeKey: `shop:${id}:collected`,
        });
        await audit(tx, req.auditCtx, { action: "pickup.collected", entityType: "shop_order", entityId: id, gymId, after: { branchId: p.pickup_branch_id } });
      });
      return (await loadParcels(gymId, { id }, req.authz.can("revenue.read", gymId)))[0]!;
    },
  );
};
