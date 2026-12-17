import { SignJWT, importPKCS8 } from "jose";
import { sql } from "kysely";
import type { FastifyBaseLogger } from "fastify";
import type { Db } from "../db/database.js";

/**
 * Push notifications. Every row in `notifications` is pushed once to the
 * user's registered phones, in their language, by a short loop
 * ({@link startPushLoop}). Sources don't need to know about push: anything
 * that inserts a notification (SQL jobs included) gets delivered.
 */

export interface PushMessage {
  /** The app instance's Firebase installation ID (stored in push_devices.token). */
  fid: string;
  title: string;
  body: string;
  data: Record<string, string>;
}

/** gone: the address no longer exists (app removed, signed out); drop it. */
export type PushResult = "sent" | "gone" | "failed";

export interface PushSender {
  send(m: PushMessage): Promise<PushResult>;
}

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

/** Firebase Cloud Messaging (HTTP v1) with a service-account key. */
export class FcmSender implements PushSender {
  private token: { value: string; expiresAt: number } | null = null;

  constructor(
    private readonly sa: ServiceAccount,
    private readonly fetchFn: typeof fetch = fetch,
  ) {}

  private async accessToken(): Promise<string> {
    if (this.token && this.token.expiresAt > Date.now() + 60_000) return this.token.value;
    const key = await importPKCS8(this.sa.private_key, "RS256");
    const assertion = await new SignJWT({ scope: "https://www.googleapis.com/auth/firebase.messaging" })
      .setProtectedHeader({ alg: "RS256", typ: "JWT" })
      .setIssuer(this.sa.client_email)
      .setAudience("https://oauth2.googleapis.com/token")
      .setIssuedAt()
      .setExpirationTime("1h")
      .sign(key);
    const res = await this.fetchFn("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }),
    });
    if (!res.ok) throw new Error(`FCM sign-in failed: ${res.status} ${await res.text()}`);
    const j = (await res.json()) as { access_token: string; expires_in: number };
    this.token = { value: j.access_token, expiresAt: Date.now() + j.expires_in * 1000 };
    return j.access_token;
  }

  async send(m: PushMessage): Promise<PushResult> {
    const res = await this.fetchFn(`https://fcm.googleapis.com/v1/projects/${this.sa.project_id}/messages:send`, {
      method: "POST",
      headers: { authorization: `Bearer ${await this.accessToken()}`, "content-type": "application/json" },
      body: JSON.stringify({
        message: {
          fid: m.fid,
          notification: { title: m.title, body: m.body },
          data: m.data,
          android: { priority: "high" },
          apns: { payload: { aps: { sound: "default" } } },
        },
      }),
    });
    if (res.ok) return "sent";
    if (res.status === 401) this.token = null;
    const text = await res.text();
    // 404 UNREGISTERED: the app was removed or the device signed out.
    if (res.status === 404 || text.includes("UNREGISTERED")) return "gone";
    throw new Error(`FCM send failed: ${res.status} ${text.slice(0, 300)}`);
  }
}

/** FCM_SERVICE_ACCOUNT: the service-account JSON from Firebase, as is or base64. */
export function fcmFromConfig(value: string | undefined): FcmSender | null {
  if (!value) return null;
  const text = value.trim().startsWith("{") ? value : Buffer.from(value, "base64").toString("utf8");
  const sa = JSON.parse(text) as Partial<ServiceAccount>;
  if (!sa.project_id || !sa.client_email || !sa.private_key) {
    throw new Error("FCM_SERVICE_ACCOUNT needs project_id, client_email and private_key");
  }
  return new FcmSender(sa as ServiceAccount);
}

const MAX_AGE = "1 day"; // older unsent notifications stay in the app but aren't pushed

/**
 * Claims up to `batch` unsent notifications and pushes each to the user's
 * devices. A claimed row isn't retried (it's still in the in-app list).
 */
export async function deliverPendingPushes(db: Db, sender: PushSender, log?: FastifyBaseLogger, batch = 100) {
  const claimed = await sql<{ id: string; user_id: string; type: string; title_en: string; title_ar: string; body_en: string; body_ar: string; data: unknown }>`
    update notifications set pushed_at = now()
    where id in (
      select id from notifications
      where pushed_at is null and created_at > now() - ${MAX_AGE}::interval
      order by created_at
      limit ${batch}
      for update skip locked
    )
    returning id, user_id, type, title_en, title_ar, body_en, body_ar, data`.execute(db);
  const rows = claimed.rows;
  if (rows.length === 0) return { notifications: 0, sent: 0, gone: 0, failed: 0 };

  const userIds = [...new Set(rows.map((r) => r.user_id))];
  const [devices, langs] = await Promise.all([
    db.selectFrom("push_devices").select(["user_id", "token"]).where("user_id", "in", userIds).execute(),
    db.selectFrom("profiles").select(["user_id", "language"]).where("user_id", "in", userIds).execute(),
  ]);
  const lang = new Map(langs.map((l) => [l.user_id, l.language]));
  const result = { notifications: rows.length, sent: 0, gone: 0, failed: 0 };
  const gone = new Set<string>();

  await Promise.all(
    rows.flatMap((n) => {
      const ar = (lang.get(n.user_id) ?? "ar") === "ar";
      const data: Record<string, string> = { type: n.type, notificationId: n.id };
      if (n.data && typeof n.data === "object") {
        for (const [k, v] of Object.entries(n.data as Record<string, unknown>)) {
          if (v !== null && v !== undefined) data[k] = typeof v === "string" ? v : JSON.stringify(v);
        }
      }
      return devices
        .filter((d) => d.user_id === n.user_id)
        .map(async (d) => {
          try {
            const r = await sender.send({ fid: d.token, title: ar ? n.title_ar : n.title_en, body: ar ? n.body_ar : n.body_en, data });
            result[r]++;
            if (r === "gone") gone.add(d.token);
          } catch (err) {
            result.failed++;
            log?.warn({ err }, "push failed");
          }
        });
    }),
  );
  if (gone.size) await db.deleteFrom("push_devices").where("token", "in", [...gone]).execute();
  return result;
}

/** Pushes new notifications every `everyMs`. Returns a stop function. */
export function startPushLoop(db: Db, sender: PushSender, log: FastifyBaseLogger, everyMs = 10_000): () => void {
  let running = false;
  const tick = async () => {
    if (running) return;
    running = true;
    try {
      // Drain a backlog in batches, then wait for the next tick.
      for (let i = 0; i < 10; i++) {
        const r = await deliverPendingPushes(db, sender, log);
        if (r.notifications) log.info({ push: r }, "push");
        if (r.notifications < 100) break;
      }
    } catch (err) {
      log.error({ err }, "push loop failed");
    } finally {
      running = false;
    }
  };
  const timer = setInterval(tick, everyMs);
  return () => clearInterval(timer);
}
