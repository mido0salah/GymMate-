import { createHash, randomBytes } from "node:crypto";
import { z } from "zod";
import { sql } from "kysely";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { audit } from "../lib/audit.js";
import { ApiError, badRequest, conflict, forbidden, notFound } from "../lib/errors.js";
import { verifyMemberToken } from "../lib/qr.js";
import { localDate, recordCheckIn } from "../services/memberships.js";
import { Uuid, errorResponses, patchOf } from "./schemas.js";

// The gym's brand in the member app, the desk cashier (canteen, supplements,
// lockers) with stock, and door devices that open for a valid member QR.

const Money = z.number().min(0).max(1_000_000).multipleOf(0.01);
const DateStr = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const GymParams = z.object({ gymId: Uuid });
const PayMethod = z.enum(["cash", "card", "wallet", "bank_transfer"]);
const Category = z.enum(["drinks", "snacks", "supplements", "gear", "services", "other"]);
const round2 = (n: number) => Math.round(n * 100) / 100;
const hashKey = (k: string) => createHash("sha256").update(k).digest("hex");

const BrandOut = z.object({ logoUrl: z.string().nullable(), brandColor: z.string().nullable(), tagline: z.string() });
const ProductOut = z.object({
  id: z.string(), name: z.string(), category: z.string(), price: z.number(), cost: z.number(), stock: z.number().nullable(), lowStockAt: z.number(),
  low: z.boolean(), barcode: z.string().nullable(), status: z.string(),
});
type ProductRow = { id: string; name: string; category: string; price: string; cost: string; stock: number | null; low_stock_at: number; barcode: string | null; status: string };
const toProduct = (p: ProductRow) => ({
  id: p.id, name: p.name, category: p.category, price: Number(p.price), cost: Number(p.cost), stock: p.stock, lowStockAt: p.low_stock_at,
  low: p.stock !== null && p.stock <= p.low_stock_at, barcode: p.barcode, status: p.status,
});
const SaleOut = z.object({
  id: z.string(), total: z.number(), profit: z.number(), method: z.string(), memberId: z.string().nullable(), memberName: z.string().nullable(), soldBy: z.string().nullable(),
  soldByName: z.string().nullable(), voided: z.boolean(), voidReason: z.string().nullable(), createdAt: z.date(),
  items: z.array(z.object({ productId: z.string().nullable(), name: z.string(), qty: z.number(), unitPrice: z.number() })),
});

