import { createHmac, timingSafeEqual } from "node:crypto";

/**
 * Member check-in codes. The app shows a QR that changes every 30 seconds:
 * `GM1.<memberId>.<expiry>.<signature>`. A screenshot stops working within a
 * minute, and nobody can make a valid code without the server's secret.
 */
const TTL_S = 60;

const sign = (secret: string, payload: string) => createHmac("sha256", secret).update(payload).digest("base64url").slice(0, 22);

export function memberToken(secret: string, memberId: string, now = Date.now()): { token: string; expiresAt: Date } {
  // Round so the code is stable for 30s (fewer redraws), then valid 60s more.
  const exp = Math.floor(now / 30_000) * 30 + TTL_S + 30;
  const payload = `GM1.${memberId}.${exp}`;
  return { token: `${payload}.${sign(secret, payload)}`, expiresAt: new Date(exp * 1000) };
}

export type TokenCheck = { ok: true; memberId: string } | { ok: false; reason: "malformed" | "expired" | "bad_signature" };

export function verifyMemberToken(secret: string, token: string, now = Date.now()): TokenCheck {
  const m = /^GM1\.([0-9a-f-]{36})\.(\d{10})\.([A-Za-z0-9_-]{22})$/.exec(token.trim());
  if (!m) return { ok: false, reason: "malformed" };
  const [, memberId, exp, sig] = m as unknown as [string, string, string, string];
  const expected = Buffer.from(sign(secret, `GM1.${memberId}.${exp}`));
  const given = Buffer.from(sig);
  if (expected.length !== given.length || !timingSafeEqual(expected, given)) return { ok: false, reason: "bad_signature" };
  if (Number(exp) * 1000 < now) return { ok: false, reason: "expired" };
  return { ok: true, memberId };
}

/** The printed branch poster: `GMB1.<branchId>.<secret>`. */
export const branchCode = (branchId: string, secret: string) => `GMB1.${branchId}.${secret}`;

export function parseBranchCode(code: string): { branchId: string; secret: string } | null {
  const m = /^GMB1\.([0-9a-f-]{36})\.([0-9a-f]{32})$/.exec(code.trim());
  return m ? { branchId: m[1]!, secret: m[2]! } : null;
}

/** Great-circle distance in metres. */
export function distanceM(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const R = 6_371_000;
  const toRad = (d: number) => (d * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
}

const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
/** 8-character code a walk-in member types in the app to link their account. */
export function joinCode(random: (n: number) => Buffer): string {
  const b = random(8);
  let s = "";
  for (const x of b) s += ALPHABET[x % ALPHABET.length];
  return s;
}
