# GymMate

AI fitness app for Egypt that connects four sides in one place: **members**, **coaches**, **gym owners** and **gym desk staff (sales / reception)**, plus a platform **admin** console. Flutter app, Node/TypeScript API on PostgreSQL, Supabase for sign-in and photo storage.

## What's in the app

| Side | Features |
|---|---|
| Member | Code sign-in (phone or email), profile, GymMate Pass (monthly credits for partner gyms), ready programs and coach programs, offline-safe workout logging with a rest timer, last time's sets, the next weight to try and a plate calculator, camera rep counting with form cues and an Arabic/English voice coach (on the phone, no video leaves it), macro targets and an Egyptian weekly meal plan, a food diary and water tracker (foods from the Egyptian list, or snap a photo or describe a meal in your own words and AI estimates it; the coach can read it), a muscle map of what's recovered, their coach's meal plan with daily ticks, AI meal plans and programs, progress and photos, a progress report (week, month, 3 months) to share, nearby gyms with prices, the gym's open offers (taken off the price when joining online) and how busy they are, gym QR check-in, coaches marketplace and chat with voice notes and form videos, the coach's daily habits, challenges from their coach or gym with a live leaderboard, supplements shop, community |
| Coach | AI program drafts into the library (fitted to a client's profile), the client's food diary, a progress report to send on WhatsApp, challenges for clients with a leaderboard (workouts, minutes or volume), a public page with a short link to share (packages, client-approved before/after transformations, reviews, WhatsApp and Instagram), client reviews with public replies, daily habits per client (water, steps, sleep...) with 14 days of ticks, automatic messages (welcome, gone quiet, check-in day, every N workouts), voice notes, photos and form videos in the chat, intake form the client fills (with the coach's own questions), discount codes for packages, automatic renewal reminders with payment instructions, numbered receipts to send on WhatsApp, meal plans per client (targets calculated from the client, foods from the Egyptian list, one-tap suggested day, live macro totals, a library sent to many clients) with daily meal ticks and adherence, Today screen (who needs attention, compliance, renewals, monthly income), client roster with filters and tags, private notes, payments taken outside the app (cash, InstaPay, wallets), program library sent to many clients at once, group message, profile and certifications, packages, program editor, weekly check-ins, chat, earnings after the 15% GymMate fee, payouts |
| Gym owner | Branches, GymMate Pass partnership (paid per pass visit), plans (sold at the desk or online), offers and discount codes (open offers show to members browsing gyms), members, memberships with freezes and renewals, QR check-in, revenue and renewal-rate reports, crowd level, staff with roles, member challenges with a leaderboard (gym visits, workouts) |
| Gym desk | Fast check-in scan, add a walk-in and sell a plan, renewals |
| Company (HR) | GymMate Pass seats for employees: invite by email or phone, remove people, usage totals only (hidden under 5 active employees), invoices. GymMate admins add the company, its managers, contracts and invoices |
| Admin | Platform numbers (users, active members, workouts, sales, 14-day sign-ups), gym verification, coach certifications, reports and moderation, sellers, payouts, orders and refunds, users, feature flags |

Push notifications (renewal reminders, payments, coach requests, chat) go through Firebase Cloud Messaging; Firebase is used for nothing else.

## Layout

- `lib/main.dart` – the app's entry point
- `lib/platform/` – screens and state for every side (member, coach, gym, admin), the API client, sign-in, push (`push.dart`)
- `lib/features/workout/` – camera rep counter and form checks (pure Dart, unit tested) on ML Kit pose detection; `lib/features/nutrition/` – the meal plan screen
- `lib/core/` – nutrition math, meal planner and food database, voice coach, bilingual strings
- `backend/` – the API ([README](backend/README.md)): `/api/v1`, server-side role checks, audit log, feature flags, Paymob payments, Claude-powered AI, push delivery, scheduled jobs. Privacy policy and terms are served from `backend/public/` at `/privacy` and `/terms`.
- `docs/TRY_ON_PHONE.md` – run it on your phone; `docs/RELEASE.md` – accounts, settings and the launch checklist

## Run it

```sh
# API and database (Docker)
cd backend && docker compose up
# App, on a phone on the same Wi-Fi (camera features need a real device)
flutter pub get
flutter run
```

See [docs/TRY_ON_PHONE.md](docs/TRY_ON_PHONE.md) for the details and [docs/RELEASE.md](docs/RELEASE.md) for production builds.

## Tests

```sh
flutter analyze && flutter test
cd backend && npm run typecheck && npm test     # needs Postgres (docker compose up db)
```

CI runs both on every pull request. A test APK pointed at a hosted server can be built from Actions → Test APK.
