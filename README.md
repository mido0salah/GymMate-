# GymMate

AI fitness app with three experiences: **trainee**, **gym** and **coach**. Built with Flutter and Firebase.

## Status

| Phase | Scope | Status |
|---|---|---|
| 1. Trainee MVP | Sign-up, profile, ready splits, workout logging, camera rep counting + form cues, Arabic/English voice coach, macro targets, AI meal plan, progress charts, account deletion | ✅ Code done, needs Firebase project + device testing |
| 2. Gym app | Branches, membership plans, members, QR check-in, attendance history, renewal push alerts (3 days before), revenue dashboard, members-at-risk list, trainees link their membership with a code | ✅ Code done, needs device testing |
| 3. Coach app | Coach profiles + marketplace, packages (monthly / 3 months / session), Paymob checkout with 15% platform commission, client progress tracking, chat, reviews, earnings reports | ✅ Code done, needs Paymob account + device testing |
| 4. Your notebooks + launch | Form correction for the notebook's 12 exercises (plus squat, lunge, push-up), the notebook's diet formulas with a weekly Egyptian meal planner, gym staff (receptionist) accounts, Arabic system localization, Crashlytics, App Check, app icon, release signing, privacy policy + terms, full account deletion, CI | ✅ Code done, needs Firebase project + device testing |

## Architecture

> **Moving to the production platform.** The new central backend lives in [`backend/`](backend/README.md): PostgreSQL + a versioned REST API (`/api/v1`) with server-side role checks, audit log and feature flags. The app and the coming web dashboards (gym, seller, admin) move onto it phase by phase; until then the Firebase backend below keeps the current app working.

- `lib/core` – models, bilingual strings (`l10n/strings.dart`), Firebase repositories, nutrition math, voice coach (TTS)
- `lib/features/workout/pose` – pure-Dart rep counter and form checks (unit tested), fed by on-device ML Kit pose detection. Camera frames never leave the phone.
- `lib/features/*` – screens (auth, onboarding, splits, workout, nutrition, progress, profile)
- `functions/` – Cloud Functions (TypeScript): `generateMealPlan` calls Claude with the API key kept server-side, with a 5-plans/day quota per user; `onUserDeleted` erases a deleted user's data
- `lib/features/gym` – gym owner dashboard (open it from Profile → Gym dashboard) and the trainee's "My gym membership" QR screen
- `functions/` also has `claimMembership` (links a member to an app account with the join code) and `renewalReminders` (daily 10:00 Cairo push to members whose subscription ends within 3 days)
- `lib/features/coach` – coach marketplace (Coaches tab), coach profile + checkout, chat, and the coach dashboard (Profile → Coach dashboard)
- `functions/src/paymob.ts` – Paymob intention body, HMAC-SHA512 callback verification and commission split (unit tested)
- `functions/` coach flow: `createCoachCheckout` → Paymob hosted checkout → `paymobWebhook` (verifies HMAC and amount, activates the subscription, gives the coach access to the client's progress, opens the chat) → `expireCoachSubscriptions` (daily). `onCoachReviewWritten` keeps ratings in sync.
- `lib/features/workout/pose/exercise_specs.dart` – one data-driven spec per exercise (camera side, measured angle, start/peak thresholds, form rules), ported from `FORM_CORRECTION.ipynb`
- `lib/core/services/meal_planner.dart` + `food_database.dart` – weekly meal plan from the `DIET_PLAN.ipynb` formulas (Mifflin-St Jeor, ±500 kcal, goal macro splits), works offline; the Claude plan is optional
- `hosting/` – privacy policy and terms (Arabic + English), served by Firebase Hosting and linked in the app
- `firestore.rules` – users only see their own data and can't change their role; gym data is visible only to the gym owner and their staff (staff can't see revenue, edit plans or delete members), plus a linked member's own membership; payments and check-ins can't be edited or deleted

## Setup

1. Install Flutter (stable), Node 22, and the Firebase CLI (`npm i -g firebase-tools`).
2. Create a Firebase project (Blaze plan, needed for Cloud Functions). Enable **Authentication → Email/Password**, **Firestore** and **Cloud Messaging**. For iOS push, upload an APNs key in Firebase → Project settings → Cloud Messaging, and enable the Push Notifications capability in Xcode.
3. Connect the app:
   ```sh
   dart pub global activate flutterfire_cli
   flutterfire configure        # writes lib/firebase_options.dart and platform config files
   ```
