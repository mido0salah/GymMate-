import { createHash } from "node:crypto";

/** Namespace for development accounts: the same email always gets the same id. */
export const DEV_NS = "6f1c9a52-7f0e-4b7f-9a55-2b0f8d1d6a10";

/** RFC 4122 name-based (SHA-1) UUID. */
export function uuidv5(name: string, ns: string): string {
  const h = createHash("sha1").update(Buffer.from(ns.replace(/-/g, ""), "hex")).update(name).digest();
  h[6] = (h[6]! & 0x0f) | 0x50;
  h[8] = (h[8]! & 0x3f) | 0x80;
  const x = h.subarray(0, 16).toString("hex");
  return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20)}`;
}
