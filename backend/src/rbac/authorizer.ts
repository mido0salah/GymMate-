import type { Db } from "../db/database.js";
import { forbidden } from "../lib/errors.js";

export interface RoleGrant {
  role: string;
  rank: number;
  gymId: string | null;
  branchId: string | null;
  permissions: Set<string>;
}

/** Where a permission applies inside one gym. */
export type GymScope = { all: true } | { all: false; branchIds: string[] };

/**
 * Server-side authorization for one request. Loaded once per request from the
 * user's role grants; every route asks it before touching data.
 */
export class Authorizer {
  constructor(
    readonly userId: string,
    readonly grants: RoleGrant[],
  ) {}

  static async load(db: Db, userId: string): Promise<Authorizer> {
    const rows = await db
      .selectFrom("user_roles as ur")
      .innerJoin("roles as r", "r.code", "ur.role_code")
      .leftJoin("role_permissions as rp", "rp.role_code", "ur.role_code")
      .select(["ur.role_code", "r.rank", "ur.gym_id", "ur.branch_id", "rp.permission_code"])
      .where("ur.user_id", "=", userId)
      .execute();
    const byGrant = new Map<string, RoleGrant>();
    for (const r of rows) {
      const key = `${r.role_code}|${r.gym_id}|${r.branch_id}`;
      let g = byGrant.get(key);
      if (!g) {
        g = { role: r.role_code, rank: r.rank, gymId: r.gym_id, branchId: r.branch_id, permissions: new Set() };
        byGrant.set(key, g);
      }
      if (r.permission_code) g.permissions.add(r.permission_code);
    }
    return new Authorizer(userId, [...byGrant.values()]);
  }

  get isSuperAdmin(): boolean {
    return this.grants.some((g) => g.role === "super_admin");
  }

  hasRole(role: string): boolean {
    return this.grants.some((g) => g.role === role);
  }

  /** Platform-wide permission (granted by a platform role). */
  canPlatform(permission: string): boolean {
    return this.grants.some((g) => g.gymId === null && g.permissions.has(permission));
  }

  /** Which part of a gym the permission covers, or null if none. */
  scopeIn(permission: string, gymId: string): GymScope | null {
    if (this.canPlatform(permission)) return { all: true };
    const branchIds: string[] = [];
    for (const g of this.grants) {
      if (g.gymId !== gymId || !g.permissions.has(permission)) continue;
      if (g.branchId === null) return { all: true };
      branchIds.push(g.branchId);
    }
    return branchIds.length ? { all: false, branchIds } : null;
  }

  can(permission: string, gymId: string, branchId?: string | null): boolean {
    const scope = this.scopeIn(permission, gymId);
    if (!scope) return false;
    if (scope.all) return true;
    return branchId != null && scope.branchIds.includes(branchId);
  }

  require(permission: string, gymId: string, branchId?: string | null): void {
    if (!this.can(permission, gymId, branchId)) throw forbidden();
  }

  requireScope(permission: string, gymId: string): GymScope {
    const s = this.scopeIn(permission, gymId);
    if (!s) throw forbidden();
    return s;
  }

  requirePlatform(permission: string): void {
    if (!this.canPlatform(permission)) throw forbidden();
  }

  /** Highest role rank the user holds in a gym (platform admins outrank all). */
  rankIn(gymId: string): number {
    let best = 0;
    for (const g of this.grants) {
      if (g.gymId === null && g.role === "super_admin") return Number.MAX_SAFE_INTEGER;
      if (g.gymId === gymId) best = Math.max(best, g.rank);
    }
    return best;
  }

  gymIds(): string[] {
    return [...new Set(this.grants.map((g) => g.gymId).filter((x): x is string => x !== null))];
  }
}
