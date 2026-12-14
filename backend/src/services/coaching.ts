import type { Kysely, Transaction } from "kysely";
import type { DB } from "../db/types.js";

type Tx = Kysely<DB> | Transaction<DB>;

/** Activates a coach–client link and opens (or re-opens) their chat. */
export async function activateLink(tx: Tx, linkId: string): Promise<string> {
  const link = await tx
    .updateTable("coach_clients")
    .set({ status: "active", started_at: new Date() })
    .where("id", "=", linkId)
    .returning(["coach_user_id", "client_user_id"])
    .executeTakeFirstOrThrow();
  const conv =
    (await tx.selectFrom("conversations").select("id").where("coach_client_id", "=", linkId).executeTakeFirst()) ??
    (await tx.insertInto("conversations").values({ kind: "coach_client", coach_client_id: linkId }).returning("id").executeTakeFirstOrThrow());
  await tx
    .insertInto("conversation_members")
    .values([
      { conversation_id: conv.id, user_id: link.coach_user_id },
      { conversation_id: conv.id, user_id: link.client_user_id },
    ])
    .onConflict((oc) => oc.columns(["conversation_id", "user_id"]).doUpdateSet({ can_write: true }))
    .execute();
  return conv.id;
}

/** Ends or pauses a link; the chat stays readable but closes for writing when ended. */
export async function closeLink(tx: Tx, linkId: string, status: "ended" | "paused" | "declined", byUserId: string): Promise<void> {
  await tx
    .updateTable("coach_clients")
    .set({ status, ...(status !== "paused" && { ended_at: new Date(), ended_by: byUserId }) })
    .where("id", "=", linkId)
    .execute();
  if (status === "ended") {
    const conv = await tx.selectFrom("conversations").select("id").where("coach_client_id", "=", linkId).executeTakeFirst();
    if (conv) await tx.updateTable("conversation_members").set({ can_write: false }).where("conversation_id", "=", conv.id).execute();
  }
}

/** Saturday that starts the week containing `d` (Egyptian work week). */
export function weekStartSaturday(d: Date): string {
  const day = d.getUTCDay(); // 0 Sun … 6 Sat
  const back = (day + 1) % 7;
  const s = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate() - back));
  return s.toISOString().slice(0, 10);
}
