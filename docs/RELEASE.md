# Releasing GymMate · إطلاق GymMate

This is the path from the code in this repo to the app in Google Play and the App Store. Steps marked **(you)** need your accounts, money or a decision; everything else is ready in the code.

## 1. Accounts and keys (you)

| What | Where | Used for |
|---|---|---|
| Supabase project | supabase.com → New project (region: Frankfurt, closest to Egypt) | Sign-in codes, photo storage |
| Postgres database | Supabase's own database, or any managed Postgres 16 | The API's data |
| Server hosting | Google Cloud Run, Render, Fly.io or a VPS with Docker | Runs `backend/` |
| Domain | e.g. `api.gymmate.app` | HTTPS address for the API and Paymob callbacks |
| Paymob | accept.paymob.com, live mode after KYC | Card and wallet payments |
| Anthropic API key | console.anthropic.com | AI meal plans, programs, Ask GymMate |
| SMS provider | Twilio or Vonage, connected in Supabase → Auth → Phone | Phone sign-in codes (email codes work without it) |
| Sentry | sentry.io (free tier is enough to start) | Error reports from the server and the app (one project each) |
| Firebase project | console.firebase.google.com, free plan | Push notifications only (Cloud Messaging). Add an Android and an iOS app. |
| Google Play Console | one-time $25 | Android release |
| Apple Developer Program | $99 a year, plus a Mac or Codemagic for builds | iOS release |
| Support email | e.g. `support@gymmate.app` | Store listings, privacy policy |

## 2. Supabase settings

1. **Auth → Providers → Email**: enabled, "Confirm email" on.
2. **Auth → Email templates → Magic link**: put the 6-digit code in the message, for example `كود الدخول بتاعك: {{ .Token }}`. The app asks for the code; it doesn't use links.
3. **Auth → Providers → Phone**: enable and connect your SMS provider (optional at launch).
4. **Project settings → API**: copy the project URL, the `anon` key (goes into the app) and the `service_role` key (server only, never in the app).
5. Run `npm run setup-storage` in `backend/` once with the service key set, to create the private photo bucket.

## 3. Server

Set these on the hosting platform (see `backend/.env.example`):

```
NODE_ENV=production
DATABASE_URL=postgres://...            # with ?sslmode=require
SUPABASE_URL=https://<project>.supabase.co
SUPABASE_SERVICE_ROLE_KEY=...
PUBLIC_API_URL=https://api.gymmate.app
CORS_ORIGINS=https://admin.gymmate.app
QR_SECRET=<64 random characters>      # openssl rand -hex 32
PAYMENTS_PROVIDER=paymob
PAYMOB_SECRET_KEY=... PAYMOB_PUBLIC_KEY=... PAYMOB_HMAC_SECRET=... PAYMOB_INTEGRATION_IDS=...
ANTHROPIC_API_KEY=...
SENTRY_DSN=...
FCM_SERVICE_ACCOUNT=...                # Firebase → Project settings → Service accounts → Generate new private key (JSON, or base64 of it)
MIN_APP_VERSION=1.0.0
JOBS=true                              # or run `npm run jobs` every 10 minutes from a scheduler
```

Then:

1. `MIGRATE_ON_START=true` for the first deploy (or run `npm run migrate` once).
2. Make yourself admin: sign in to the app once with your email, then `npm run grant-role -- you@example.com super_admin`.
3. In the Paymob dashboard set the callback to `https://api.gymmate.app/api/v1/payments/paymob/callback` and the redirect to `https://api.gymmate.app/api/v1/payments/return`.
4. Check `https://api.gymmate.app/ready` answers `{"ok":true}`.
5. Turn on features from the admin API (`/api/v1/admin/feature-flags`): `marketplace.supplements`, `community`, `ai.*`. They start off in production.
6. Daily database backups: on Supabase they're automatic (Pro plan adds point-in-time recovery). Elsewhere see "Backups" in `backend/README.md`.

## 4. App builds

The store app is `lib/main.dart`. Production builds take the server and Supabase project at build time, which switches sign-in to phone or email codes and hides the demo accounts.

```
flutter build appbundle --release \
  --dart-define=API_URL=https://api.gymmate.app \
  --dart-define=SUPABASE_URL=https://<project>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<anon key> \
  --dart-define=SENTRY_DSN=<app project DSN> \
  --dart-define=FIREBASE_API_KEY=... --dart-define=FIREBASE_APP_ID=... \
  --dart-define=FIREBASE_SENDER_ID=... --dart-define=FIREBASE_PROJECT_ID=...

flutter build ipa --release --dart-define=...   # same values, on a Mac or Codemagic
```

- Push: the FIREBASE_* values are in Firebase → Project settings → Your apps (Android app). Instead, you can put `google-services.json` in `android/app/` and `GoogleService-Info.plist` in `ios/Runner/` (both git-ignored). For iOS also upload an APNs key in Firebase → Cloud Messaging and turn on the Push Notifications capability in Xcode. Without any of this the app works, just without push.
- Android signing: create an upload key once (`keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`) and fill `android/key.properties`. Keep the keystore safe and out of git.
- When you release a version that older phones must not use, raise `version:` in `pubspec.yaml`, `appVersion` in `lib/platform/api/api_client.dart`, and `MIN_APP_VERSION` on the server after the new version is live in both stores.
- Release builds only talk HTTPS. For testing on your Wi-Fi with `http://`, use `flutter run` (debug).

