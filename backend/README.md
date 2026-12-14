# GymMate API

The central backend for the GymMate mobile app and the web dashboards (gym, seller, admin).

- **Runtime:** Node 22, TypeScript, Fastify 5
- **Database:** PostgreSQL 16 (Supabase in staging/production), plain SQL migrations in `migrations/`, typed queries with Kysely
- **Auth:** Supabase Auth issues the tokens (email, phone OTP, password reset, verification; Google/Apple later). The API verifies them against the project's JWKS and keeps **one GymMate identity per person** (`users.id` = auth user id)
- **Authorization:** role-based, checked on the server for every request (`src/rbac/authorizer.ts`)
- **Docs:** OpenAPI at `/api/docs` (UI) and `/api/docs/json`; a copy lives in `docs/openapi.json`

## Layout

| Path | What |
|---|---|
| `migrations/` | `NNNN_name.sql`, applied in order, each in a transaction, recorded in `schema_migrations` |
| `src/app.ts` | Fastify app: security headers, CORS, rate limit, OpenAPI, error format, routes under `/api/v1` |
| `src/auth/` | Token verification and user provisioning |
| `src/rbac/` | `Authorizer`: permission checks with gym-wide vs branch scopes and role ranks |
| `src/routes/` | `me`, `gyms` (+ branches), `staff`, `feature-flags`, `admin` (flags, users, audit) |
| `src/lib/` | errors, audit log, cursor pagination, feature-flag evaluation |
| `src/db/seed.ts` | Fictional Egyptian demo data (dev/staging only) |

## Roles

| Role | Scope | Can |
|---|---|---|
| `super_admin` | platform | everything |
| `support_admin` | platform | read accounts, gyms, members, attendance, audit; no changes |
| `gym_owner` | gym | everything in the gym |
| `gym_manager` | gym | everything except closing the gym; can't grant manager or owner |
| `branch_manager` | branch | members, memberships, check-in, payments, revenue and reports for their branch |
| `receptionist` | branch | members, memberships, check-in, record payments (no revenue) |
| `gym_coach` | branch | see members and attendance |
| `online_coach`, `member`, `supplement_seller` | self | their own data (endpoints arrive with phases 2–7) |

Staff can only grant or remove roles ranked below their own. Every grant and revocation is written to the audit log in the same transaction. The audit log can't be edited or deleted, even by the API's database user.

## Error format

```json
{ "error": { "code": "forbidden", "message": "You don't have permission to do this" } }
```
Codes: `unauthenticated` 401, `forbidden` 403, `not_found` / `user_not_registered` 404, `conflict` 409, `invalid_request` 400 (with `details`), `rate_limited` 429, `internal` 500 (logged and sent to Sentry with the request id; the client sees no internals). Every response has an `x-request-id` header.

## Local development

```sh
docker compose up -d                 # Postgres 16 on :5432 (or use a local install)
cp .env.example .env
npm install
npm run migrate && npm run seed      # schema + demo data
npm run dev                          # http://localhost:8080/api/docs
npm test                             # unit + API tests against a real Postgres
```
Tests use `TEST_DATABASE_URL` (default `postgres://gymmate:gymmate@localhost:5432/gymmate_test`) and drop/recreate its `public` schema.

## Environments

| | Database | Tokens | Deploy |
|---|---|---|---|
| local | Docker Postgres | HS256 dev secret | `npm run dev` |
| development | Supabase project `gymmate-dev` | JWKS | on demand |
| staging | Supabase project `gymmate-staging` | JWKS | automatically from `main` |
| production | Supabase project `gymmate-prod` (Pro plan, PITR on) | JWKS | manual approval |

Each environment has its own Supabase project and secrets; production credentials are never used elsewhere. `NODE_ENV=production` refuses to start without `SUPABASE_URL` (no shared-secret tokens in production).

## Deploy (Cloud Run example)

```sh
gcloud builds submit --tag REGION-docker.pkg.dev/PROJECT/gymmate/api:$(git rev-parse --short HEAD)
# release step: run migrations once per deploy
gcloud run jobs execute gymmate-migrate --region REGION --wait   # runs `node dist/db/migrate.js`
gcloud run deploy gymmate-api --image ... --set-secrets DATABASE_URL=...,SENTRY_DSN=... \
  --set-env-vars NODE_ENV=production,SUPABASE_URL=https://<ref>.supabase.co,CORS_ORIGINS=https://gym.gymmate.app
```
Use the Supabase **connection pooler** URL (port 6543, transaction mode) for `DATABASE_URL` on serverless platforms. The first super admin is made from the command line after they sign in once: `npm run grant-role -- you@example.com super_admin`.

## Security notes

- Row Level Security is enabled on every table with no policies, and `anon`/`authenticated` lose all table grants, so Supabase's auto-generated REST API can't read GymMate data. Only the API (table owner) can.
- Input is validated with zod on every route; unknown fields are rejected on updates. Queries are parameterised (Kysely), so no SQL injection.
- Logs are structured JSON (pino) with `authorization`, cookies, passwords and tokens redacted.
- Rate limit per token (or IP): `RATE_LIMIT_PER_MINUTE`.

## Backups

Supabase Pro takes daily backups; enable **Point-in-Time Recovery** on production (restore to any second in the retention window). Keep 7 days minimum (14+ recommended once payments go live). Restore drill each quarter: restore PITR into a new project, point a staging API at it, run `npm test` smoke checks, and record the time it took.