4. Deploy the backend:
   ```sh
   firebase use <your-project-id>
   firebase functions:secrets:set ANTHROPIC_API_KEY   # key from console.anthropic.com
   (cd functions && npm install)
   firebase deploy --only firestore,functions,hosting   # rules, indexes, functions, legal pages
   ```
   The privacy policy and terms are then at `https://<project-id>.web.app/privacy.html` and `/terms.html` (use these URLs in the store listings). Replace `support@gymmate.app` in `hosting/*.html` with your real support email first.
4b. App Check: in Firebase → App Check, register the Android app with **Play Integrity** and the iOS app with **App Attest**. Debug builds use the debug provider: run the app once, copy the debug token it prints to the log, and add it under App Check → Manage debug tokens. The callable functions reject requests without a valid App Check token.
5. Paymob (coach payments):
   - In the Paymob dashboard, get your **secret key**, **public key**, **HMAC secret** and the **integration IDs** (card, wallet, …).
   - ```sh
     firebase functions:secrets:set PAYMOB_SECRET_KEY
     firebase functions:secrets:set PAYMOB_PUBLIC_KEY
     firebase functions:secrets:set PAYMOB_HMAC_SECRET
     ```
   - On first deploy, Firebase asks for `PAYMOB_INTEGRATION_IDS` (comma separated, e.g. `4097558,4097559`) and `PAYMOB_WEBHOOK_URL`. Use the `paymobWebhook` URL printed by the deploy (deploy once, then set it in `functions/.env` and deploy again).
   - Also set that URL as the transaction processed callback for each integration in the Paymob dashboard.
   - Test with Paymob test credentials first. The platform keeps 15% (`COMMISSION_RATE` in `functions/src/index.ts`, `platformCommissionPct` in the app). Coach payouts are paid out manually from your Paymob balance for now. Each subscription stores `coachEarnings`.
6. Run on a real phone (the camera features need a physical device):
   ```sh
   flutter pub get
   flutter run
   ```

## Release

Android:
```sh
keytool -genkey -v -keystore ~/gymmate-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```
Create `android/key.properties` (git-ignored, never commit it):
```
storePassword=...
keyPassword=...
keyAlias=upload
storeFile=/home/you/gymmate-upload.jks
```
Then `flutter build appbundle` and upload `build/app/outputs/bundle/release/app-release.aab` to Play Console. Without `key.properties`, release builds fall back to debug keys (fine for testing, rejected by Play).

iOS: open `ios/Runner.xcworkspace`, pick your team under Signing & Capabilities, add the Push Notifications capability, then `flutter build ipa`.

Crash reports appear in Firebase → Crashlytics (release builds only).

## Gym staff

The owner opens the gym dashboard → badge icon → shares the staff code. The receptionist signs up in the app, opens Profile → Gym dashboard → "Join a gym as staff" and enters the code. Staff see only Members and Scan. The owner can remove staff or make a new code at any time.

## Tests

```sh
flutter analyze
flutter test
(cd functions && npm test)                   # builds + Paymob/commission tests
(cd rules-test && npm install && npm test)   # security rules on the Firestore emulator (needs Java)
```

CI (`.github/workflows/ci.yml`) runs all three on every pull request.

## Before publishing

- Change the bundle/application id (`com.gymmate.gymmate`) to your own in Android and iOS if you want a different one (do it before `flutterfire configure`).
- Replace the support email in `hosting/privacy.html` and `hosting/terms.html`, and have the terms reviewed for your business (refund policy, commission).
- The app icon is generated from `assets/icon/icon.png` (`dart run flutter_launcher_icons` after replacing it).
- Store listing: data safety form (camera processed on device; account, fitness and health data stored; payments by Paymob), screenshots, and the content rating questionnaire.

## Try the new platform on your phone

Releasing to the stores: [docs/RELEASE.md](docs/RELEASE.md). See [docs/TRY_ON_PHONE.md](docs/TRY_ON_PHONE.md): `docker compose up --build` in `backend/`, then `flutter run -t lib/main_platform.dart`. The app in `lib/platform/` uses the new API (programs, workouts with camera tracking and offline sync, progress, coaching, chat). `lib/main.dart` is still the Firebase build.
