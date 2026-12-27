import Fastify, { type FastifyError } from "fastify";
import cors from "@fastify/cors";
import helmet from "@fastify/helmet";
import rateLimit from "@fastify/rate-limit";
import swagger from "@fastify/swagger";
import swaggerUi from "@fastify/swagger-ui";
import * as Sentry from "@sentry/node";
import { randomUUID } from "node:crypto";
import {
  hasZodFastifySchemaValidationErrors,
  jsonSchemaTransform,
  serializerCompiler,
  validatorCompiler,
  type ZodTypeProvider,
} from "fastify-type-provider-zod";
import type { Config } from "./config.js";
import type { Db } from "./db/database.js";
import { authPlugin } from "./auth/plugin.js";
import { coachClientScope, selfScope } from "./auth/subject.js";
import { createVerifier, type TokenVerifier } from "./auth/jwt.js";
import { ApiError } from "./lib/errors.js";
import { healthRoutes } from "./routes/health.js";
import { gymClassRoutes } from "./routes/gym-classes.js";
import { gymStaffRoutes } from "./routes/gym-staff.js";
import { gymReportRoutes, publicReportRoutes } from "./routes/gym-reports.js";
import { doorRoutes, gymPosRoutes } from "./routes/gym-pos.js";
import { coachPartnerRoutes } from "./routes/coach-partners.js";
import { coachMatchRoutes } from "./routes/coach-match.js";
import { gymEquipmentRoutes } from "./routes/gym-equipment.js";
import { gymRewardRoutes } from "./routes/gym-rewards.js";
import { gymPickupRoutes } from "./routes/gym-pickup.js";
import { gymPtFileRoutes } from "./routes/gym-pt-file.js";
import { gymBillingRoutes } from "./routes/gym-billing.js";
import { gymSalesRoutes } from "./routes/gym-sales.js";
import { gymFinanceRoutes, publicFinanceRoutes } from "./routes/gym-finance.js";
import { legalRoutes } from "./routes/legal.js";
import { fcmFromConfig, startPushLoop, type PushSender } from "./services/push.js";
import { meRoutes } from "./routes/me.js";
import { gymRoutes } from "./routes/gyms.js";
import { discoverRoutes } from "./routes/discover.js";
import { staffRoutes } from "./routes/staff.js";
import { flagRoutes } from "./routes/flags.js";
import { adminRoutes } from "./routes/admin.js";
import { exerciseRoutes } from "./routes/exercises.js";
import { programRoutes } from "./routes/programs.js";
import { workoutRoutes } from "./routes/workouts.js";
import { foodLogRoutes } from "./routes/food-log.js";
import { challengeRoutes } from "./routes/challenges.js";
import { passRoutes } from "./routes/pass.js";
import { corporateRoutes } from "./routes/corporate.js";
import { simulationRoutes } from "./routes/simulation.js";
import { reportRoutes } from "./routes/report.js";
import { progressRoutes } from "./routes/progress.js";
import { photoRoutes } from "./routes/photos.js";
import { coachRoutes } from "./routes/coach.js";
import { coachDeskRoutes } from "./routes/coach-desk.js";
import { coachNutritionRoutes } from "./routes/coach-nutrition.js";
import { coachBusinessRoutes, publicCoachRoutes } from "./routes/coach-business.js";
import { coachEngagementRoutes } from "./routes/coach-engagement.js";
import { coachBrandRoutes, publicBrandRoutes } from "./routes/coach-brand.js";
import { chatRoutes } from "./routes/chat.js";
import { devRoutes } from "./routes/dev.js";
import { EventHub } from "./lib/events.js";
import { gymOpsRoutes } from "./routes/gym-ops.js";
import { myGymRoutes } from "./routes/my-gyms.js";
import { startScheduler } from "./jobs/scheduler.js";
import { paymentRoutes } from "./routes/payments.js";
import { aiRoutes, formSessionRoutes } from "./routes/ai.js";
import { shopRoutes } from "./routes/shop.js";
import { communityRoutes } from "./routes/community.js";
import { SupabaseAuthAdmin, type AuthAdmin } from "./services/account.js";
import { compareVersions } from "./lib/flags.js";
import { ClaudeModel, type AiModel } from "./ai/model.js";
import type { PaymentProvider } from "./payments/provider.js";
import { PaymobProvider } from "./payments/paymob.js";
import { TestProvider } from "./payments/test-provider.js";
import { randomBytes } from "node:crypto";
import { MemoryStorage, SupabaseStorage, type ObjectStorage } from "./lib/storage.js";

