import { z } from "zod";

const Env = z
  .object({
    NODE_ENV: z.enum(["development", "test", "staging", "production"]).default("development"),
    PORT: z.coerce.number().int().default(8080),
    DATABASE_URL: z.string().url(),
    DATABASE_POOL_MAX: z.coerce.number().int().min(1).default(10),
    /** Supabase project URL. Tokens are verified against its JWKS. */
    SUPABASE_URL: z.string().url().optional(),
    /** Legacy HS256 JWT secret (local dev / tests, or older Supabase projects). */
    SUPABASE_JWT_SECRET: z.string().min(32).optional(),
    /** Server-only key for Supabase Storage (signed upload/download URLs). */
    SUPABASE_SERVICE_ROLE_KEY: z.string().min(20).optional(),
    JWT_AUDIENCE: z.string().default("authenticated"),
    CORS_ORIGINS: z.string().default(""),
    RATE_LIMIT_PER_MINUTE: z.coerce.number().int().default(300),
    SENTRY_DSN: z.string().url().optional(),
    /** Development-only email sign-in for trying the app without Supabase. */
    DEV_LOGIN: z.enum(["true", "false"]).default("false").transform((v) => v === "true"),
    /** Turn off the LISTEN connection for real-time events (e.g. serverless). */
    REALTIME: z.enum(["true", "false"]).default("true").transform((v) => v === "true"),
    /** Signs members' rotating check-in QR codes. Required outside dev/test. */
    QR_SECRET: z.string().min(32).optional(),
    /** Run membership status jobs (expiry, freezes, reminders) in this process. */
    JOBS: z.enum(["true", "false"]).default("true").transform((v) => v === "true"),
    /** Public https URL of this API (payment callbacks and return page). */
    PUBLIC_API_URL: z.string().url().optional(),
    // Where people get the app (store or APK link), shown on coaches' public pages.
    APP_DOWNLOAD_URL: z.string().url().optional(),
    /** `paymob` for real payments; `test` (development/test only) for a fake checkout page. Unset: payments off. */
    PAYMENTS_PROVIDER: z.enum(["paymob", "test"]).optional(),
    PAYMOB_SECRET_KEY: z.string().min(10).optional(),
    PAYMOB_PUBLIC_KEY: z.string().min(10).optional(),
    PAYMOB_HMAC_SECRET: z.string().min(10).optional(),
    /** Comma-separated integration ids (card, wallet, ...). */
    PAYMOB_INTEGRATION_IDS: z.string().regex(/^\d+(,\d+)*$/).optional(),
    /** Platform commission on coach sales and gym sales (0.15 = 15%). */
    COMMISSION_COACH: z.coerce.number().min(0).max(0.5).default(0.15),
    COMMISSION_GYM: z.coerce.number().min(0).max(0.5).default(0.05),
    COMMISSION_SHOP: z.coerce.number().min(0).max(0.5).default(0.1),
    /** Pickup gym's share of a shop order's goods, paid out of GymMate's commission (0.04 = 4%, capped at COMMISSION_SHOP). */
    PICKUP_GYM_SHARE: z.coerce.number().min(0).max(0.5).default(0.04),
    COACH_GYM_SHARE: z.coerce.number().min(0).max(0.5).default(0.05),
    /** Days a sale is held (refund window) before it can be paid out. */
    PAYOUT_HOLD_DAYS: z.coerce.number().int().min(0).max(60).default(7),
    /** Claude API key for AI meal plans, programs and Q&A. Unset: AI features answer 503. */
    ANTHROPIC_API_KEY: z.string().min(20).optional(),
    AI_MODEL: z.string().default("claude-opus-5-5"),
    /** Requests per user, per AI feature, per 24 hours. */
    AI_DAILY_LIMIT: z.coerce.number().int().min(1).max(200).default(10),
    // GymMate Premium for members, per 30 days in EGP. Unset = not sold.
    PREMIUM_PRICE: z.coerce.number().min(10).max(10_000).optional(),
    AI_PREMIUM_DAILY_LIMIT: z.coerce.number().int().min(1).max(500).default(40),
    /** Phones older than this get 426 update_required (they send x-app-version). */
    MIN_APP_VERSION: z.string().regex(/^\d+(\.\d+){0,2}$/).optional(),
    /** Days to keep read notifications and AI request logs before the nightly purge. */
    RETENTION_DAYS: z.coerce.number().int().min(30).max(3650).default(180),
    /** Firebase service-account JSON (raw or base64) for push notifications. Unset: no push. */
    FCM_SERVICE_ACCOUNT: z.string().min(20).optional(),
    LOG_LEVEL: z.enum(["fatal", "error", "warn", "info", "debug", "trace", "silent"]).default("info"),
  })
  .refine((e) => e.SUPABASE_URL || e.SUPABASE_JWT_SECRET, {
    message: "Set SUPABASE_URL (JWKS) or SUPABASE_JWT_SECRET",
  });

export type Config = z.infer<typeof Env>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  // Empty values (e.g. `KEY=` or an unset docker-compose variable) count as unset.
  const parsed = Env.safeParse(Object.fromEntries(Object.entries(env).filter(([, v]) => v !== "")));
  if (!parsed.success) {
    const issues = parsed.error.issues.map((i) => `${i.path.join(".") || "env"}: ${i.message}`).join("; ");
    throw new Error(`Invalid configuration: ${issues}`);
  }
  if (parsed.data.NODE_ENV === "production" && !parsed.data.SUPABASE_URL) {
    throw new Error("Production must verify tokens with SUPABASE_URL (JWKS).");
  }
  if (["staging", "production"].includes(parsed.data.NODE_ENV) && !parsed.data.QR_SECRET) {
    throw new Error("Set QR_SECRET (32+ characters) to sign check-in QR codes.");
  }
  if (parsed.data.DEV_LOGIN && (parsed.data.NODE_ENV !== "development" || !parsed.data.SUPABASE_JWT_SECRET)) {
    throw new Error("DEV_LOGIN works only with NODE_ENV=development and SUPABASE_JWT_SECRET.");
  }
  const d = parsed.data;
  if (d.PAYMENTS_PROVIDER === "test" && !["development", "test"].includes(d.NODE_ENV)) {
    throw new Error("PAYMENTS_PROVIDER=test works only in development and test.");
  }
  if (d.PAYMENTS_PROVIDER === "paymob" && !(d.PAYMOB_SECRET_KEY && d.PAYMOB_PUBLIC_KEY && d.PAYMOB_HMAC_SECRET && d.PAYMOB_INTEGRATION_IDS && d.PUBLIC_API_URL)) {
    throw new Error("PAYMENTS_PROVIDER=paymob needs PAYMOB_SECRET_KEY, PAYMOB_PUBLIC_KEY, PAYMOB_HMAC_SECRET, PAYMOB_INTEGRATION_IDS and PUBLIC_API_URL.");
  }
  return d;
}
