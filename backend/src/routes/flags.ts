import { z } from "zod";
import type { FastifyPluginAsyncZod } from "fastify-type-provider-zod";
import type { Db } from "../db/database.js";
import { evaluateFlags } from "../lib/flags.js";

export const flagRoutes: FastifyPluginAsyncZod<{ db: Db }> = async (app, { db }) => {
  app.addHook("onRequest", app.authenticate);

  app.get(
    "/feature-flags",
    {
      schema: {
        tags: ["feature flags"],
        summary: "Feature flags evaluated for me",
        description: "Send the app version in the X-App-Version header (e.g. 1.4.0) so version rules apply.",
        headers: z.object({ "x-app-version": z.string().regex(/^\d+\.\d+\.\d+$/).optional() }),
        response: { 200: z.object({ flags: z.record(z.string(), z.boolean()) }) },
      },
    },
    async (req) => {
      const [flags, rules] = await Promise.all([
        db.selectFrom("feature_flags").select(["key", "enabled"]).execute(),
        db.selectFrom("feature_flag_rules").selectAll().execute(),
      ]);
      return {
        flags: evaluateFlags(flags, rules, {
          userId: req.user.id,
          country: req.user.country,
          gymIds: req.authz.gymIds(),
          cohorts: req.user.cohorts,
          appVersion: req.headers["x-app-version"] ?? null,
        }),
      };
    },
  );
};