const PG_ERRORS: Record<string, [number, string, string]> = {
  "23505": [409, "conflict", "This already exists"],
  "23503": [400, "invalid_reference", "A referenced record doesn't exist"],
  "23514": [400, "invalid_request", "A value is out of the allowed range"],
  "22P02": [400, "invalid_request", "Malformed value"],
};

export function storageFor(config: Config): ObjectStorage | null {
  if (config.SUPABASE_URL && config.SUPABASE_SERVICE_ROLE_KEY) return new SupabaseStorage(config.SUPABASE_URL, config.SUPABASE_SERVICE_ROLE_KEY);
  return config.NODE_ENV === "test" || config.NODE_ENV === "development" ? new MemoryStorage() : null;
}

export function paymentProviderFor(config: Config): PaymentProvider | null {
  if (config.PAYMENTS_PROVIDER === "test") return new TestProvider();
  if (config.PAYMENTS_PROVIDER === "paymob") {
    const base = config.PUBLIC_API_URL!.replace(/\/$/, "");
    return new PaymobProvider({
      secretKey: config.PAYMOB_SECRET_KEY!, publicKey: config.PAYMOB_PUBLIC_KEY!, hmacSecret: config.PAYMOB_HMAC_SECRET!,
      integrationIds: config.PAYMOB_INTEGRATION_IDS!.split(",").map(Number),
      notificationUrl: `${base}/api/v1/payments/paymob/callback`, redirectionUrl: `${base}/api/v1/payments/return`,
    });
  }
  return null;
}

