import pg from "pg";
import { pgConfig } from "../db/database.js";
import { sql, type Kysely, type Transaction } from "kysely";
import type { FastifyBaseLogger } from "fastify";
import type { DB } from "../db/types.js";

export interface AppEvent {
  type: string;
  userIds: string[];
  [key: string]: unknown;
}

type Listener = (e: AppEvent) => void;

/**
 * Real-time fan-out. Database triggers and API code publish with pg_notify on
 * the `gymmate_events` channel; every API instance LISTENs on one dedicated
 * connection and forwards each event to the connected users it names. Works
 * across instances without extra infrastructure.
 */
export class EventHub {
  private client: pg.Client | null = null;
  private readonly listeners = new Map<string, Set<Listener>>();
  private stopped = false;
  private retryMs = 500;

  constructor(
    private readonly url: string,
    private readonly log: FastifyBaseLogger,
  ) {}

  async start(): Promise<void> {
    if (this.stopped) return;
    const client = new pg.Client(pgConfig(this.url));
    client.on("notification", (msg) => {
      if (!msg.payload) return;
      try {
        const e = JSON.parse(msg.payload) as AppEvent;
        for (const uid of e.userIds ?? []) for (const l of this.listeners.get(uid) ?? []) l(e);
      } catch (err) {
        this.log.warn({ err }, "bad event payload");
      }
    });
    client.on("error", (err) => {
      this.log.error({ err }, "event listener connection lost");
      this.client = null;
      void client.end().catch(() => undefined);
      if (!this.stopped) setTimeout(() => void this.start().catch(() => undefined), (this.retryMs = Math.min(this.retryMs * 2, 30_000)));
    });
    await client.connect();
    await client.query("LISTEN gymmate_events");
    this.client = client;
    this.retryMs = 500;
  }

  subscribe(userId: string, l: Listener): () => void {
    let set = this.listeners.get(userId);
    if (!set) this.listeners.set(userId, (set = new Set()));
    set.add(l);
    return () => {
      set.delete(l);
      if (!set.size) this.listeners.delete(userId);
    };
  }

  get connections(): number {
    let n = 0;
    for (const s of this.listeners.values()) n += s.size;
    return n;
  }

  async stop(): Promise<void> {
    this.stopped = true;
    await this.client?.end().catch(() => undefined);
  }
}

/** Publish from API code (inside a transaction it's delivered on commit). */
export async function publish(db: Kysely<DB> | Transaction<DB>, e: AppEvent): Promise<void> {
  await sql`select pg_notify('gymmate_events', ${JSON.stringify(e)})`.execute(db);
}
