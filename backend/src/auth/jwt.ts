import { createRemoteJWKSet, decodeProtectedHeader, jwtVerify, type JWTPayload } from "jose";
import type { Config } from "../config.js";
import { unauthorized } from "../lib/errors.js";

export interface AuthClaims {
  sub: string;
  email: string | null;
  phone: string | null;
}

export type TokenVerifier = (token: string) => Promise<AuthClaims>;

/**
 * Verifies Supabase access tokens: asymmetric keys from the project's JWKS in
 * staging/production, or the legacy HS256 secret for local development/tests.
 */
export function createVerifier(config: Config): TokenVerifier {
  const issuer = config.SUPABASE_URL ? `${config.SUPABASE_URL.replace(/\/$/, "")}/auth/v1` : undefined;
  const jwks = issuer ? createRemoteJWKSet(new URL(`${issuer}/.well-known/jwks.json`)) : undefined;
  const secret = config.SUPABASE_JWT_SECRET ? new TextEncoder().encode(config.SUPABASE_JWT_SECRET) : undefined;

  return async (token) => {
    let payload: JWTPayload;
    try {
      const options = { audience: config.JWT_AUDIENCE, ...(issuer ? { issuer } : {}) };
      // Projects on asymmetric signing keys (the default for new projects) use the
      // JWKS; projects still on the legacy shared secret sign with HS256.
      const hs256 = decodeProtectedHeader(token).alg === "HS256";
      if (jwks && !(hs256 && secret)) payload = (await jwtVerify(token, jwks, options)).payload;
      // The shared secret itself proves the issuer (dev sign-in tokens carry none).
      else if (secret) payload = (await jwtVerify(token, secret, { audience: config.JWT_AUDIENCE, algorithms: ["HS256"] })).payload;
      else throw unauthorized();
    } catch {
      throw unauthorized("Invalid or expired token");
    }
    const sub = payload.sub;
    if (!sub || !/^[0-9a-f-]{36}$/i.test(sub)) throw unauthorized("Invalid token subject");
    const email = typeof payload.email === "string" && payload.email ? payload.email.toLowerCase() : null;
    const phone = typeof payload.phone === "string" && payload.phone ? payload.phone : null;
    return { sub, email, phone };
  };
}
