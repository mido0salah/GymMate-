import { z } from "zod";
import { SignJWT } from "jose";
import { DEV_NS, uuidv5 } from "../lib/uuid.js";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";

/**
 * Development-only sign-in, so the app can be tried on a phone without a
 * Supabase project. Registered only when NODE_ENV=development and DEV_LOGIN=true.
 * The same email always maps to the same user.
 */
export const devRoutes: FastifyPluginAsyncZod<{ db: Db; secret: string }> = async (app, { db, secret }) => {
  const key = new TextEncoder().encode(secret);
  app.post(
    "/dev/login",
    {
      schema: {
        tags: ["dev"],
        summary: "Development sign-in (disabled in staging/production)",
        security: [],
        body: z.object({ email: z.string().trim().toLowerCase().email(), name: z.string().trim().min(1).max(80).optional() }),
        response: { 200: z.object({ accessToken: z.string(), userId: z.string(), expiresIn: z.number() }) },
      },
    },
    async (req) => {
      const userId = uuidv5(req.body.email, DEV_NS);
      const accessToken = await new SignJWT({ email: req.body.email, role: "authenticated" })
        .setProtectedHeader({ alg: "HS256" })
        .setSubject(userId)
        .setAudience("authenticated")
        .setIssuedAt()
        .setExpirationTime("30d")
        .sign(key);
      if (req.body.name) {
        await db.insertInto("users").values({ id: userId, email: req.body.email }).onConflict((oc) => oc.doNothing()).execute();
        await db.insertInto("profiles").values({ user_id: userId, display_name: req.body.name })
          .onConflict((oc) => oc.column("user_id").doUpdateSet({ display_name: req.body.name! })).execute();
        await db.insertInto("user_roles").values({ user_id: userId, role_code: "member" }).onConflict((oc) => oc.doNothing()).execute();
      }
      return { accessToken, userId, expiresIn: 30 * 86400 };
    },
  );
};
