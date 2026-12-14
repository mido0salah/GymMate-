import type { Kysely, Transaction } from "kysely";
import type { DB } from "../db/types.js";

export interface AuditContext {
  actorUserId: string | null;
  ip?: string | null;
  userAgent?: string | null;
  requestId?: string | null;
}

export interface AuditEntry {
  action: string;
  entityType: string;
  entityId?: string | null;
  gymId?: string | null;
  before?: unknown;
  after?: unknown;
}

/** Writes an audit row; call it inside the same transaction as the change. */
export async function audit(db: Kysely<DB> | Transaction<DB>, ctx: AuditContext, e: AuditEntry): Promise<void> {
  await db
    .insertInto("audit_logs")
    .values({
      actor_user_id: ctx.actorUserId,
      action: e.action,
      entity_type: e.entityType,
      entity_id: e.entityId ?? null,
      gym_id: e.gymId ?? null,
      before: e.before === undefined ? null : JSON.stringify(e.before),
      after: e.after === undefined ? null : JSON.stringify(e.after),
      ip: ctx.ip ?? null,
      user_agent: ctx.userAgent?.slice(0, 300) ?? null,
      request_id: ctx.requestId ?? null,
    })
    .execute();
}
