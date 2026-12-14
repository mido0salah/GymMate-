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
    LOG_LEVEL: z.enum(["fatal", "error", "warn", "info", "debug", "trace", "silent"]).default("info"),
  })
  .refine((e) => e.SUPABASE_URL || e.SUPABASE_JWT_SECRET, {
    message: "Set SUPABASE_URL (JWKS) or SUPABASE_JWT_SECRET",
  });

export type Config = z.infer<typeof Env>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const parsed = Env.safeParse(env);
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
  return parsed.data;
}
