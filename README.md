# GymMate

AI fitness app with three experiences: **trainee**, **gym** and **coach**. Built with Flutter and Firebase.

## Status

| Phase | Scope | Status |
|---|---|---|
| 1. Trainee MVP | Sign-up, profile, ready splits, workout logging, camera rep counting + form cues, Arabic/English voice coach, macro targets, AI meal plan, progress charts, account deletion | ✅ Code done, needs Firebase project + device testing |
| 2. Gym app | Branches, membership plans, members, QR check-in, attendance history, renewal push alerts (3 days before), revenue dashboard, members-at-risk list, trainees link their membership with a code | ✅ Code done, needs device testing |
| 3. Coach app | Coach profiles + marketplace, packages (monthly / 3 months / session), Paymob checkout with 15% platform commission, client progress tracking, chat, reviews, earnings reports | ✅ Code done, needs Paymob account + device testing |
| 4. Launch | Payments, store listings, privacy policy, analytics/crash reporting | Planned |

## Architecture

- `lib/core` – models, bilingual strings (`l10n/strings.dart`), Firebase repositories, nutrition math, voice coach (TTS)
- `lib/features/workout/pose` – pure-Dart rep counter and form checks (unit tested), fed by on-device ML Kit pose detection. Camera frames never leave the phone.
- `lib/features/*` – screens (auth, onboarding, splits, workout, nutrition, progress, profile)
- `functions/` – Cloud Functions (TypeScript): `generateMealPlan` calls Claude with the API key kept server-side, with a 5-plans/day quota per user; `onUserDeleted` erases a deleted user's data
- `lib/features/gym` – gym owner dashboard (open it from Profile → Gym dashboard) and the trainee's "My gym membership" QR screen
- `functions/` also has `claimMembership` (links a member to an app account with the join code) and `renewalReminders` (daily 10:00 Cairo push to members whose subscription ends within 3 days)
- `lib/features/coach` – coach marketplace (Coaches tab), coach profile + checkout, chat, and the coach dashboard (Profile → Coach dashboard)
- `functions/src/paymob.ts` – Paymob intention body, HMAC-SHA512 callback verification and commission split (unit tested)
- `functions/` coach flow: `createCoachCheckout` → Paymob hosted checkout → `paymobWebhook` (verifies HMAC and amount, activates the subscription, gives the coach access to the client's progress, opens the chat) → `expireCoachSubscriptions` (daily). `onCoachReviewWritten` keeps ratings in sync.
- `firestore.rules` – users only see their own data and can't change their role; gym data is visible only to the gym owner, plus a linked member's own membership; payments and check-ins can't be edited or deleted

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
   firebase deploy --only firestore,functions   # rules, indexes and functions
   ```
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

## Tests

```sh
flutter analyze
flutter test
(cd functions && npm test)                   # builds + Paymob/commission tests
(cd rules-test && npm install && npm test)   # security rules on the Firestore emulator (needs Java)
```

## Before publishing

- Change the bundle/application id (`com.gymmate.gymmate`) to your own in Android and iOS.
- App icons and splash screen.
- Android release signing key; iOS signing team in Xcode.
- Privacy policy URL (camera, health-related data, account deletion are already handled in-app).
- Turn on Firebase App Check and set `enforceAppCheck: true` in `functions/src/index.ts`.
