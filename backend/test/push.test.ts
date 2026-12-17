import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { generateKeyPairSync, randomUUID } from "node:crypto";
import { sql } from "kysely";
import type { FastifyInstance } from "fastify";
import type { Db } from "../src/db/database.js";
import { notify } from "../src/services/payments.js";
import { FcmSender, deliverPendingPushes, fcmFromConfig, type PushMessage, type PushResult, type PushSender } from "../src/services/push.js";
import { newUser, setup, type TestUser } from "./helpers.js";

let app: FastifyInstance;
let db: Db;
let mona: TestUser, karim: TestUser;

/** Records what would go to Firebase; addresses in `gone` answer as removed. */
class FakeSender implements PushSender {
  sent: PushMessage[] = [];
  gone = new Set<string>();
  async send(m: PushMessage): Promise<PushResult> {
    if (this.gone.has(m.fid)) return "gone";
    this.sent.push(m);
    return "sent";
  }
}

const call = (method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE", url: string, user: TestUser, payload?: unknown) =>
  app.inject({ method, url, headers: user.auth, ...(payload !== undefined ? { payload: payload as object } : {}) });

beforeAll(async () => {
  ({ app, db } = await setup({ jobs: false, push: null }));
  [mona, karim] = (await Promise.all([newUser("mona"), newUser("karim")])) as [TestUser, TestUser];
  for (const u of [mona, karim]) await call("GET", "/api/v1/me", u);
  await call("PATCH", "/api/v1/me/profile", mona, { displayName: "Mona", language: "en" });
  await call("PATCH", "/api/v1/me/profile", karim, { displayName: "Karim" });
});
afterAll(async () => {
  await app.close();
  await db.destroy();
});

const drain = async (sender: PushSender) => {
  const r = await deliverPendingPushes(db, sender);
  await db.updateTable("notifications").set({ pushed_at: new Date() }).where("pushed_at", "is", null).execute();
  return r;
};

describe("push delivery", () => {
  it("each notification goes once to every phone, in the user's language", async () => {
    const fake = new FakeSender();
    await drain(fake);
    for (const token of ["fid-mona-phone-1", "fid-mona-phone-2"]) {
      expect((await call("PUT", "/api/v1/me/devices", mona, { token, platform: "android" })).statusCode).toBe(204);
    }
    await notify(db, mona.id, { type: "membership.renewal", titleEn: "Renew soon", titleAr: "جدد قريب", bodyEn: "3 days left", bodyAr: "فاضل 3 أيام", data: { gymId: "g1", days: 3 } });

    const r = await deliverPendingPushes(db, fake);
    expect(r).toMatchObject({ notifications: 1, sent: 2, gone: 0, failed: 0 });
    expect(fake.sent.map((m) => m.fid).sort()).toEqual(["fid-mona-phone-1", "fid-mona-phone-2"]);
    expect(fake.sent[0]).toMatchObject({ title: "Renew soon", body: "3 days left", data: { type: "membership.renewal", gymId: "g1", days: "3" } });

    expect((await deliverPendingPushes(db, fake)).notifications).toBe(0);
  });

  it("drops phones that Firebase says are gone, and skips old notifications", async () => {
    const fake = new FakeSender();
    fake.gone.add("fid-mona-phone-2");
    await notify(db, mona.id, { type: "x", titleEn: "Hi", titleAr: "أهلاً" });
    expect(await deliverPendingPushes(db, fake)).toMatchObject({ sent: 1, gone: 1 });
    const left = await db.selectFrom("push_devices").select("token").where("user_id", "=", mona.id).execute();
    expect(left.map((d) => d.token)).toEqual(["fid-mona-phone-1"]);

    await notify(db, mona.id, { type: "x", titleEn: "Old", titleAr: "قديم" });
    await sql`update notifications set created_at = now() - interval '2 days' where pushed_at is null`.execute(db);
    expect((await deliverPendingPushes(db, fake)).notifications).toBe(0);
  });

  it("chat messages buzz the other side once per burst, outside the notification list", async () => {
    const fake = new FakeSender();
    await drain(fake);
    await call("PUT", "/api/v1/me/devices", karim, { token: "fid-karim-phone", platform: "ios" });
    const conv = await db.insertInto("conversations").values({ kind: "support" }).returning("id").executeTakeFirstOrThrow();
    await db.insertInto("conversation_members").values([{ conversation_id: conv.id, user_id: mona.id }, { conversation_id: conv.id, user_id: karim.id }]).execute();

    for (const body of ["Hi coach", "Leg day today?"]) {
      expect((await call("POST", `/api/v1/conversations/${conv.id}/messages`, mona, { clientId: randomUUID(), body })).statusCode).toBe(201);
    }
    const r = await deliverPendingPushes(db, fake);
    expect(r).toMatchObject({ notifications: 1, sent: 1 });
    expect(fake.sent[0]).toMatchObject({ fid: "fid-karim-phone", title: "Mona", body: "Hi coach", data: { type: "chat.message", conversationId: conv.id } });

    const inbox = (await call("GET", "/api/v1/me/notifications", karim)).json();
    expect(inbox.items.filter((n: { type: string }) => n.type === "chat.message")).toEqual([]);
    expect(inbox.unread).toBe(0);
  });
});

describe("Firebase Cloud Messaging client (unit)", () => {
  const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const sa = { project_id: "gymmate-test", client_email: "push@gymmate-test.iam.gserviceaccount.com", private_key: privateKey.export({ type: "pkcs8", format: "pem" }).toString() };

  it("signs in with the service account once, then sends to the FID", async () => {
    const calls: { url: string; init: RequestInit }[] = [];
    let status = 200;
    const fetchFn = (async (url: string, init: RequestInit) => {
      calls.push({ url, init });
      if (url.includes("oauth2")) return new Response(JSON.stringify({ access_token: "at-1", expires_in: 3600 }), { status: 200 });
      return new Response(status === 200 ? "{}" : JSON.stringify({ error: { status: "NOT_FOUND", details: [{ errorCode: "UNREGISTERED" }] } }), { status });
    }) as unknown as typeof fetch;
    const fcm = new FcmSender(sa, fetchFn);

    expect(await fcm.send({ fid: "fid-1", title: "T", body: "B", data: { type: "x" } })).toBe("sent");
    status = 404;
    expect(await fcm.send({ fid: "fid-2", title: "T", body: "B", data: {} })).toBe("gone");

    expect(calls.filter((c) => c.url.includes("oauth2"))).toHaveLength(1);
    const send = calls[1]!;
    expect(send.url).toBe("https://fcm.googleapis.com/v1/projects/gymmate-test/messages:send");
    expect((send.init.headers as Record<string, string>).authorization).toBe("Bearer at-1");
    expect(JSON.parse(send.init.body as string).message).toMatchObject({ fid: "fid-1", notification: { title: "T", body: "B" }, data: { type: "x" } });
  });

  it("reads the key as JSON or base64, and refuses an incomplete one", () => {
    expect(fcmFromConfig(undefined)).toBeNull();
    expect(fcmFromConfig(JSON.stringify(sa))).toBeInstanceOf(FcmSender);
    expect(fcmFromConfig(Buffer.from(JSON.stringify(sa)).toString("base64"))).toBeInstanceOf(FcmSender);
    expect(() => fcmFromConfig(JSON.stringify({ project_id: "x", client_email: "y" }))).toThrow(/private_key/);
  });
});

describe("legal pages", () => {
  it("serves the privacy policy and terms for the stores", async () => {
    for (const url of ["/privacy", "/terms", "/privacy.html"]) {
      const r = await app.inject({ method: "GET", url });
      expect(r.statusCode).toBe(200);
      expect(r.headers["content-type"]).toContain("text/html");
    }
    expect((await app.inject({ method: "GET", url: "/privacy" })).body).toContain("سياسة الخصوصية");
    expect((await app.inject({ method: "GET", url: "/style.css" })).headers["content-type"]).toContain("text/css");
  });
});
