import { randomInt } from "node:crypto";
import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { FastifyRequest } from "fastify";
import type { Db } from "../db/database.js";
import type { ShopStatus } from "../db/types.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { evaluateFlags } from "../lib/flags.js";
import { PageQuery, decodeCursor, page } from "../lib/pagination.js";
import type { PaymentProvider } from "../payments/provider.js";
import { notify, openCheckout, walletView, refundOrder, requestPayout, splitAmount, type PaymentSettings } from "../services/payments.js";
import { OPEN_PICKUP, openPickups } from "../services/pickup.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";
import { WalletOut } from "./payments.js";

const Category = z.enum(["protein", "creatine", "pre_workout", "vitamins", "snacks", "gear", "apparel", "other"]);
const Phone = z.string().trim().regex(/^\+\d{8,15}$/, "Use the international format, e.g. +201001234567");

const SellerOut = z.object({
  id: z.string(), name: z.string(), phone: z.string(), city: z.string(), licenseNo: z.string(), shippingFee: z.number(), pickupFee: z.number(), status: z.string(), reviewNote: z.string().nullable(), createdAt: z.date(),
});
type SellerRow = { id: string; name: string; phone: string; city: string; license_no: string; shipping_fee: string; pickup_fee: string; status: string; review_note: string | null; created_at: Date };
const toSeller = (s: SellerRow) => ({
  id: s.id, name: s.name, phone: s.phone, city: s.city, licenseNo: s.license_no, shippingFee: Number(s.shipping_fee), pickupFee: Number(s.pickup_fee), status: s.status, reviewNote: s.review_note, createdAt: s.created_at,
});

const ProductIn = z.object({
  titleEn: z.string().trim().min(2).max(120), titleAr: z.string().trim().min(2).max(120), description: z.string().trim().max(3000).default(""),
  category: Category, brand: z.string().trim().max(60).default(""), price: z.number().min(1).max(100_000).multipleOf(0.01), stock: z.number().int().min(0).max(100_000),
});
const ProductOut = z.object({
  id: z.string(), sellerId: z.string(), sellerName: z.string(), sellerCity: z.string(), titleEn: z.string(), titleAr: z.string(), description: z.string(), category: z.string(), brand: z.string(),
  price: z.number(), stock: z.number(), inStock: z.boolean(), status: z.string(), shippingFee: z.number(), pickupFee: z.number(), createdAt: z.date(),
});
type ProductRow = {
  id: string; seller_id: string; seller_name: string; seller_city: string; title_en: string; title_ar: string; description: string; category: string; brand: string; price: string; stock: number; status: string;
  shipping_fee: string; pickup_fee: string; created_at: Date;
};
const toProduct = (p: ProductRow) => ({
  id: p.id, sellerId: p.seller_id, sellerName: p.seller_name, sellerCity: p.seller_city, titleEn: p.title_en, titleAr: p.title_ar, description: p.description, category: p.category, brand: p.brand,
  price: Number(p.price), stock: p.stock, inStock: p.stock > 0, status: p.status, shippingFee: Number(p.shipping_fee), pickupFee: Number(p.pickup_fee), createdAt: p.created_at,
});

const ShopOrderOut = z.object({
  id: z.string(), orderId: z.string(), status: z.string(), sellerId: z.string(), sellerName: z.string(), itemsTotal: z.number(), shippingFee: z.number(), total: z.number(),
  fulfilment: z.enum(["delivery", "gym_pickup"]),
  ship: z.object({ name: z.string(), phone: z.string(), city: z.string().nullable(), address: z.string().nullable() }), tracking: z.string().nullable(),
  pickup: z.object({
    gymId: z.string(), gymName: z.string(), branchId: z.string(), branchName: z.string(), address: z.string(), note: z.string(),
    code: z.string().nullable().describe("Only for the buyer: show it at the desk to collect"), arrivedAt: z.date().nullable(),
  }).nullable(),
  items: z.array(z.object({ productId: z.string(), title: z.string(), unitPrice: z.number(), quantity: z.number() })),
  payment: z.object({ status: z.string(), checkoutUrl: z.string().nullable() }), createdAt: z.date(), shippedAt: z.date().nullable(), deliveredAt: z.date().nullable(),
});

// Seller-side transitions. Refunds go through the payment provider. Gym
// pickup orders end at the gym: the desk marks them arrived and collected.
const NEXT: Record<string, ShopStatus[]> = { paid: ["preparing", "shipped"], preparing: ["shipped"], shipped: ["delivered"] };
const NEXT_PICKUP: Record<string, ShopStatus[]> = { paid: ["preparing", "shipped"], preparing: ["shipped"] };
const pickupCode = () => String(randomInt(0, 1_000_000)).padStart(6, "0");

