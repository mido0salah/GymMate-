# جرّب GymMate على موبايلك · Try GymMate on your phone

The new app runs against the new GymMate server on your own computer. No accounts or keys are needed. It takes about 10 minutes the first time.

## اللي محتاجه · What you need
- Your computer, with Flutter already installed (the same setup you used to run the app before).
- **Docker Desktop**: https://www.docker.com/products/docker-desktop/ (install it and open it once).
- The phone and the computer on **the same Wi-Fi**.

## الخطوات · Steps

1. **Get the code** (in the project folder):
   ```sh
   git fetch origin
   git checkout web-dashboards
   ```
   (Once the pull requests are merged, use `main` instead.)

2. **Start the server** (leave this window open):
   ```sh
   cd backend
   docker compose up --build
   ```
   The first run downloads and builds for a few minutes. It's ready when you see `Server listening at http://...:8080`.
   On Windows, if a firewall prompt appears, choose **Allow**.

3. **Find your computer's address**:
   - Windows: run `ipconfig` and copy the **IPv4 Address** (for example `192.168.1.20`).
   - Mac: run `ipconfig getifaddr en0`.

4. **Run the app on the phone** (connect it with a cable, open a second window in the project folder):
   ```sh
   flutter run -t lib/main_platform.dart
   ```

5. **Sign in** in the app:
   - Server address: `http://<your address>:8080`, for example `http://192.168.1.20:8080`.
   - Type your email and name, then press **Sign in**. You can also tap a demo account.

If the app says it can't reach the server, check that Docker is still running, that both devices are on the same Wi-Fi, and that the address ends in `:8080`. You can also open `http://<your address>:8080/ready` in the phone's browser; it should show `{"ok":true}`.

## جرّب الحاجات دي · Things to try

**As a member (your own email):**
1. Fill in your profile, then open **Train** and start a ready-made program.
2. Open a day, log a few sets, and use **Use camera** on Squat or Push-up to count reps and check your form. Press **Finish workout**. If you beat an earlier number, you'll see your new personal records.
3. Turn on airplane mode, log a workout, and finish it. The app keeps it, and it uploads by itself the next time you open the app online.
4. **Nutrition**: your daily targets and a 7-day Egyptian meal plan.
5. **Progress**: weekly volume, streak, records, body weight (tap **Add**) and workout history.
6. **Coach**: find a coach (Karim Samir and Salma Mostafa are demo coaches), open one, and request coaching.

**As the coach (same phone):**
1. In **Me**, press **Sign out**, then tap the demo account **Karim Samir · coach**.
2. Open **Me → Coach dashboard**. Your request is under **New requests**; accept it.
3. Open the client to see their progress, workouts and records (read-only). In **Program**, create a plan from a template, change the weights, and press **Save & send**.
4. Open **Messages** and send a message.

**Back as the member:** sign out, then sign in again with your own email.
- **Train** now shows the coach's program, marked "From your coach". You can't edit it; only the coach can.
- In **Coach**, the chat has the coach's message (it arrives live while the app is open). Send a **Weekly check-in**. The coach can reply to it from the client page.
- **End coaching** removes the coach's access to your data right away.

To try both sides at the same time, run the app on a second phone or an emulator signed in as the coach; chat messages arrive live on both.

**The gym side (owner, front desk, member):**
1. Sign out, then tap **Ahmed Fathy · gym owner**. Open **Me → Gym dashboard**: members, check-ins, revenue, busy hours and members at risk of leaving.
2. In **Members**, press **New member**, type your own name and phone, choose a plan, and save. Open the new member and copy the **join code**.
3. Sign out, sign in with your own email, open **Me → My gym**, and type the join code. You'll see your membership, days left, and your **Entry QR** (it changes every few seconds so a screenshot can't be reused).
4. Show that QR to a second phone signed in as **Nour El-Din · front desk** on **Gym dashboard → Check-in** (point the camera at it), or press **Type code** there. The result shows at once (allowed, already checked in, expired, frozen...).
5. **Yasmin Tarek** is a ready Power Zone member with an active membership, if you want to skip steps 2–3.
6. Scanning the gym's own code from the member side (**My gym → Scan the gym code**) asks for your location, because it only works inside the gym. Allow it when asked.
7. Notifications (bell on **Train**): membership reminders and check-in results appear there.

**Paying in the app (test checkout, no real money):**
1. As your own account, open **Coach → Karim Samir**. Under **Packages**, press **Subscribe and pay**. A test payment page opens in the browser: press **Pay**, then go back to the app. It confirms by itself in a few seconds, and Karim becomes your coach.
2. **Me → My gym → Renew or buy online** sells the gym's online plans the same way (Yasmin is a ready member to try it with).
3. **Me → My payments** lists everything you paid.
4. As **Karim**, the coach dashboard has two new buttons at the top: **My packages** (add or change prices) and **Earnings** (each sale is held 7 days before it can be withdrawn; the 15% platform commission is already taken off).
5. As **Ahmed (owner)**: **Gym dashboard → Plans**, tap a plan to sell it online or at the front desk only. The overview has **Online sales and withdrawals**.
6. Press **Decline** on the test page to see a failed payment.

