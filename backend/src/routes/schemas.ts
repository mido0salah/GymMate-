import { z } from "zod";

export const Uuid = z.string().uuid();
export const ErrorBody = z.object({
  error: z.object({ code: z.string(), message: z.string(), details: z.unknown().optional() }),
});
export const errorResponses = { 400: ErrorBody, 401: ErrorBody, 403: ErrorBody, 404: ErrorBody, 409: ErrorBody };

export const GymOut = z.object({
  id: z.string(),
  name: z.string(),
  slug: z.string(),
  ownerUserId: z.string(),
  city: z.string(),
  currency: z.string(),
  status: z.string(),
  listed: z.boolean(),
  /** pending until GymMate checks the gym; only verified gyms are listed and sell online. */
  verificationStatus: z.enum(["pending", "verified", "rejected"]),
  verificationNote: z.string().nullable(),
  createdAt: z.date(),
});

export const BranchOut = z.object({
  id: z.string(),
  gymId: z.string(),
  name: z.string(),
  city: z.string(),
  address: z.string(),
  latitude: z.number().nullable(),
  longitude: z.number().nullable(),
  timezone: z.string(),
  openingHours: z.unknown(),
  status: z.string(),
  capacity: z.number().nullable(),
  photoUrls: z.array(z.string()),
});

export const toGym = (g: {
  id: string; name: string; slug: string; owner_user_id: string; city: string; currency: string; status: string; listed: boolean;
  verification_status: "pending" | "verified" | "rejected"; verification_note: string | null; created_at: Date;
}) => ({
  id: g.id, name: g.name, slug: g.slug, ownerUserId: g.owner_user_id, city: g.city, currency: g.currency, status: g.status,
  listed: g.listed, verificationStatus: g.verification_status, verificationNote: g.verification_note, createdAt: g.created_at,
});

export const toBranch = (b: {
  id: string; gym_id: string; name: string; city: string; address: string; latitude: number | null; longitude: number | null;
  timezone: string; opening_hours: unknown; status: string; capacity: number | null; photo_urls: string[];
}) => ({
  id: b.id, gymId: b.gym_id, name: b.name, city: b.city, address: b.address, latitude: b.latitude, longitude: b.longitude,
  timezone: b.timezone, openingHours: b.opening_hours, status: b.status, capacity: b.capacity, photoUrls: b.photo_urls,
});

type Undefaulted<T> = T extends z.ZodDefault<infer I> ? I : T;
/**
 * The edit (PATCH) version of a create schema: every field optional and
 * without its default. Zod's own `.partial()` keeps defaults, so leaving a
 * field out of an edit would silently reset it.
 */
export function patchOf<T extends z.ZodRawShape>(s: z.ZodObject<T>) {
  const shape = Object.fromEntries(Object.entries(s.shape).map(([k, v]) => [k, v instanceof z.ZodDefault ? v.unwrap() : v]));
  return z.object(shape as { [K in keyof T]: Undefaulted<T[K]> }).partial();
}
