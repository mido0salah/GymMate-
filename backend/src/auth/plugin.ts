import type { FastifyInstance, FastifyRequest } from "fastify";
import fp from "./fp.js";
import type { Db } from "../db/database.js";
import type { User } from "../db/types.js";
import { Authorizer } from "../rbac/authorizer.js";
import { forbidden, unauthorized } from "../lib/errors.js";
import type { AuditContext } from "../lib/audit.js";
import type { TokenVerifier } from "./jwt.js";

declare module "fastify" {
  interface FastifyRequest {
    user: User;
    authz: Authorizer;
    auditCtx: AuditContext;
  }
  interface FastifyInstance {
    authenticate: (req: FastifyRequest) => Promise<void>;
  }
}

/**
 * `app.authenticate` verifies the bearer token, provisions the user's single
 * GymMate identity on first sight, blocks suspended accounts and loads their
 * role grants for authorization.
 */
export const authPlugin = fp(async (app: FastifyInstance, opts: { db: Db; verify: TokenVerifier }) => {
  const { db, verify } = opts;
  app.decorateRequest("user", null as unknown as User);
  app.decorateRequest("authz", null as unknown as Authorizer);
  app.decorateRequest("auditCtx", null as unknown as AuditContext);

  app.decorate("authenticate", async (req: FastifyRequest) => {
    const header = req.headers.authorization;
    if (!header?.startsWith("Bearer ")) throw unauthorized();
    const claims = await verify(header.slice(7));

    const user = await db.transaction().execute(async (tx) => {
      const existing = await tx.selectFrom("users").selectAll().where("id", "=", claims.sub).executeTakeFirst();
      if (existing) {
        if (existing.email !== claims.email || existing.phone !== claims.phone) {
          return tx
            .updateTable("users")
            .set({ email: claims.email, phone: claims.phone })
            .where("id", "=", claims.sub)
            .returningAll()
            .executeTakeFirstOrThrow();
        }
        return existing;
      }
      const created = await tx
        .insertInto("users")
        .values({ id: claims.sub, email: claims.email, phone: claims.phone })
        .onConflict((oc) => oc.column("id").doNothing())
        .returningAll()
        .executeTakeFirst();
      await tx.insertInto("profiles").values({ user_id: claims.sub }).onConflict((oc) => oc.doNothing()).execute();
      await tx
        .insertInto("user_roles")
        .values({ user_id: claims.sub, role_code: "member" })
        .onConflict((oc) => oc.doNothing())
        .execute();
      return created ?? (await tx.selectFrom("users").selectAll().where("id", "=", claims.sub).executeTakeFirstOrThrow());
    });

    if (user.status !== "active") throw forbidden("This account is not active");
    req.user = user;
    req.authz = await Authorizer.load(db, user.id);
    req.auditCtx = {
      actorUserId: user.id,
      ip: req.ip,
      userAgent: req.headers["user-agent"] ?? null,
      requestId: req.id,
    };
  });
});