**AI features (need a Claude API key):**
1. Create a file `backend/.env` with one line: `ANTHROPIC_API_KEY=your-key`, then restart `docker compose up`.
2. **Nutrition → AI meal plan**: Egyptian meals for your targets and budget.
3. **Train → AI program**: pick days, time and equipment; it builds a program from the exercise library. Press **Start this program**.
4. **Train → Ask GymMate**: training and food questions in Arabic or English.
Without a key these screens say AI isn't set up; everything else works. The camera rep counter and form checks run on the phone and don't need a key.

**Supplements shop (test checkout):**
1. **Me → Supplements shop** (or **Train → Shop**): browse Hossam Nutrition's products, search, or filter by category.
2. Open a product, choose the quantity, **Add to cart**, then open the cart, type a delivery address and press **Pay**. Pay on the test page and go back; the order shows in **My orders** (receipt icon).
3. Sign out and tap **Hossam Ibrahim · supplement seller**. **Me → My store**: **Orders** (move a paid order to preparing, shipped, delivered, or cancel it with a full refund), **Products** (add or edit, set stock), and **Earnings**.
4. Your own account can press **Me → Sell in the shop** to apply as a seller; an admin approves it.

**Community:**
1. Tap the people icon on **Train** (or **Me → Community**). **Everyone** has demo posts from Karim, Yasmin and others; like one and add a comment.
2. **New post**: write something and choose who sees it: everyone, or only your gym's members (Yasmin can post to Power Zone only).
3. Tap a name to open their profile and **Follow**; their posts then show under **Following**. The menu on a post lets you **Report** or **Block**.
4. Finish a workout and press **Share with the community** to post a summary card (time, sets, volume and any new records).
5. Links are refused, and three reports from different people hide a post until a moderator looks at it.

**Privacy:**
- **Me → Privacy and my data → Download my data** shows everything the server holds about you.
- **Delete my account** asks you to type the word to confirm, then deletes your data and signs you out. Try it on a throwaway email, not on a demo account you still need. Ahmed (gym owner) is told to close or transfer the gym first.

## لوحة التحكم على الكمبيوتر · Web dashboard

The same app runs in Chrome on your computer, which is easier for the gym dashboard and the admin console.

1. With the server running, open a second terminal in the project folder and run `flutter run -d chrome -t lib/main_platform.dart`.
2. Server address: `http://localhost:8080`.
3. Tap **Ahmed Fathy · gym owner**, then **Me → Gym dashboard** for members, check-ins, plans and reports.
4. Or tap **Rana Magdy · platform admin**, then **Me → Admin console**: reports from the community, coach certificates, seller applications, payout requests, orders and refunds, users, and switching features on or off. On a wide window it shows a side menu.

The camera rep counter is phone-only, so the web version hides that button.

## الدخول بكود على الإيميل (Supabase) · Real code sign-in

Optional. Instead of the demo email sign-in, the app sends a 6-digit code to your email through your Supabase project.

1. In `backend/.env` (create it next to `docker-compose.yml`; never commit it):
   ```
   SUPABASE_URL=https://<project>.supabase.co
   SUPABASE_SERVICE_ROLE_KEY=sb_secret_...
   ```
   The secret key is in Supabase → Settings → API Keys → Secret keys. If Settings → JWT Keys says the project still signs with the **Legacy HS256** secret, also add `SUPABASE_JWT_SECRET=<that secret>`.
2. Restart the server: `docker compose up --build`. On start it also creates the private photo buckets.
3. Run the app with your server address and the **publishable** key (`sb_publishable_...`, safe to put in the app):
   ```sh
   flutter run -t lib/main_platform.dart --dart-define=API_URL=http://192.168.1.20:8080 --dart-define=SUPABASE_URL=https://<project>.supabase.co --dart-define=SUPABASE_ANON_KEY=sb_publishable_...
   ```
4. Type your email, then the code from the message. The demo accounts are hidden in this mode.
5. Make yourself admin once: `docker compose exec api node dist/scripts/grant-role.js you@example.com super_admin`.

## سيرفر أونلاين للتجربة · Online test server (Render)

To let someone far away try the app, run the server on Render's free plan with your Supabase database.

1. Render → **New → Blueprint** → pick this repository. It reads `render.yaml` and asks for two values:
   - `DATABASE_URL`: Supabase → **Connect** → **Session pooler** string, with your database password in it.
   - `SUPABASE_SERVICE_ROLE_KEY`: Supabase → Settings → API Keys → secret key (`sb_secret_...`).
2. Wait for the deploy, then open `https://<your-service>.onrender.com/ready`. It should show `{"ok":true}`.
3. GitHub → **Actions → Test APK → Run workflow**, paste that address, and run it. The APK appears under **Releases → test-build**; send it to testers.

Free servers sleep after 15 minutes without use; the first open after that takes about a minute. Online payments are off on this server.

## إيقاف · Stopping
Press `Ctrl+C` in the server window. Your data stays for next time. To start over with a clean database, run `docker compose down -v`.

## ملاحظات · Notes
- Signing in with only an email works on this development server only. It refuses to start in staging or production. The real sign-in (password or phone code through Supabase) needs the Supabase project, which is on the setup list.
- The original Firebase app is unchanged and still runs with plain `flutter run`.