### Web dashboard (gyms and admins)

```
flutter build web --release --no-web-resources-cdn \
  --dart-define=API_URL=https://api.gymmate.app --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
```

Upload `build/web` to any static host (Firebase Hosting, Netlify, Cloudflare Pages) at e.g. `https://app.gymmate.app`, and add that address to the server's `CORS_ORIGINS`. Gym staff and admins sign in there with the same code sign-in.

## 5. Store listing (draft)

**Name:** GymMate: جيم، كوتش وتغذية

**Short description (80):** تمرينك وأكلك والكوتش والجيم في تطبيق واحد، بالعربي.

**Full description:**

> GymMate بيجمع كل حاجة محتاجها في رحلتك الرياضية:
> • برامج تمرين جاهزة أو من الكوتش بتاعك، وتسجيل العدّات والأوزان حتى من غير نت.
> • الكاميرا بتعدّ العدّات وبتصحح أداءك على الموبايل نفسه، من غير ما نرفع أي فيديو.
> • خطة أكل مصرية على قد سعراتك وميزانيتك، وبرامج بالذكاء الاصطناعي.
> • لاقي كوتش أونلاين، اشترك وادفع من التطبيق، وتابع معاه بالشات والمتابعة الأسبوعية.
> • اشتراك الجيم والدخول بكود QR، وتذكير قبل ما الاشتراك يخلص.
> • متجر مكملات من بايعين معتمدين.
> • مجتمع تشارك فيه أرقامك وتمارينك وتتابع أصحابك.
>
> GymMate brings your training, nutrition, coach and gym together, in Arabic and English.

**Category:** Health & Fitness. **Content rating:** Everyone / 12+ (user-generated content with reporting and blocking). **Age:** 16+ in the policy.

**Screenshots to take** (phone, Arabic): Train tab with a program, camera rep counter, nutrition plan, coach profile with packages, gym entry QR, shop, community feed.

## 6. Store forms

**Google Play → Data safety:**
- Collected: name, email, phone (account); health and fitness (workouts, body measurements); photos (progress photos, optional); purchase history; messages (coach chat); user-generated content (community); app interactions; crash logs; device id (push).
- Shared: purchase data with Paymob; profile and question text with Anthropic (only when the person uses AI features); delivery address with the seller.
- Encrypted in transit: yes. Deletion: yes, in the app (Me → Privacy and my data) and by email.
- Privacy policy URL: `https://api.gymmate.app/privacy` (served by the API from `backend/public/`; terms at `/terms`).
- Account deletion URL (Play asks for a web link too): point it to the privacy page's "Your rights" section or a support form.

**App Store → App privacy:** the same data types, "Data linked to you", not used for tracking. Sign in with Apple is **not** required because the app only offers its own phone/email sign-in.

**Health and payments review notes:** the app is not a medical device; AI advice is general and says so; supplements are sold by registered Egyptian sellers; coaching and gym plans are services used outside the app, so they go through Paymob, not in-app purchase.

## 7. Launch checklist

- [ ] Legal review of `backend/public/privacy.html` and `backend/public/terms.html` (Egyptian Personal Data Protection Law 151/2020; consumer protection for the shop).
- [ ] Commission rates confirmed (`COMMISSION_COACH`, `COMMISSION_GYM`, `COMMISSION_SHOP`, `PICKUP_GYM_SHARE`, the pickup gym's part of the shop commission, and `COACH_GYM_SHARE`, the recommending gym's part of the coaching commission).
- [ ] GymMate Premium price decided and set (`PREMIUM_PRICE`, EGP per 30 days; unset = not sold) with `AI_PREMIUM_DAILY_LIMIT`.
- [ ] Paymob live mode tested with a real small payment and a refund.
- [ ] One real gym onboarded end to end: plans, staff, members, check-in at the door.
- [ ] Two or three real coaches published and verified.
- [ ] Support email answered daily; someone assigned to the moderation queue (`/admin/reports`) and payouts (`/admin/payouts`).
- [ ] Sentry alerts go to your phone.
- [ ] Server on an always-on plan (on Render: `starter`, not `free`), `NODE_ENV=production`, `SEED_DEMO=false`, and a clean database without the demo gyms.
- [ ] `FCM_SERVICE_ACCOUNT` set and a test push received on Android and iPhone (renew reminder, chat message).
- [ ] New gyms verified in the admin console (Admin → Gyms). Unverified gyms work for their own desk, but members don't see them and can't buy online.
- [ ] Google Play: new personal developer accounts must run a closed test with at least 12 testers for 14 days before production access.
- [ ] Internal testing track on Play and TestFlight with 10–20 people for a week before public release.