export const shopRoutes: FastifyPluginAsyncZod<{ db: Db; provider: PaymentProvider | null; settings: PaymentSettings; publicApiUrl?: string | undefined }> = async (
  app,
  { db, provider, settings, publicApiUrl },
) => {
  app.addHook("onRequest", app.authenticate);
  const baseUrl = (req: FastifyRequest) => publicApiUrl ?? `${req.protocol}://${req.headers.host}`;

  const shopOn = async (req: FastifyRequest) => {
    const [flags, rules] = await Promise.all([
      db.selectFrom("feature_flags").select(["key", "enabled"]).where("key", "=", "marketplace.supplements").execute(),
      db.selectFrom("feature_flag_rules").selectAll().where("flag_key", "=", "marketplace.supplements").execute(),
    ]);
    const on = evaluateFlags(flags, rules, { userId: req.user.id, country: req.user.country, gymIds: req.authz.gymIds(), cohorts: req.user.cohorts, appVersion: (req.headers["x-app-version"] as string | undefined) ?? null })["marketplace.supplements"];
    if (!on) throw new ApiError(403, "shop_closed", "The shop isn't open yet");
  };
  const mySeller = async (userId: string, approved = true) => {
    const s = await db.selectFrom("sellers").selectAll().where("owner_user_id", "=", userId).executeTakeFirst();
    if (!s) throw notFound("Seller account");
    if (approved && s.status !== "approved") throw forbidden("Your seller account isn't approved yet");
    return s;
  };
  const productBase = () =>
    db.selectFrom("products as p").innerJoin("sellers as s", "s.id", "p.seller_id")
      .select(["p.id", "p.seller_id", "s.name as seller_name", "s.city as seller_city", "p.title_en", "p.title_ar", "p.description", "p.category", "p.brand", "p.price", "p.stock", "p.status", "s.shipping_fee", "s.pickup_fee", "p.created_at"]);

  const loadShopOrders = async (where: { userId?: string; sellerId?: string; id?: string }, limit = 50, cursor?: { createdAt: string; id: string }) => {
    let q = db.selectFrom("shop_orders as so").innerJoin("orders as o", "o.id", "so.order_id").innerJoin("sellers as s", "s.id", "so.seller_id")
      .leftJoin("gym_branches as pb", "pb.id", "so.pickup_branch_id").leftJoin("gyms as pg", "pg.id", "so.pickup_gym_id").leftJoin("gym_pickup_points as pp", "pp.branch_id", "so.pickup_branch_id")
      .select(["so.id", "so.order_id", "so.status", "so.seller_id", "s.name as seller_name", "so.items_total", "so.shipping_fee", "o.amount", "so.ship_name", "so.ship_phone", "so.ship_city", "so.ship_address",
        "so.tracking", "o.status as pay_status", "o.checkout_url", "so.created_at", "so.shipped_at", "so.delivered_at", "so.user_id",
        "so.fulfilment", "so.pickup_gym_id", "so.pickup_branch_id", "so.pickup_code", "so.arrived_at", "pg.name as pickup_gym_name", "pb.name as pickup_branch_name", "pb.address as pickup_address", "pp.note as pickup_note"]);
    if (where.userId) q = q.where("so.user_id", "=", where.userId);
    if (where.sellerId) q = q.where("so.seller_id", "=", where.sellerId).where("so.status", "<>", "awaiting_payment");
    if (where.id) q = q.where("so.id", "=", where.id);
    if (cursor) q = q.where(({ eb, refTuple, tuple }) => eb(refTuple("so.created_at", "so.id"), "<", tuple(new Date(cursor.createdAt), cursor.id)));
    const rows = await q.orderBy("so.created_at", "desc").orderBy("so.id", "desc").limit(limit + 1).execute();
    const items = rows.length
      ? await db.selectFrom("shop_order_items").selectAll().where("shop_order_id", "in", rows.map((r) => r.id)).execute()
      : [];
    return rows.map((r) => ({
      id: r.id, orderId: r.order_id, status: r.status, sellerId: r.seller_id, sellerName: r.seller_name, itemsTotal: Number(r.items_total), shippingFee: Number(r.shipping_fee), total: Number(r.amount),
      fulfilment: r.fulfilment, ship: { name: r.ship_name, phone: r.ship_phone, city: r.ship_city, address: r.ship_address }, tracking: r.tracking,
      pickup: r.fulfilment === "gym_pickup" && r.pickup_gym_id && r.pickup_branch_id
        ? {
          gymId: r.pickup_gym_id, gymName: r.pickup_gym_name ?? "", branchId: r.pickup_branch_id, branchName: r.pickup_branch_name ?? "", address: r.pickup_address ?? "", note: r.pickup_note ?? "",
          // Only the buyer sees the code, and only until the parcel is collected.
          code: where.userId && ["awaiting_payment", "paid", "preparing", "shipped", "at_gym"].includes(r.status) ? r.pickup_code : null, arrivedAt: r.arrived_at,
        }
        : null,
      items: items.filter((i) => i.shop_order_id === r.id).map((i) => ({ productId: i.product_id, title: i.title, unitPrice: Number(i.unit_price), quantity: i.quantity })),
      payment: { status: r.pay_status, checkoutUrl: r.pay_status === "pending" ? r.checkout_url : null }, createdAt: r.created_at, shippedAt: r.shipped_at, deliveredAt: r.delivered_at,
    }));
  };

  // ---------------------------------------------------------------- browse
  app.get(
    "/shop/products",
    {
      schema: {
        tags: ["shop"], summary: "Browse the shop",
        querystring: PageQuery.extend({ category: Category.optional(), q: z.string().trim().max(60).optional(), sellerId: Uuid.optional() }),
        response: { 200: z.object({ items: z.array(ProductOut), nextCursor: z.string().nullable() }), ...errorResponses },
      },
    },
    async (req) => {
      await shopOn(req);
      const { category, q, sellerId, limit } = req.query;
      const c = decodeCursor(req.query.cursor);
      let query = productBase().where("p.status", "=", "active").where("s.status", "=", "approved");
      if (category) query = query.where("p.category", "=", category);
      if (sellerId) query = query.where("p.seller_id", "=", sellerId);
      if (q) {
        const like = `%${q.replace(/[%_\\]/g, "\\$&")}%`;
        query = query.where(sql<boolean>`(p.title_en || ' ' || p.title_ar || ' ' || p.brand) ilike ${like}`);
      }
      if (c) query = query.where(({ eb, refTuple, tuple }) => eb(refTuple("p.created_at", "p.id"), "<", tuple(new Date(c.createdAt), c.id)));
      const rows = await query.orderBy("p.created_at", "desc").orderBy("p.id", "desc").limit(limit + 1).execute();
      const p = page(rows, limit);
      return { items: p.items.map(toProduct), nextCursor: p.nextCursor };
    },
  );
  app.get("/shop/products/:id", { schema: { tags: ["shop"], summary: "One product", params: z.object({ id: Uuid }), response: { 200: ProductOut, ...errorResponses } } }, async (req) => {
    await shopOn(req);
    const p = await productBase().where("p.id", "=", req.params.id).where("p.status", "=", "active").where("s.status", "=", "approved").executeTakeFirst();
    if (!p) throw notFound("Product");
    return toProduct(p);
  });

  // ---------------------------------------------------------------- checkout
  app.post(
    "/shop/checkout",
    {
      schema: {
        tags: ["shop"],
        summary: "Pay for items from one seller. Open payment.checkoutUrl, then poll GET /shop/orders/:id. Give pickupBranchId (from GET /shop/pickup-points) to collect at a gym instead of home delivery.",
        body: z.object({
          items: z.array(z.object({ productId: Uuid, quantity: z.number().int().min(1).max(20) })).min(1).max(30),
          ship: z.object({ name: z.string().trim().min(2).max(80), phone: Phone, city: z.string().trim().min(2).max(60).optional(), address: z.string().trim().min(5).max(300).optional() }),
          pickupBranchId: Uuid.optional(),
          idempotencyKey: z.string().min(8).max(80),
        }).refine((b) => b.pickupBranchId || (b.ship.city && b.ship.address), { message: "Give a city and address, or a gym to collect from", path: ["ship", "address"] }),
        response: { 201: ShopOrderOut, ...errorResponses, 503: errorResponses[400] },
      },
    },
    async (req, reply) => {
      await shopOn(req);
      if (!provider) throw new ApiError(503, "payments_unavailable", "Online payments aren't set up yet");
      const b = req.body;
      const existing = await db.selectFrom("orders as o").innerJoin("shop_orders as so", "so.order_id", "o.id").select("so.id").where("o.user_id", "=", req.user.id).where("o.idempotency_key", "=", b.idempotencyKey).executeTakeFirst();
      if (existing) return reply.code(201).send((await loadShopOrders({ id: existing.id, userId: req.user.id }))[0]!);
      const ids = [...new Set(b.items.map((i) => i.productId))];
      if (ids.length !== b.items.length) throw badRequest("Each product once, with a quantity");
      const order = await db.transaction().execute(async (tx) => {
        let point: { gym_id: string; branch_id: string; capacity: number } | undefined;
        if (b.pickupBranchId) {
          point = await tx.selectFrom("gym_pickup_points as pp").innerJoin("gyms as g", "g.id", "pp.gym_id").innerJoin("gym_branches as gb", "gb.id", "pp.branch_id")
            .select(["pp.gym_id", "pp.branch_id", "pp.capacity"]).where("pp.branch_id", "=", b.pickupBranchId).where("pp.enabled", "=", true)
            .where("g.status", "=", "active").where("g.verification_status", "=", "verified").where("gb.status", "=", "active")
            .forUpdate("pp").executeTakeFirst();
          if (!point) throw notFound("Pickup gym");
          if (await openPickups(tx, point.branch_id) >= point.capacity) throw conflict("This gym can't take more parcels right now. Pick another gym or home delivery.");
        }
        const products = await tx.selectFrom("products as p").innerJoin("sellers as s", "s.id", "p.seller_id")
          .select(["p.id", "p.seller_id", "p.title_en", "p.price", "p.stock", "p.status", "s.status as seller_status", "s.name as seller_name", "s.shipping_fee", "s.pickup_fee", "s.owner_user_id"])
          .where("p.id", "in", ids).forUpdate("p").execute();
        if (products.length !== ids.length || products.some((p) => p.status !== "active" || p.seller_status !== "approved")) throw notFound("Product");
        const sellerIds = new Set(products.map((p) => p.seller_id));
        if (sellerIds.size !== 1) throw badRequest("Check out one seller at a time");
        const seller = products[0]!;
        if (seller.owner_user_id === req.user.id) throw badRequest("You can't buy from your own shop");
        let itemsTotal = 0;
        for (const it of b.items) {
          const p = products.find((x) => x.id === it.productId)!;
          if (p.stock < it.quantity) throw conflict(`${p.title_en}: only ${p.stock} left`);
          itemsTotal += Number(p.price) * it.quantity;
          await tx.updateTable("products").set((eb) => ({ stock: eb("stock", "-", it.quantity) })).where("id", "=", p.id).execute();
        }
        itemsTotal = Math.round(itemsTotal * 100) / 100;
        const fee = Number(point ? seller.pickup_fee : seller.shipping_fee);
        const amount = Math.round((itemsTotal + fee) * 100) / 100;
        const split = splitAmount(itemsTotal, settings.commissionShop); // commission on goods, not delivery
        // The pickup gym's share comes out of GymMate's commission; the seller gets the same either way.
        const gymShare = point ? Math.min(split.commission, Math.round(itemsTotal * Math.min(settings.pickupGymShare, settings.commissionShop) * 100) / 100) : 0;
        const count = b.items.reduce((a, i) => a + i.quantity, 0);
        const o = await tx.insertInto("orders").values({
          user_id: req.user.id, kind: "shop", coach_package_id: null, plan_id: null, payee_type: "seller", payee_id: seller.seller_id,
          title: `${seller.seller_name} · ${count} ${count === 1 ? "item" : "items"}`.slice(0, 120), amount, commission_rate: settings.commissionShop,
          commission_amount: Math.round((split.commission - gymShare) * 100) / 100, payee_amount: Math.round((amount - split.commission) * 100) / 100, provider: provider.name, idempotency_key: b.idempotencyKey,
          partner_gym_id: point?.gym_id ?? null, partner_amount: gymShare,
        }).returningAll().executeTakeFirstOrThrow();
        const so = await tx.insertInto("shop_orders").values({
          order_id: o.id, user_id: req.user.id, seller_id: seller.seller_id, items_total: itemsTotal, shipping_fee: fee,
          ship_name: b.ship.name, ship_phone: b.ship.phone,
          ...(point
            ? { fulfilment: "gym_pickup" as const, pickup_gym_id: point.gym_id, pickup_branch_id: point.branch_id, pickup_code: pickupCode(), ship_city: null, ship_address: null }
            : { ship_city: b.ship.city!, ship_address: b.ship.address! }),
        }).returning("id").executeTakeFirstOrThrow();
        await tx.insertInto("shop_order_items").values(b.items.map((it) => {
          const p = products.find((x) => x.id === it.productId)!;
          return { shop_order_id: so.id, product_id: p.id, title: p.title_en, unit_price: p.price, quantity: it.quantity };
        })).execute();
        return o;
      });
      await openCheckout(db, provider, order, req.user, baseUrl(req));
      const so = await db.selectFrom("shop_orders").select("id").where("order_id", "=", order.id).executeTakeFirstOrThrow();
      return reply.code(201).send((await loadShopOrders({ id: so.id, userId: req.user.id }))[0]!);
    },
  );

  app.get(
    "/shop/pickup-points",
    {
      schema: {
        tags: ["shop"], summary: "Gyms you can collect shop orders from (your own gyms first)",
        querystring: z.object({ q: z.string().trim().max(60).optional() }),
        response: {
          200: z.object({
            items: z.array(z.object({ branchId: z.string(), branchName: z.string(), gymId: z.string(), gymName: z.string(), city: z.string(), address: z.string(), note: z.string(), mine: z.boolean(), full: z.boolean() })),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      await shopOn(req);
      let q = db.selectFrom("gym_pickup_points as pp").innerJoin("gyms as g", "g.id", "pp.gym_id").innerJoin("gym_branches as gb", "gb.id", "pp.branch_id")
        .select((eb) => [
          "pp.branch_id", "gb.name as branch_name", "g.id as gym_id", "g.name as gym_name", "gb.city", "gb.address", "pp.note", "pp.capacity",
          eb.exists(eb.selectFrom("gym_members as gm").select("gm.id").whereRef("gm.gym_id", "=", "g.id").where("gm.user_id", "=", req.user.id).where("gm.status", "<>", "removed")).as("mine"),
          eb.selectFrom("shop_orders as so").select((e) => e.fn.countAll<string>().as("n")).whereRef("so.pickup_branch_id", "=", "pp.branch_id").where("so.status", "in", [...OPEN_PICKUP]).as("open"),
        ])
        .where("pp.enabled", "=", true).where("g.status", "=", "active").where("g.verification_status", "=", "verified").where("gb.status", "=", "active");
      if (req.query.q) {
        const like = `%${req.query.q.replace(/[%_\\]/g, "\\$&")}%`;
        q = q.where(sql<boolean>`(g.name || ' ' || gb.name || ' ' || gb.city) ilike ${like}`);
      }
      const rows = await q.orderBy("g.name").orderBy("gb.name").limit(200).execute();
      const items = rows.map((r) => ({
        branchId: r.branch_id, branchName: r.branch_name, gymId: r.gym_id, gymName: r.gym_name, city: r.city, address: r.address, note: r.note, mine: Boolean(r.mine), full: Number(r.open ?? 0) >= r.capacity,
      }));
      return { items: [...items.filter((i) => i.mine), ...items.filter((i) => !i.mine)] };
    },
  );

  app.get("/shop/orders", { schema: { tags: ["shop"], summary: "My shop orders", querystring: PageQuery, response: { 200: z.object({ items: z.array(ShopOrderOut), nextCursor: z.string().nullable() }), ...errorResponses } } }, async (req) => {
    const c = decodeCursor(req.query.cursor);
    const rows = await loadShopOrders({ userId: req.user.id }, req.query.limit, c);
    const items = rows.slice(0, req.query.limit);
    const last = items.at(-1);
    return { items, nextCursor: rows.length > req.query.limit && last ? Buffer.from(JSON.stringify([last.createdAt.toISOString(), last.id])).toString("base64url") : null };
  });
  app.get("/shop/orders/:id", { schema: { tags: ["shop"], summary: "One of my shop orders", params: z.object({ id: Uuid }), response: { 200: ShopOrderOut, ...errorResponses } } }, async (req) => {
    const [o] = await loadShopOrders({ userId: req.user.id, id: req.params.id });
    if (!o) throw notFound("Order");
    return o;
  });
  app.post("/shop/orders/:id/received", { schema: { tags: ["shop"], summary: "Confirm delivery", params: z.object({ id: Uuid }), response: { 200: ShopOrderOut, ...errorResponses } } }, async (req) => {
    const r = await db.updateTable("shop_orders").set({ status: "delivered", delivered_at: new Date() }).where("id", "=", req.params.id).where("user_id", "=", req.user.id)
      .where("status", "=", "shipped").where("fulfilment", "=", "delivery").executeTakeFirst();
    if (!r.numUpdatedRows) throw conflict("Only shipped home deliveries can be confirmed; gym pickups are confirmed at the desk");
    return (await loadShopOrders({ id: req.params.id, userId: req.user.id }))[0]!;
  });

  app.post(
    "/shop/orders/:id/pickup-code",
    { schema: { tags: ["shop"], summary: "Get a new pickup code (after too many wrong tries at the desk, or if it was seen by someone else)", params: z.object({ id: Uuid }), response: { 200: ShopOrderOut, ...errorResponses } } },
    async (req) => {
      const r = await db.updateTable("shop_orders").set({ pickup_code: pickupCode(), pickup_attempts: 0 }).where("id", "=", req.params.id).where("user_id", "=", req.user.id)
        .where("fulfilment", "=", "gym_pickup").where("status", "in", [...OPEN_PICKUP]).executeTakeFirst();
      if (!r.numUpdatedRows) throw conflict("Only gym pickup orders that aren't collected yet have a code");
      return (await loadShopOrders({ id: req.params.id, userId: req.user.id }))[0]!;
    },
  );

  // ---------------------------------------------------------------- sellers
  app.post(
    "/seller/apply",
    {
      schema: {
        tags: ["shop"], summary: "Apply to sell in the shop (an admin reviews it)",
        body: z.object({
          name: z.string().trim().min(2).max(80), phone: Phone, city: z.string().trim().min(2).max(60), licenseNo: z.string().trim().min(3).max(60), shippingFee: z.number().min(0).max(1000).default(50),
          pickupFee: z.number().min(0).max(1000).default(0).describe("Charged when the member collects at a gym"),
        }),
        response: { 201: SellerOut, ...errorResponses },
      },
    },
    async (req, reply) => {
      const b = req.body;
      const existing = await db.selectFrom("sellers").select(["id", "status"]).where("owner_user_id", "=", req.user.id).executeTakeFirst();
      if (existing && existing.status !== "rejected") throw conflict("You already have a seller account");
      const row = await db.transaction().execute(async (tx) => {
        const values = { name: b.name, phone: b.phone, city: b.city, license_no: b.licenseNo, shipping_fee: b.shippingFee, pickup_fee: b.pickupFee, status: "pending" as const, review_note: null };
        const r = existing
          ? await tx.updateTable("sellers").set(values).where("id", "=", existing.id).returningAll().executeTakeFirstOrThrow()
          : await tx.insertInto("sellers").values({ owner_user_id: req.user.id, ...values }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "seller.applied", entityType: "seller", entityId: r.id, after: b });
        return r;
      });
      return reply.code(201).send(toSeller(row));
    },
  );
  app.get("/seller", { schema: { tags: ["shop"], summary: "My seller account", response: { 200: SellerOut, ...errorResponses } } }, async (req) => toSeller(await mySeller(req.user.id, false)));
  app.patch(
    "/seller",
    { schema: { tags: ["shop"], summary: "Update my shop details", body: z.object({ phone: Phone.optional(), city: z.string().trim().min(2).max(60).optional(), shippingFee: z.number().min(0).max(1000).optional(), pickupFee: z.number().min(0).max(1000).optional() }), response: { 200: SellerOut, ...errorResponses } } },
    async (req) => {
      const s = await mySeller(req.user.id, false);
      const b = req.body;
      const r = await db.updateTable("sellers").set({ ...(b.phone && { phone: b.phone }), ...(b.city && { city: b.city }), ...(b.shippingFee !== undefined && { shipping_fee: b.shippingFee }), ...(b.pickupFee !== undefined && { pickup_fee: b.pickupFee }) })
        .where("id", "=", s.id).returningAll().executeTakeFirstOrThrow();
      return toSeller(r);
    },
  );

  app.get("/seller/products", { schema: { tags: ["shop"], summary: "My products", response: { 200: z.object({ items: z.array(ProductOut) }), ...errorResponses } } }, async (req) => {
    const s = await mySeller(req.user.id, false);
    return { items: (await productBase().where("p.seller_id", "=", s.id).orderBy("p.status").orderBy("p.created_at", "desc").execute()).map(toProduct) };
  });
  app.post("/seller/products", { schema: { tags: ["shop"], summary: "Add a product", body: ProductIn, response: { 201: ProductOut, ...errorResponses } } }, async (req, reply) => {
    const s = await mySeller(req.user.id);
    const b = req.body;
    const id = await db.transaction().execute(async (tx) => {
      const r = await tx.insertInto("products").values({
        seller_id: s.id, title_en: b.titleEn, title_ar: b.titleAr, description: b.description, category: b.category, brand: b.brand, price: b.price, stock: b.stock,
      }).returning("id").executeTakeFirstOrThrow();
      await audit(tx, req.auditCtx, { action: "product.created", entityType: "product", entityId: r.id, after: b });
      return r.id;
    });
    return reply.code(201).send(toProduct((await productBase().where("p.id", "=", id).executeTakeFirstOrThrow())));
  });
  app.patch(
    "/seller/products/:id",
    { schema: { tags: ["shop"], summary: "Edit a product, its stock, or archive it", params: z.object({ id: Uuid }), body: patchOf(ProductIn).extend({ status: z.enum(["active", "archived"]).optional() }), response: { 200: ProductOut, ...errorResponses } } },
    async (req) => {
      const s = await mySeller(req.user.id);
      const b = req.body;
      const before = await db.selectFrom("products").selectAll().where("id", "=", req.params.id).where("seller_id", "=", s.id).executeTakeFirst();
      if (!before) throw notFound("Product");
      if (before.status === "blocked") throw forbidden("This product was blocked by GymMate");
      await db.transaction().execute(async (tx) => {
        await tx.updateTable("products").set({
          ...(b.titleEn !== undefined && { title_en: b.titleEn }), ...(b.titleAr !== undefined && { title_ar: b.titleAr }), ...(b.description !== undefined && { description: b.description }),
          ...(b.category !== undefined && { category: b.category }), ...(b.brand !== undefined && { brand: b.brand }), ...(b.price !== undefined && { price: b.price }),
          ...(b.stock !== undefined && { stock: b.stock }), ...(b.status !== undefined && { status: b.status }),
        }).where("id", "=", before.id).execute();
        await audit(tx, req.auditCtx, { action: "product.updated", entityType: "product", entityId: before.id, after: b });
      });
      return toProduct(await productBase().where("p.id", "=", before.id).executeTakeFirstOrThrow());
    },
  );

  app.get(
    "/seller/orders",
    { schema: { tags: ["shop"], summary: "Orders to fulfil (paid and later)", querystring: PageQuery, response: { 200: z.object({ items: z.array(ShopOrderOut), nextCursor: z.string().nullable() }), ...errorResponses } } },
    async (req) => {
      const s = await mySeller(req.user.id);
      const rows = await loadShopOrders({ sellerId: s.id }, req.query.limit, decodeCursor(req.query.cursor));
      const items = rows.slice(0, req.query.limit);
      const last = items.at(-1);
      return { items, nextCursor: rows.length > req.query.limit && last ? Buffer.from(JSON.stringify([last.createdAt.toISOString(), last.id])).toString("base64url") : null };
    },
  );
  app.post(
    "/seller/orders/:id/status",
    {
      schema: {
        tags: ["shop"], summary: "Move an order along: preparing → shipped (with tracking) → delivered. Gym pickup orders stop at shipped (sent to the gym); the gym desk does the rest.",
        params: z.object({ id: Uuid }), body: z.object({ status: z.enum(["preparing", "shipped", "delivered"]), tracking: z.string().trim().max(120).optional() }),
        response: { 200: ShopOrderOut, ...errorResponses },
      },
    },
    async (req) => {
      const s = await mySeller(req.user.id);
      await db.transaction().execute(async (tx) => {
        const so = await tx.selectFrom("shop_orders").selectAll().where("id", "=", req.params.id).where("seller_id", "=", s.id).forUpdate().executeTakeFirst();
        if (!so) throw notFound("Order");
        if (!((so.fulfilment === "gym_pickup" ? NEXT_PICKUP : NEXT)[so.status] ?? []).includes(req.body.status)) throw conflict(`Can't go from ${so.status} to ${req.body.status}`);
        await tx.updateTable("shop_orders").set({
          status: req.body.status, ...(req.body.tracking !== undefined && { tracking: req.body.tracking }),
          ...(req.body.status === "shipped" && { shipped_at: new Date() }), ...(req.body.status === "delivered" && { delivered_at: new Date() }),
        }).where("id", "=", so.id).execute();
        await audit(tx, req.auditCtx, { action: `shop_order.${req.body.status}`, entityType: "shop_order", entityId: so.id, after: req.body });
        if (req.body.status === "shipped") {
          await notify(tx, so.user_id, {
            type: "shop.shipped",
            titleEn: so.fulfilment === "gym_pickup" ? "Your order is on the way to your gym" : "Your order is on the way",
            titleAr: so.fulfilment === "gym_pickup" ? "طلبك في الطريق للجيم" : "طلبك في الطريق",
            bodyEn: req.body.tracking ? `Tracking: ${req.body.tracking}` : s.name, bodyAr: req.body.tracking ? `رقم التتبع: ${req.body.tracking}` : s.name,
            data: { shopOrderId: so.id }, dedupeKey: `shop:${so.id}:shipped`,
          });
        }
      });
      return (await loadShopOrders({ id: req.params.id }))[0]!;
    },
  );
  app.post(
    "/seller/orders/:id/cancel",
    { schema: { tags: ["shop"], summary: "Cancel a paid order before shipping; the buyer is refunded in full", params: z.object({ id: Uuid }), body: z.object({ reason: z.string().trim().min(3).max(300) }), response: { 200: ShopOrderOut, ...errorResponses, 503: errorResponses[400] } } },
    async (req) => {
      const s = await mySeller(req.user.id);
      const so = await db.selectFrom("shop_orders").select(["id", "order_id", "status"]).where("id", "=", req.params.id).where("seller_id", "=", s.id).executeTakeFirst();
      if (!so) throw notFound("Order");
      if (!["paid", "preparing"].includes(so.status)) throw conflict("Only orders that haven't shipped can be cancelled");
      if (!provider) throw new ApiError(503, "payments_unavailable", "Online payments aren't set up yet");
      await refundOrder(db, provider, so.order_id);
      await audit(db, req.auditCtx, { action: "shop_order.cancelled", entityType: "shop_order", entityId: so.id, after: req.body });
      return (await loadShopOrders({ id: so.id }))[0]!;
    },
  );

  app.get("/seller/wallet", { schema: { tags: ["shop"], summary: "My shop balance", response: { 200: WalletOut, ...errorResponses } } }, async (req) => {
    const s = await mySeller(req.user.id);
    return walletView(db, "seller", s.id, settings.holdDays);
  });
  app.post(
    "/seller/payouts",
    { schema: { tags: ["shop"], summary: "Withdraw the available balance", body: z.object({ amount: z.number().min(100).max(1_000_000).multipleOf(0.01), method: z.enum(["instapay", "bank_transfer", "mobile_wallet"]), destination: z.string().trim().min(4).max(120) }), response: { 201: z.object({ id: z.string(), amount: z.number(), status: z.string() }), ...errorResponses } } },
    async (req, reply) => {
      const s = await mySeller(req.user.id);
      const p = await requestPayout(db, { account: "seller", id: s.id, ...req.body, userId: req.user.id });
      await audit(db, req.auditCtx, { action: "payout.requested", entityType: "payout", entityId: p.id, after: { account: "seller", amount: req.body.amount } });
      return reply.code(201).send({ id: p.id, amount: Number(p.amount), status: p.status });
    },
  );

  // ---------------------------------------------------------------- admin
  app.get(
    "/admin/sellers",
    { schema: { tags: ["admin"], summary: "Seller applications and accounts", querystring: z.object({ status: z.enum(["pending", "approved", "rejected", "suspended"]).default("pending") }), response: { 200: z.object({ items: z.array(SellerOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.admin");
      return { items: (await db.selectFrom("sellers").selectAll().where("status", "=", req.query.status).orderBy("created_at").limit(200).execute()).map(toSeller) };
    },
  );
  app.post(
    "/admin/sellers/:id/review",
    { schema: { tags: ["admin"], summary: "Approve, reject or suspend a seller", params: z.object({ id: Uuid }), body: z.object({ status: z.enum(["approved", "rejected", "suspended"]), note: z.string().trim().max(300).optional() }), response: { 200: SellerOut, ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.admin");
      return db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("sellers").set({ status: req.body.status, review_note: req.body.note ?? null, reviewed_by: req.user.id, reviewed_at: new Date() }).where("id", "=", req.params.id).returningAll().executeTakeFirst();
        if (!r) throw notFound("Seller");
        if (req.body.status === "approved") {
          await tx.insertInto("user_roles").values({ user_id: r.owner_user_id, role_code: "supplement_seller" }).onConflict((oc) => oc.doNothing()).execute();
        }
        await notify(tx, r.owner_user_id, {
          type: `seller.${req.body.status}`,
          titleEn: req.body.status === "approved" ? "Your shop is approved" : req.body.status === "rejected" ? "Your seller application was declined" : "Your shop was suspended",
          titleAr: req.body.status === "approved" ? "تمت الموافقة على متجرك" : req.body.status === "rejected" ? "طلب البيع اترفض" : "متجرك اتوقف",
          bodyEn: req.body.note ?? "", bodyAr: req.body.note ?? "", data: { sellerId: r.id },
        });
        await audit(tx, req.auditCtx, { action: `seller.${req.body.status}`, entityType: "seller", entityId: r.id, after: req.body });
        return toSeller(r);
      });
    },
  );
  app.post(
    "/admin/products/:id/block",
    { schema: { tags: ["admin"], summary: "Block or unblock a product (fake, unsafe or banned items)", params: z.object({ id: Uuid }), body: z.object({ blocked: z.boolean(), reason: z.string().trim().min(3).max(300) }), response: { 200: z.object({ id: z.string(), status: z.string() }), ...errorResponses } } },
    async (req) => {
      req.authz.requirePlatform("platform.admin");
      const r = await db.updateTable("products").set({ status: req.body.blocked ? "blocked" : "archived" }).where("id", "=", req.params.id).returning(["id", "status"]).executeTakeFirst();
      if (!r) throw notFound("Product");
      await audit(db, req.auditCtx, { action: req.body.blocked ? "product.blocked" : "product.unblocked", entityType: "product", entityId: r.id, after: req.body });
      return r;
    },
  );
};

