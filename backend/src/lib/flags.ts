import { createHash } from "node:crypto";

export interface FlagRow {
  key: string;
  enabled: boolean;
}

export interface FlagRule {
  flag_key: string;
  priority: number;
  country: string | null;
  gym_id: string | null;
  cohort: string | null;
  min_app_version: string | null;
  max_app_version: string | null;
  percentage: number | null;
  enabled: boolean;
}

export interface FlagContext {
  userId: string;
  country: string;
  gymIds: string[];
  cohorts: string[];
  appVersion: string | null;
}

export function compareVersions(a: string, b: string): number {
  const pa = a.split(".").map(Number);
  const pb = b.split(".").map(Number);
  for (let i = 0; i < 3; i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (d !== 0) return Math.sign(d);
  }
  return 0;
}

/** Stable 0–99 bucket per user and flag, for gradual percentage rollouts. */
export function bucket(userId: string, key: string): number {
  return createHash("sha256").update(`${key}:${userId}`).digest().readUInt32BE(0) % 100;
}

function matches(rule: FlagRule, ctx: FlagContext): boolean {
  if (rule.country && rule.country !== ctx.country) return false;
  if (rule.gym_id && !ctx.gymIds.includes(rule.gym_id)) return false;
  if (rule.cohort && !ctx.cohorts.includes(rule.cohort)) return false;
  if (rule.min_app_version || rule.max_app_version) {
    if (!ctx.appVersion || !/^\d+\.\d+\.\d+$/.test(ctx.appVersion)) return false;
    if (rule.min_app_version && compareVersions(ctx.appVersion, rule.min_app_version) < 0) return false;
    if (rule.max_app_version && compareVersions(ctx.appVersion, rule.max_app_version) > 0) return false;
  }
  if (rule.percentage !== null && bucket(ctx.userId, rule.flag_key) >= rule.percentage) return false;
  return true;
}

/** The highest-priority matching rule decides; otherwise the flag's default. */
export function evaluateFlags(flags: FlagRow[], rules: FlagRule[], ctx: FlagContext): Record<string, boolean> {
  const out: Record<string, boolean> = {};
  for (const f of flags) {
    const hit = rules
      .filter((r) => r.flag_key === f.key)
      .sort((a, b) => b.priority - a.priority)
      .find((r) => matches(r, ctx));
    out[f.key] = hit ? hit.enabled : f.enabled;
  }
  return out;
}
