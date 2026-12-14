import { randomBytes } from "node:crypto";

/** URL slug from a gym name; Arabic-only names get a random slug. */
export function slugify(name: string): string {
  const base = name
    .normalize("NFKD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
    .replace(/-+$/g, "");
  return base.length >= 3 ? base : `gym-${randomBytes(3).toString("hex")}`;
}

export function withSuffix(slug: string): string {
  return `${slug.slice(0, 40)}-${randomBytes(2).toString("hex")}`;
}
