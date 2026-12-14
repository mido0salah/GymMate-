import type { FastifyInstance, FastifyRequest } from "fastify";
import type { Db } from "../db/database.js";
import { forbidden, notFound } from "../lib/errors.js";
import fp from "./fp.js";

/** Whose training data a request reads, and who is looking. */
export interface Subject {
  userId: string;
  viewer: "self" | "coach";
  /** For coaches: the link's mode, which decides which photos they see. */
  mode?: "online" | "in_gym";
  coachClientId?: string;
}

declare module "fastify" {
  interface FastifyRequest {
    subject: Subject;
  }
}

/** Routes under /me: the signed-in user's own data. */
export const selfScope = fp(async (app: FastifyInstance) => {
  app.addHook("onRequest", app.authenticate);
  app.addHook("onRequest", async (req) => {
    req.subject = { userId: req.user.id, viewer: "self" };
  });
});

/**
 * Routes under /coach/clients/:clientId: the same member data, read-only, and
 * only while the coach has an active link with that client.
 */
export function coachClientScope(db: Db) {
  return fp(async (app: FastifyInstance) => {
    app.addHook("onRoute", (route) => {
      if (route.method !== "GET" && route.method !== "HEAD") route.schema = { ...route.schema, hide: true };
    });
    app.addHook("onRequest", app.authenticate);
    app.addHook("onRequest", async (req: FastifyRequest) => {
      if (req.method !== "GET") throw forbidden("Coaches can only read client data here");
      const clientId = (req.params as { clientId?: string }).clientId ?? "";
      if (!/^[0-9a-f-]{36}$/i.test(clientId)) throw notFound("Client");
      const link = await db
        .selectFrom("coach_clients")
        .select(["id", "mode"])
        .where("coach_user_id", "=", req.user.id)
        .where("client_user_id", "=", clientId)
        .where("status", "=", "active")
        .executeTakeFirst();
      if (!link) throw notFound("Client");
      req.subject = { userId: clientId, viewer: "coach", mode: link.mode as "online" | "in_gym", coachClientId: link.id };
    });
  });
}