export const gymPosRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);
  const today = () => localDate();

  // --------------------------------------------------------------- brand
  app.get(
    "/gyms/:gymId/brand",
    { schema: { tags: ["gym brand"], params: GymParams, response: { 200: BrandOut, ...errorResponses } } },
    async (req) => {
      req.authz.require("gym.read", req.params.gymId);
      const g = await db.selectFrom("gyms").select(["logo_url", "brand_color", "tagline"]).where("id", "=", req.params.gymId).executeTakeFirst();
      if (!g) throw notFound("Gym");
      return { logoUrl: g.logo_url, brandColor: g.brand_color, tagline: g.tagline };
    },
  );

  app.patch(
    "/gyms/:gymId/brand",
    {
      schema: {
        tags: ["gym brand"], summary: "Logo (https link), colour and a short line members see in the app", params: GymParams,
        body: z.object({
          logoUrl: z.string().url().max(500).refine((u) => u.startsWith("https://"), "Use an https link").nullable().optional(),
          brandColor: z.string().regex(/^#[0-9A-Fa-f]{6}$/).nullable().optional(),
          tagline: z.string().trim().max(120).optional(),
        }),
        response: { 200: BrandOut, ...errorResponses },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      req.authz.require("gym.brand", gymId);
      const b = req.body;
      const g = await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gyms").set({
          ...(b.logoUrl !== undefined && { logo_url: b.logoUrl }), ...(b.brandColor !== undefined && { brand_color: b.brandColor }), ...(b.tagline !== undefined && { tagline: b.tagline }),
        }).where("id", "=", gymId).returning(["logo_url", "brand_color", "tagline"]).executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "gym.brand_updated", entityType: "gym", entityId: gymId, gymId, after: b });
        return r;
      });
      return { logoUrl: g.logo_url, brandColor: g.brand_color, tagline: g.tagline };
    },
  );

  // ------------------------------------------------------------ products
  const canSell = (req: { authz: { scopeIn: (p: string, g: string) => unknown } }, gymId: string) => {
    if (!req.authz.scopeIn("pos.sell", gymId) && !req.authz.scopeIn("pos.manage", gymId)) throw forbidden();
  };

  app.get(
    "/gyms/:gymId/products",
    {
      schema: {
        tags: ["gym cashier"], params: GymParams, querystring: z.object({ all: z.coerce.boolean().default(false) }),
        response: { 200: z.object({ items: z.array(ProductOut) }), ...errorResponses },
      },
    },
    async (req) => {
      canSell(req, req.params.gymId);
      let q = db.selectFrom("gym_products").selectAll().where("gym_id", "=", req.params.gymId);
      if (!req.query.all) q = q.where("status", "=", "active");
      return { items: (await q.orderBy("category").orderBy("name").execute()).map(toProduct) };
    },
  );

  const ProductIn = z.object({
    name: z.string().trim().min(1).max(80), category: Category.default("other"), price: Money, cost: Money.default(0),
    stock: z.number().int().min(0).max(100_000).nullable().default(null), lowStockAt: z.number().int().min(0).max(10_000).default(5),
    barcode: z.string().trim().min(3).max(40).nullable().default(null),
  });
  const uniqueBarcode = (e: unknown) => {
    if ((e as { code?: string }).code === "23505") throw conflict("Another item has that barcode");
    throw e;
  };

  app.post(
    "/gyms/:gymId/products",
    { schema: { tags: ["gym cashier"], params: GymParams, body: ProductIn, response: { 201: ProductOut, ...errorResponses } } },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("pos.manage", gymId);
      const b = req.body;
      const p = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_products").values({
          gym_id: gymId, name: b.name, category: b.category, price: b.price, cost: b.cost, stock: b.stock, low_stock_at: b.lowStockAt, barcode: b.barcode,
        }).returningAll().executeTakeFirstOrThrow().catch(uniqueBarcode);
        if (b.stock) await tx.insertInto("gym_stock_moves").values({ gym_id: gymId, product_id: r.id, qty: b.stock, reason: "restock", note: "Opening stock", created_by: req.user.id }).execute();
        await audit(tx, req.auditCtx, { action: "product.created", entityType: "gym_product", entityId: r.id, gymId, after: b });
        return r;
      });
      return reply.code(201).send(toProduct(p));
    },
  );

  app.patch(
    "/gyms/:gymId/products/:productId",
    {
      schema: {
        tags: ["gym cashier"], summary: "Change an item (stock is changed with the stock endpoint)", params: z.object({ gymId: Uuid, productId: Uuid }),
        body: patchOf(ProductIn.omit({ stock: true })).extend({ status: z.enum(["active", "archived"]).optional(), tracked: z.boolean().optional() }),
        response: { 200: ProductOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, productId } = req.params;
      req.authz.require("pos.manage", gymId);
      const b = req.body;
      const p = await db.transaction().execute(async (tx) => {
        const cur = await tx.selectFrom("gym_products").select(["id", "stock"]).where("id", "=", productId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!cur) throw notFound("Item");
        const r = await tx.updateTable("gym_products").set({
          ...(b.name !== undefined && { name: b.name }), ...(b.category !== undefined && { category: b.category }), ...(b.price !== undefined && { price: b.price }),
          ...(b.cost !== undefined && { cost: b.cost }), ...(b.lowStockAt !== undefined && { low_stock_at: b.lowStockAt }), ...(b.barcode !== undefined && { barcode: b.barcode }),
          ...(b.status !== undefined && { status: b.status }),
          ...(b.tracked === false && { stock: null }), ...(b.tracked === true && cur.stock === null && { stock: 0 }),
        }).where("id", "=", cur.id).returningAll().executeTakeFirstOrThrow().catch(uniqueBarcode);
        await audit(tx, req.auditCtx, { action: "product.updated", entityType: "gym_product", entityId: cur.id, gymId, after: b });
        return r;
      });
      return toProduct(p);
    },
  );

  app.post(
    "/gyms/:gymId/products/:productId/stock",
    {
      schema: {
        tags: ["gym cashier"], summary: "Add stock that arrived (restock), or set the counted amount (count)", params: z.object({ gymId: Uuid, productId: Uuid }),
        body: z.object({ kind: z.enum(["restock", "count"]), qty: z.number().int().min(0).max(100_000), note: z.string().trim().max(200).default("") }),
        response: { 200: ProductOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, productId } = req.params;
      req.authz.require("pos.manage", gymId);
      const b = req.body;
      const p = await db.transaction().execute(async (tx) => {
        const cur = await tx.selectFrom("gym_products").selectAll().where("id", "=", productId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!cur) throw notFound("Item");
        if (cur.stock === null) throw conflict("This item's stock isn't counted");
        const delta = b.kind === "restock" ? b.qty : b.qty - cur.stock;
        if (b.kind === "restock" && b.qty === 0) throw badRequest("How many arrived?");
        if (delta === 0) return cur;
        const r = await tx.updateTable("gym_products").set({ stock: cur.stock + delta }).where("id", "=", cur.id).returningAll().executeTakeFirstOrThrow();
        await tx.insertInto("gym_stock_moves").values({ gym_id: gymId, product_id: cur.id, qty: delta, reason: b.kind, note: b.note, created_by: req.user.id }).execute();
        return r;
      });
      return toProduct(p);
    },
  );

  app.get(
    "/gyms/:gymId/products/:productId/moves",
    {
      schema: {
        tags: ["gym cashier"], params: z.object({ gymId: Uuid, productId: Uuid }),
        response: { 200: z.object({ items: z.array(z.object({ qty: z.number(), reason: z.string(), note: z.string(), byName: z.string().nullable(), at: z.date() })) }), ...errorResponses },
      },
    },
    async (req) => {
      req.authz.require("pos.manage", req.params.gymId);
      const r = await db.selectFrom("gym_stock_moves as m").leftJoin("profiles as p", "p.user_id", "m.created_by")
        .select(["m.qty", "m.reason", "m.note", "p.display_name", "m.created_at"])
        .where("m.gym_id", "=", req.params.gymId).where("m.product_id", "=", req.params.productId).orderBy("m.created_at", "desc").limit(50).execute();
      return { items: r.map((x) => ({ qty: x.qty, reason: x.reason, note: x.note, byName: x.display_name, at: x.created_at })) };
    },
  );

  // --------------------------------------------------------------- sales
  const saleBase = () => db.selectFrom("gym_sales as s").leftJoin("gym_members as gm", "gm.id", "s.member_id").leftJoin("profiles as p", "p.user_id", "s.sold_by")
    .select(["s.id", "s.total", "s.cost_total", "s.method", "s.member_id", "gm.full_name", "s.sold_by", "p.display_name", "s.voided_at", "s.void_reason", "s.created_at"]);
  const withItems = async (rows: Awaited<ReturnType<ReturnType<typeof saleBase>["execute"]>>) => {
    const items = rows.length
      ? await db.selectFrom("gym_sale_items").selectAll().where("sale_id", "in", rows.map((r) => r.id)).execute()
      : [];
    return rows.map((s) => ({
      id: s.id, total: Number(s.total), profit: round2(Number(s.total) - Number(s.cost_total)), method: s.method, memberId: s.member_id, memberName: s.full_name,
      soldBy: s.sold_by, soldByName: s.display_name, voided: !!s.voided_at, voidReason: s.void_reason, createdAt: s.created_at,
      items: items.filter((i) => i.sale_id === s.id).map((i) => ({ productId: i.product_id, name: i.name, qty: i.qty, unitPrice: Number(i.unit_price) })),
    }));
  };

  app.post(
    "/gyms/:gymId/sales",
    {
      schema: {
        tags: ["gym cashier"], summary: "Sell items at the desk; counts as a payment (receipt, income, cash close)", params: GymParams,
        body: z.object({
          branchId: Uuid.nullable().default(null), memberId: Uuid.nullable().default(null), method: PayMethod.default("cash"),
          items: z.array(z.object({ productId: Uuid, qty: z.number().int().min(1).max(1000) })).min(1).max(50),
        }),
        response: { 201: SaleOut.extend({ paymentId: z.string().nullable(), lowStock: z.array(z.object({ name: z.string(), stock: z.number() })) }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      const b = req.body;
      if (b.branchId) {
        if (!req.authz.can("pos.sell", gymId, b.branchId) && !req.authz.can("pos.manage", gymId, b.branchId)) throw forbidden();
      } else canSell(req, gymId);
      const { saleId, paymentId, low } = await db.transaction().execute(async (tx) => {
        if (b.memberId) {
          const m = await tx.selectFrom("gym_members").select("id").where("id", "=", b.memberId).where("gym_id", "=", gymId).executeTakeFirst();
          if (!m) throw notFound("Member");
        }
        const qty = new Map<string, number>();
        for (const i of b.items) qty.set(i.productId, (qty.get(i.productId) ?? 0) + i.qty);
        const products = await tx.selectFrom("gym_products").selectAll().where("gym_id", "=", gymId).where("id", "in", [...qty.keys()]).orderBy("id").forUpdate().execute();
        if (products.length !== qty.size) throw notFound("Item");
        const short = products.filter((p) => p.status !== "active" || (p.stock !== null && p.stock < qty.get(p.id)!));
        if (short.length) {
          throw new ApiError(409, "out_of_stock", `Not enough in stock: ${short.map((p) => `${p.name} (${p.stock ?? 0})`).join(", ")}`, {
            items: short.map((p) => ({ productId: p.id, name: p.name, stock: p.stock })),
          });
        }
        const total = round2(products.reduce((s, p) => s + Number(p.price) * qty.get(p.id)!, 0));
        const cost = round2(products.reduce((s, p) => s + Number(p.cost) * qty.get(p.id)!, 0));
        const sale = await tx.insertInto("gym_sales").values({
          gym_id: gymId, branch_id: b.branchId, member_id: b.memberId, total, cost_total: cost, method: b.method, sold_by: req.user.id,
        }).returning("id").executeTakeFirstOrThrow();
        await tx.insertInto("gym_sale_items").values(products.map((p) => ({
          sale_id: sale.id, product_id: p.id, name: p.name, qty: qty.get(p.id)!, unit_price: p.price, unit_cost: p.cost,
        }))).execute();
        const low: { name: string; stock: number }[] = [];
        for (const p of products.filter((x) => x.stock !== null)) {
          const left = p.stock! - qty.get(p.id)!;
          await tx.updateTable("gym_products").set({ stock: left }).where("id", "=", p.id).execute();
          await tx.insertInto("gym_stock_moves").values({ gym_id: gymId, product_id: p.id, qty: -qty.get(p.id)!, reason: "sale", sale_id: sale.id, created_by: req.user.id }).execute();
          if (left <= p.low_stock_at) low.push({ name: p.name, stock: left });
        }
        let paymentId: string | null = null;
        if (total > 0) {
          const pay = await tx.insertInto("gym_payments").values({
            gym_id: gymId, branch_id: b.branchId, member_id: b.memberId, amount: total, method: b.method, received_by: req.user.id, sale_id: sale.id,
            note: products.map((p) => `${p.name} × ${qty.get(p.id)}`).join("، ").slice(0, 300),
          }).returning("id").executeTakeFirstOrThrow();
          paymentId = pay.id;
        }
        return { saleId: sale.id, paymentId, low };
      });
      const [sale] = await withItems(await saleBase().where("s.id", "=", saleId).execute());
      return reply.code(201).send({ ...sale!, paymentId, lowStock: low });
    },
  );

  app.get(
    "/gyms/:gymId/sales",
    {
      schema: {
        tags: ["gym cashier"], summary: "A day's sales with totals (the desk sees their own)", params: GymParams, querystring: z.object({ date: DateStr.optional() }),
        response: {
          200: z.object({
            date: z.string(), total: z.number(), profit: z.number(), count: z.number(), byMethod: z.record(z.string(), z.number()),
            top: z.array(z.object({ name: z.string(), qty: z.number(), amount: z.number() })), items: z.array(SaleOut),
          }),
          ...errorResponses,
        },
      },
    },
    async (req) => {
      const gymId = req.params.gymId;
      canSell(req, gymId);
      const date = req.query.date ?? today();
      let q = saleBase().where("s.gym_id", "=", gymId).where(sql<boolean>`(s.created_at at time zone 'Africa/Cairo')::date = ${date}::date`);
      if (!req.authz.scopeIn("pos.manage", gymId)) q = q.where("s.sold_by", "=", req.user.id);
      const sales = await withItems(await q.orderBy("s.created_at", "desc").execute());
      const live = sales.filter((s) => !s.voided);
      const byMethod: Record<string, number> = {};
      const top = new Map<string, { name: string; qty: number; amount: number }>();
      for (const s of live) {
        byMethod[s.method] = round2((byMethod[s.method] ?? 0) + s.total);
        for (const i of s.items) {
          const t = top.get(i.name) ?? { name: i.name, qty: 0, amount: 0 };
          t.qty += i.qty;
          t.amount = round2(t.amount + i.qty * i.unitPrice);
          top.set(i.name, t);
        }
      }
      return {
        date, total: round2(live.reduce((s, x) => s + x.total, 0)), profit: round2(live.reduce((s, x) => s + x.profit, 0)), count: live.length, byMethod,
        top: [...top.values()].sort((a, b) => b.amount - a.amount).slice(0, 10), items: sales,
      };
    },
  );

  app.post(
    "/gyms/:gymId/sales/:saleId/void",
    {
      schema: {
        tags: ["gym cashier"], summary: "Undo a sale: items go back in stock and the money is recorded as a refund (an expense)", params: z.object({ gymId: Uuid, saleId: Uuid }),
        body: z.object({ reason: z.string().trim().min(3).max(200) }), response: { 200: SaleOut, ...errorResponses },
      },
    },
    async (req) => {
      const { gymId, saleId } = req.params;
      req.authz.require("pos.manage", gymId);
      await db.transaction().execute(async (tx) => {
        const s = await tx.selectFrom("gym_sales").selectAll().where("id", "=", saleId).where("gym_id", "=", gymId).forUpdate().executeTakeFirst();
        if (!s) throw notFound("Sale");
        if (s.voided_at) throw conflict("This sale is already undone");
        await tx.updateTable("gym_sales").set({ voided_at: sql`now()`, voided_by: req.user.id, void_reason: req.body.reason }).where("id", "=", s.id).execute();
        const items = await tx.selectFrom("gym_sale_items").selectAll().where("sale_id", "=", s.id).execute();
        for (const i of items) {
          if (!i.product_id) continue;
          const r = await tx.updateTable("gym_products").set({ stock: sql`stock + ${i.qty}` }).where("id", "=", i.product_id).where("stock", "is not", null).returning("id").executeTakeFirst();
          if (r) await tx.insertInto("gym_stock_moves").values({ gym_id: gymId, product_id: i.product_id, qty: i.qty, reason: "void", sale_id: s.id, note: req.body.reason, created_by: req.user.id }).execute();
        }
        if (Number(s.total) > 0) {
          await tx.insertInto("gym_expenses").values({
            gym_id: gymId, branch_id: s.branch_id, category: "other", amount: s.total, method: s.method, spent_on: today(), note: `مرتجع كاشير: ${req.body.reason}`.slice(0, 300),
            created_by: req.user.id,
          }).execute();
        }
        await audit(tx, req.auditCtx, { action: "sale.voided", entityType: "gym_sale", entityId: s.id, gymId, after: req.body });
      });
      const [sale] = await withItems(await saleBase().where("s.id", "=", saleId).execute());
      return sale!;
    },
  );

  // -------------------------------------------------------- door devices
  const DeviceOut = z.object({ id: z.string(), branchId: z.string(), name: z.string(), keyHint: z.string(), status: z.string(), lastSeenAt: z.date().nullable(), createdAt: z.date() });
  const toDevice = (d: { id: string; branch_id: string; name: string; key_hint: string; status: string; last_seen_at: Date | null; created_at: Date }) => ({
    id: d.id, branchId: d.branch_id, name: d.name, keyHint: d.key_hint, status: d.status, lastSeenAt: d.last_seen_at, createdAt: d.created_at,
  });

  app.get(
    "/gyms/:gymId/devices",
    { schema: { tags: ["gym doors"], params: GymParams, response: { 200: z.object({ items: z.array(DeviceOut) }), ...errorResponses } } },
    async (req) => {
      req.authz.require("gym.brand", req.params.gymId);
      return { items: (await db.selectFrom("gym_devices").selectAll().where("gym_id", "=", req.params.gymId).orderBy("created_at").execute()).map(toDevice) };
    },
  );

  app.post(
    "/gyms/:gymId/devices",
    {
      schema: {
        tags: ["gym doors"], summary: "Register a door device (turnstile); its key is shown only once", params: GymParams,
        body: z.object({ branchId: Uuid, name: z.string().trim().min(1).max(60) }), response: { 201: DeviceOut.extend({ key: z.string() }), ...errorResponses },
      },
    },
    async (req, reply) => {
      const gymId = req.params.gymId;
      req.authz.require("gym.brand", gymId);
      const br = await db.selectFrom("gym_branches").select("id").where("id", "=", req.body.branchId).where("gym_id", "=", gymId).executeTakeFirst();
      if (!br) throw notFound("Branch");
      const key = `gmd_${randomBytes(24).toString("base64url")}`;
      const d = await db.transaction().execute(async (tx) => {
        const r = await tx.insertInto("gym_devices").values({
          gym_id: gymId, branch_id: br.id, name: req.body.name, key_hash: hashKey(key), key_hint: key.slice(-4), created_by: req.user.id,
        }).returningAll().executeTakeFirstOrThrow();
        await audit(tx, req.auditCtx, { action: "device.created", entityType: "gym_device", entityId: r.id, gymId, after: { name: req.body.name } });
        return r;
      });
      return reply.code(201).send({ ...toDevice(d), key });
    },
  );

  app.post(
    "/gyms/:gymId/devices/:deviceId/revoke",
    { schema: { tags: ["gym doors"], params: z.object({ gymId: Uuid, deviceId: Uuid }), response: { 200: DeviceOut, ...errorResponses } } },
    async (req) => {
      const { gymId, deviceId } = req.params;
      req.authz.require("gym.brand", gymId);
      const d = await db.transaction().execute(async (tx) => {
        const r = await tx.updateTable("gym_devices").set({ status: "revoked" }).where("id", "=", deviceId).where("gym_id", "=", gymId).returningAll().executeTakeFirst();
        if (!r) throw notFound("Device");
        await audit(tx, req.auditCtx, { action: "device.revoked", entityType: "gym_device", entityId: r.id, gymId });
        return r;
      });
      return toDevice(d);
    },
  );
};

/** Called by the door itself with its key: open or not for a scanned member QR. No user sign-in. */
export const doorRoutes: FastifyPluginAsyncZod<{ db: Db; qrSecret: string }> = async (app, { db, qrSecret }) => {
  app.post(
    "/door/check",
    {
      schema: {
        tags: ["gym doors"], summary: "A turnstile asks whether to open for a member QR (send the device key in x-device-key)",
        description: "Opens for a valid visit, and again for a member re-entering within 2 hours. Every attempt is stored like a desk scan.",
        headers: z.object({ "x-device-key": z.string().min(10).max(100) }),
        body: z.object({ code: z.string().trim().min(4).max(200) }),
        response: { 200: z.object({ open: z.boolean(), result: z.string(), memberName: z.string().nullable(), message: z.string() }), 401: errorResponses[401] },
      },
      config: { rateLimit: { max: 120, timeWindow: "1 minute" } },
    },
    async (req, reply) => {
      const dev = await db.selectFrom("gym_devices").selectAll().where("key_hash", "=", hashKey(req.headers["x-device-key"])).where("status", "=", "active").executeTakeFirst();
      if (!dev) return reply.code(401).send({ error: { code: "unauthorized", message: "Unknown or revoked device" } });
      await db.updateTable("gym_devices").set({ last_seen_at: sql`now()` }).where("id", "=", dev.id).execute();
      let memberId: string | null = null;
      let forced: "invalid_code" | undefined;
      const v = req.body.code.startsWith("GM1.") ? verifyMemberToken(qrSecret, req.body.code) : null;
      if (v?.ok) memberId = v.memberId;
      else forced = "invalid_code";
      const r = await db.transaction().execute((tx) =>
        recordCheckIn(tx, { gymId: dev.gym_id, branchId: dev.branch_id, memberId, method: "member_qr", device: { platform: "door", model: dev.name.slice(0, 60) }, staffUserId: null, ...(forced && { forced }), today: localDate() }),
      );
      const open = r.result === "ok" || r.result === "duplicate";
      const msg: Record<string, string> = {
        ok: "أهلاً", duplicate: "أهلاً تاني", expired: "الاشتراك خلص، كلم الريسبشن", frozen: "الاشتراك متجمد", no_membership: "مفيش اشتراك",
        not_started: "الاشتراك لسه مبدأش", visit_limit: "الزيارات خلصت", suspended: "الاشتراك موقوف", banned: "ممنوع الدخول", invalid_code: "الكود مش صحيح",
      };
      return { open, result: r.result, memberName: r.memberName, message: msg[r.result] ?? r.result };
    },
  );
};
