import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { distanceM } from "../lib/qr.js";
import { crowdLevel, insideByBranch } from "../services/crowd.js";
import { bestOffer, localDate, publicOffers } from "../services/memberships.js";
import { errorResponses } from "./schemas.js";

const GymCard = z.object({
  gymId: z.string(),
  gymName: z.string(),
  branchId: z.string(),
  branchName: z.string(),
  city: z.string(),
  address: z.string(),
  latitude: z.number().nullable(),
  longitude: z.number().nullable(),
  distanceM: z.number().nullable(),
  photoUrls: z.array(z.string()),
  openingHours: z.unknown(),
  currency: z.string(),
  crowd: z.object({ level: z.enum(["quiet", "moderate", "busy"]), inside: z.number(), capacity: z.number().nullable() }),
  plans: z.array(z.object({
    id: z.string(), nameAr: z.string(), nameEn: z.string(), durationDays: z.number(), price: z.number(), sellOnline: z.boolean(),
    // The best open offer on this plan today: its price after the offer, and the offer's name and last day.
    offerPrice: z.number().nullable(), offerName: z.string().nullable(), offerEndsOn: z.string().nullable(),
  })),
  // Open offers (no code needed) the gym runs today.
  offers: z.array(z.object({ id: z.string(), name: z.string(), kind: z.enum(["percent", "amount"]), value: z.number(), planIds: z.array(z.string()), endsOn: z.string().nullable() })),
});

/** Public gym directory for members: nearest first, with prices, the gym's offers and how busy each branch is now. */
export const discoverRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  app.get(
    "/discover/gyms",
    {
      schema: {
        tags: ["discover"],
        summary: "Gyms near you",
        description: "Branches of listed, active gyms. With lat/lng they come nearest first and carry a distance.",
        querystring: z.object({
          lat: z.coerce.number().min(-90).max(90).optional(),
          lng: z.coerce.number().min(-180).max(180).optional(),
          q: z.string().trim().max(60).optional(),
          limit: z.coerce.number().int().min(1).max(50).default(20),
        }),
        response: { 200: z.object({ items: z.array(GymCard) }), ...errorResponses },
      },
    },
    async (req) => {
      const { lat, lng, q, limit } = req.query;
      let query = db
        .selectFrom("gym_branches as b")
        .innerJoin("gyms as g", "g.id", "b.gym_id")
        .select(["b.id", "b.gym_id", "b.name", "b.city", "b.address", "b.latitude", "b.longitude", "b.photo_urls", "b.opening_hours", "b.capacity", "g.name as gym_name", "g.currency"])
        .where("b.status", "=", "active")
        .where("g.status", "=", "active")
        .where("g.listed", "=", true)
        .where("g.verification_status", "=", "verified");
      if (q) {
        const like = `%${q.replace(/[%_\\]/g, (c) => `\\${c}`)}%`;
        query = query.where((eb) => eb.or([eb("g.name", "ilike", like), eb("b.name", "ilike", like), eb("b.city", "ilike", like), eb("b.address", "ilike", like)]));
      }
      const rows = await query.limit(500).execute();
      const near = lat !== undefined && lng !== undefined;
      const ranked = rows
        .map((r) => ({ r, d: near && r.latitude !== null && r.longitude !== null ? Math.round(distanceM(lat, lng, r.latitude, r.longitude)) : null }))
        .sort((a, b) => (a.d ?? Infinity) - (b.d ?? Infinity) || a.r.gym_name.localeCompare(b.r.gym_name))
        .slice(0, limit);

      const gymIds = [...new Set(ranked.map((x) => x.r.gym_id))];
      const plans = gymIds.length
        ? await db.selectFrom("membership_plans").select(["id", "gym_id", "name_ar", "name_en", "duration_days", "price", "sell_online"])
            .where("gym_id", "in", gymIds).where("status", "=", "active").orderBy("price").execute()
        : [];
      const inside = await insideByBranch(db, ranked.map((x) => x.r.id));
      const today = localDate();
      const offers = await publicOffers(db, gymIds, today);

      return {
        items: ranked.map(({ r, d }) => {
          const n = inside.get(r.id) ?? 0;
          const gymOffers = offers.filter((o) => o.gym_id === r.gym_id);
          return {
            gymId: r.gym_id, gymName: r.gym_name, branchId: r.id, branchName: r.name, city: r.city, address: r.address,
            latitude: r.latitude, longitude: r.longitude, distanceM: d, photoUrls: r.photo_urls, openingHours: r.opening_hours, currency: r.currency,
            crowd: { level: crowdLevel(n, r.capacity), inside: n, capacity: r.capacity },
            plans: plans.filter((p) => p.gym_id === r.gym_id).slice(0, 6).map((p) => {
              const price = Number(p.price);
              const best = bestOffer(gymOffers, p.id, price, today);
              return {
                id: p.id, nameAr: p.name_ar, nameEn: p.name_en, durationDays: p.duration_days, price, sellOnline: p.sell_online,
                offerPrice: best ? Math.round((price - best.discount) * 100) / 100 : null, offerName: best?.offer.name ?? null, offerEndsOn: best?.offer.ends_on ?? null,
              };
            }),
            offers: gymOffers.map((o) => ({ id: o.id, name: o.name, kind: o.kind, value: Number(o.value), planIds: o.plan_ids, endsOn: o.ends_on })),
          };
        }),
      };
    },
  );
};