export async function buildApp(config: Config, db: Db, opts: { verify?: TokenVerifier; storage?: ObjectStorage | null; realtime?: boolean; jobs?: boolean; payments?: PaymentProvider | null; ai?: AiModel | null; authAdmin?: AuthAdmin | null; push?: PushSender | null } = {}) {
  const storage = opts.storage !== undefined ? opts.storage : storageFor(config);
  const app = Fastify({
    logger: {
      level: config.LOG_LEVEL,
      redact: { paths: ["req.headers.authorization", "req.headers[\"x-api-key\"]", "req.headers.cookie", "*.password", "*.token"], censor: "[redacted]" },
    },
    genReqId: (req) => (req.headers["x-request-id"] as string | undefined)?.slice(0, 64) || randomUUID(),
    trustProxy: true,
    bodyLimit: 1_000_000,
  }).withTypeProvider<ZodTypeProvider>();

  app.setValidatorCompiler(validatorCompiler);
  app.setSerializerCompiler(serializerCompiler);

  await app.register(helmet, { contentSecurityPolicy: false });
  const origins = config.CORS_ORIGINS.split(",").map((s) => s.trim()).filter(Boolean);
  // "*" lets the web dashboard run from any local address during development only.
  const anyOrigin = origins.includes("*") && config.NODE_ENV === "development";
  await app.register(cors, { origin: anyOrigin ? true : origins.filter((o) => o !== "*").length ? origins.filter((o) => o !== "*") : false, credentials: true });
  await app.register(rateLimit, {
    max: config.RATE_LIMIT_PER_MINUTE,
    timeWindow: "1 minute",
    // Per signed-in token when present, otherwise per IP.
    keyGenerator: (req) => req.headers.authorization?.slice(-32) ?? req.ip,
    errorResponseBuilder: (_req, ctx) => ({
      statusCode: 429,
      error: { code: "rate_limited", message: `Too many requests, retry in ${Math.ceil(ctx.ttl / 1000)}s` },
    }),
  });

  await app.register(swagger, {
    openapi: {
      info: {
        title: "GymMate API",
        version: "1.0.0",
        description:
          "All endpoints are under /api/v1 and need `Authorization: Bearer <Supabase access token>`. " +
          "Errors look like `{ error: { code, message, details? } }`. Lists use cursor pagination.",
      },
      components: { securitySchemes: { bearer: { type: "http", scheme: "bearer", bearerFormat: "JWT" } } },
      security: [{ bearer: [] }],
    },
    transform: jsonSchemaTransform,
  });
  await app.register(swaggerUi, { routePrefix: "/api/docs" });

  app.setErrorHandler((err: FastifyError & { code?: string }, req, reply) => {
    if (err instanceof ApiError) {
      return reply.code(err.statusCode).send({ error: { code: err.code, message: err.message, details: err.details } });
    }
    if (hasZodFastifySchemaValidationErrors(err)) {
      return reply.code(400).send({
        error: { code: "invalid_request", message: "Some fields are invalid", details: err.validation.map((v) => ({ path: v.instancePath, message: v.message })) },
      });
    }
    if (err.statusCode === 429) return reply.code(429).send(err);
    const pg = err.code ? PG_ERRORS[err.code] : undefined;
    if (pg) {
      req.log.warn({ err }, "database constraint");
      return reply.code(pg[0]).send({ error: { code: pg[1], message: pg[2] } });
    }
    if (err.statusCode && err.statusCode < 500) {
      return reply.code(err.statusCode).send({ error: { code: "invalid_request", message: err.message } });
    }
    req.log.error({ err }, "unhandled error");
    Sentry.captureException(err, { tags: { requestId: String(req.id) } });
    return reply.code(500).send({ error: { code: "internal", message: "Something went wrong. Try again." } });
  });

  app.addHook("onSend", async (req, reply) => {
    reply.header("x-request-id", req.id);
  });

  const events = (opts.realtime ?? config.REALTIME) ? new EventHub(config.DATABASE_URL, app.log) : null;
  if (events) {
    app.addHook("onReady", async () => events.start());
    app.addHook("onClose", async () => events.stop());
  }

  // Dev/test without QR_SECRET: a per-process secret (codes reset on restart).
  const qrSecret = config.QR_SECRET ?? randomBytes(32).toString("hex");
  if (opts.jobs ?? (config.JOBS && config.NODE_ENV !== "test")) {
    let stop: (() => void) | undefined;
    app.addHook("onReady", async () => {
      stop = startScheduler(db, app.log, undefined, config.RETENTION_DAYS);
    });
    app.addHook("onClose", async () => stop?.());
  }

  // Push notifications: off until FCM_SERVICE_ACCOUNT is set (the in-app list still works).
  const push = opts.push !== undefined ? opts.push : fcmFromConfig(config.FCM_SERVICE_ACCOUNT);
  if (push && (opts.jobs ?? (config.JOBS && config.NODE_ENV !== "test"))) {
    let stopPush: (() => void) | undefined;
    app.addHook("onReady", async () => {
      stopPush = startPushLoop(db, push, app.log);
    });
    app.addHook("onClose", async () => stopPush?.());
  }

  await app.register(authPlugin, { db, verify: opts.verify ?? createVerifier(config) });
  await app.register(healthRoutes, { db });
  await app.register(legalRoutes);
  await app.register(publicFinanceRoutes, { db, qrSecret });
  await app.register(publicReportRoutes, { db, qrSecret });
  await app.register(publicCoachRoutes, { db, qrSecret });
  await app.register(publicBrandRoutes, { db, storage, appDownloadUrl: config.APP_DOWNLOAD_URL });
  await app.register(
    async (v1) => {
      if (config.MIN_APP_VERSION) {
        const min = config.MIN_APP_VERSION;
        v1.addHook("onRequest", async (req) => {
          const v = req.headers["x-app-version"];
          if (typeof v === "string" && /^\d+(\.\d+){0,2}/.test(v) && compareVersions(v.split("+")[0]!, min) < 0)
            throw new ApiError(426, "update_required", "Please update GymMate to keep using it");
        });
      }
      const authAdmin = opts.authAdmin !== undefined ? opts.authAdmin : config.SUPABASE_URL && config.SUPABASE_SERVICE_ROLE_KEY ? new SupabaseAuthAdmin(config.SUPABASE_URL, config.SUPABASE_SERVICE_ROLE_KEY) : null;
      await v1.register(meRoutes, { db, storage, authAdmin });
      await v1.register(gymRoutes, { db });
      await v1.register(staffRoutes, { db });
      await v1.register(flagRoutes, { db });
      await v1.register(adminRoutes, { db });
      await v1.register(exerciseRoutes, { db });
      await v1.register(programRoutes, { db });
      await v1.register(coachRoutes, { db, storage });
      await v1.register(coachDeskRoutes, { db, qrSecret, publicApiUrl: config.PUBLIC_API_URL?.replace(/\/$/, "") });
      await v1.register(coachNutritionRoutes, { db });
      await v1.register(coachBusinessRoutes, { db });
      await v1.register(coachEngagementRoutes, { db });
      await v1.register(coachBrandRoutes, { db, storage, publicApiUrl: config.PUBLIC_API_URL?.replace(/\/$/, "") });
      await v1.register(chatRoutes, { db, events, storage });
      await v1.register(gymOpsRoutes, { db, qrSecret, storage });
      await v1.register(gymSalesRoutes, { db });
      await v1.register(gymClassRoutes, { db });
      await v1.register(gymPtFileRoutes, { db });
      await v1.register(gymStaffRoutes, { db });
      await v1.register(gymPosRoutes, { db });
      await v1.register(gymBillingRoutes, { db });
      await v1.register(doorRoutes, { db, qrSecret });
      await v1.register(gymReportRoutes, { db, qrSecret, publicApiUrl: config.PUBLIC_API_URL?.replace(/\/$/, "") });
      await v1.register(gymFinanceRoutes, { db, qrSecret, publicApiUrl: config.PUBLIC_API_URL?.replace(/\/$/, "") });
      await v1.register(myGymRoutes, { db, qrSecret });
      await v1.register(aiRoutes, {
        db, dailyLimit: config.AI_DAILY_LIMIT, premiumDailyLimit: config.AI_PREMIUM_DAILY_LIMIT,
        model: opts.ai !== undefined ? opts.ai : config.ANTHROPIC_API_KEY ? new ClaudeModel(config.ANTHROPIC_API_KEY, config.AI_MODEL) : null,
      });
      const payments = {
        db, provider: opts.payments !== undefined ? opts.payments : paymentProviderFor(config), publicApiUrl: config.PUBLIC_API_URL?.replace(/\/$/, ""),
        settings: { commissionCoach: config.COMMISSION_COACH, commissionGym: config.COMMISSION_GYM, commissionShop: config.COMMISSION_SHOP, pickupGymShare: config.PICKUP_GYM_SHARE, coachGymShare: config.COACH_GYM_SHARE, premiumPrice: config.PREMIUM_PRICE, holdDays: config.PAYOUT_HOLD_DAYS },
        freeAiLimit: config.AI_DAILY_LIMIT, premiumAiLimit: config.AI_PREMIUM_DAILY_LIMIT,
      };
      await v1.register(paymentRoutes, payments);
      await v1.register(shopRoutes, payments);
      await v1.register(gymPickupRoutes, { db, pickupGymShare: config.PICKUP_GYM_SHARE, commissionShop: config.COMMISSION_SHOP });
      await v1.register(gymEquipmentRoutes, { db });
      await v1.register(gymRewardRoutes, { db });
      await v1.register(coachMatchRoutes, { db });
      await v1.register(coachPartnerRoutes, { db, coachGymShare: config.COACH_GYM_SHARE, commissionCoach: config.COMMISSION_COACH });
      await v1.register(communityRoutes, { db });
      await v1.register(challengeRoutes, { db });
      await v1.register(passRoutes, { db, holdDays: config.PAYOUT_HOLD_DAYS });
      await v1.register(corporateRoutes, { db });
      await v1.register(simulationRoutes, {
        db, rates: { commissionCoach: config.COMMISSION_COACH, commissionShop: config.COMMISSION_SHOP, pickupGymShare: config.PICKUP_GYM_SHARE, coachGymShare: config.COACH_GYM_SHARE, premiumPrice: config.PREMIUM_PRICE },
      });
      await v1.register(discoverRoutes, { db });
      if (config.DEV_LOGIN && config.SUPABASE_JWT_SECRET) await v1.register(devRoutes, { db, secret: config.SUPABASE_JWT_SECRET });
      // The member's own data under /me, and the same read endpoints for
      // their coaches under /coach/clients/:clientId.
      for (const [prefix, scope] of [["/me", selfScope], ["/coach/clients/:clientId", coachClientScope(db)]] as const) {
        await v1.register(
          async (s) => {
            await s.register(scope);
            await s.register(workoutRoutes, { db });
            await s.register(progressRoutes, { db });
            await s.register(foodLogRoutes, { db });
            await s.register(reportRoutes, { db });
            await s.register(photoRoutes, { db, storage });
            await s.register(formSessionRoutes, { db });
          },
          { prefix },
        );
      }
    },
    { prefix: "/api/v1" },
  );
  return app;
}
