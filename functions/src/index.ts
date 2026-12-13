import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore, Timestamp } from "firebase-admin/firestore";
import * as functionsV1 from "firebase-functions/v1";
import { HttpsError, onCall, onRequest } from "firebase-functions/v2/https";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { getMessaging } from "firebase-admin/messaging";
import { defineSecret, defineString } from "firebase-functions/params";
import { getAuth } from "firebase-admin/auth";
import {
  buildIntentionBody,
  splitCommission,
  subscriptionIdFromTransaction,
  verifyTransactionHmac,
} from "./paymob.js";
import { logger } from "firebase-functions";
import { z } from "zod";
import { timingSafeEqual } from "node:crypto";

initializeApp();
const db = getFirestore();

const ANTHROPIC_API_KEY = defineSecret("ANTHROPIC_API_KEY");
const REGION = "europe-west1";
const MAX_PLANS_PER_DAY = 5;

const MealPlan = z.object({
  meals: z.array(
    z.object({
      name: z.string(),
      items: z.array(z.string()),
      calories: z.number(),
      proteinG: z.number(),
      carbsG: z.number(),
      fatG: z.number(),
    }),
  ),
  tips: z.array(z.string()),
});

type Profile = {
  name?: string;
  sex: "male" | "female";
  age: number;
  heightCm: number;
  weightKg: number;
  goal: "cut" | "bulk" | "tone";
  activity: "sedentary" | "light" | "moderate" | "active" | "veryActive";
  languageCode?: string;
};

const ACTIVITY: Record<Profile["activity"], number> = {
  sedentary: 1.2,
  light: 1.375,
  moderate: 1.55,
  active: 1.725,
  veryActive: 1.9,
};

/** Same formula as the app's NutritionCalculator (from the diet-plan notebook). */
export function macroTargets(p: Profile) {
  const base = 10 * p.weightKg + 6.25 * p.heightCm - 5 * p.age;
  const bmr = p.sex === "male" ? base + 5 : base - 161;
  const tdee = bmr * ACTIVITY[p.activity];
  let calories = p.goal === "cut" ? tdee - 500 : p.goal === "bulk" ? tdee + 500 : tdee;
  calories = Math.max(calories, p.sex === "male" ? 1500 : 1200, bmr);
  const split =
    p.goal === "cut" ? [0.4, 0.3, 0.3] : p.goal === "bulk" ? [0.3, 0.5, 0.2] : [0.3, 0.4, 0.3];
  return {
    calories: Math.round(calories),
    proteinG: Math.round((calories * split[0]) / 4),
    carbsG: Math.round((calories * split[1]) / 4),
    fatG: Math.round((calories * split[2]) / 9),
  };
}

/**
 * Generates a one-day meal plan that hits the user's macro targets and stores
 * it under users/{uid}/mealPlans. The API key never reaches the app.
 */
export const generateMealPlan = onCall(
  { region: REGION, secrets: [ANTHROPIC_API_KEY], timeoutSeconds: 120, enforceAppCheck: true },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");

    const userRef = db.collection("users").doc(uid);
    const snap = await userRef.get();
    const profile = snap.data() as Profile | undefined;
    if (!profile?.weightKg) throw new HttpsError("failed-precondition", "Complete your profile first.");

    // Simple per-user daily quota to cap AI spend.
    const since = new Date(Date.now() - 24 * 60 * 60 * 1000);
    const recent = await userRef.collection("mealPlans").where("createdAt", ">", since).count().get();
    if (recent.data().count >= MAX_PLANS_PER_DAY) {
      throw new HttpsError("resource-exhausted", "Daily meal plan limit reached.");
    }

    const t = macroTargets(profile);
    const arabic = (profile.languageCode ?? "ar") === "ar";
    const client = new Anthropic({ apiKey: ANTHROPIC_API_KEY.value() });

    const prompt = [
      `Create a one-day meal plan for a gym trainee.`,
      `Goal: ${profile.goal}. Sex: ${profile.sex}. Age: ${profile.age}. Weight: ${profile.weightKg} kg.`,
      `Daily targets: ${t.calories} kcal, ${t.proteinG} g protein, ${t.carbsG} g carbs, ${t.fatG} g fat.`,
      `Use 4-5 meals built from affordable foods commonly available in Egypt and the Arab region,`,
      `with gram or household portions for each item. The meal totals should land within 5% of the targets.`,
      `Add 2-3 short practical tips. Do not give medical advice.`,
      arabic
        ? `Write meal names, items and tips in Egyptian Arabic.`
        : `Write meal names, items and tips in English.`,
    ].join("\n");

    try {
      // Server-side fallback: if the request is declined by a safety
      // classifier, the API retries it on a fallback model in the same call.
      const response = await client.beta.messages.parse({
        model: "claude-opus-5-5",
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
        max_tokens: 8000,
        output_config: { effort: "low", format: betaZodOutputFormat(MealPlan) },
        messages: [{ role: "user", content: prompt }],
      });
      if (response.stop_reason === "refusal" || !response.parsed_output) {
        throw new HttpsError("internal", "Could not create a plan. Try again.");
      }
      const plan = { ...response.parsed_output, targets: t, createdAt: FieldValue.serverTimestamp() };
      await userRef.collection("mealPlans").add(plan);
      return { ...response.parsed_output, targets: t };
    } catch (err) {
      if (err instanceof HttpsError) throw err;
      if (err instanceof Anthropic.RateLimitError) {
        throw new HttpsError("resource-exhausted", "AI service is busy. Try again shortly.");
      }
      if (err instanceof Anthropic.APIError) {
        logger.error("Anthropic API error", { status: err.status, message: err.message });
        throw new HttpsError("unavailable", "AI service error.");
      }
      logger.error("generateMealPlan failed", err);
      throw new HttpsError("internal", "Unexpected error.");
    }
  },
);

/** Deletes all of a user's data when their account is deleted (store policy requirement). */
export const onUserDeleted = functionsV1
  .region(REGION)
  .auth.user()
  .onDelete(async (user) => {
    const uid = user.uid;
    // Personal data: profile, sessions, meal plans, memberships links.
    await db.recursiveDelete(db.collection("users").doc(uid));
    // Coach profile with its packages and reviews (if the user was a coach).
    await db.recursiveDelete(db.collection("coaches").doc(uid));
    // Chats the user took part in (both sides lose the thread, as promised in
    // the privacy policy: deleting an account deletes its messages).
    const chats = await db.collection("chats").where("participants", "array-contains", uid).get();
    for (const c of chats.docs) await db.recursiveDelete(c.ref);
    // Reviews the user wrote on coaches are keyed by the client's uid.
    const coaches = await db.collection("coaches").select().get();
    const writer = db.bulkWriter();
    for (const c of coaches.docs) void writer.delete(c.ref.collection("reviews").doc(uid));
    // Gym records stay with the gym (they are the gym's business records), but
    // they are unlinked from the deleted account.
    const members = await db.collectionGroup("members").where("uid", "==", uid).get();
    for (const m of members.docs) void writer.update(m.ref, { uid: FieldValue.delete() });
    const staffAt = await db.collection("gyms").where("staffUids", "array-contains", uid).get();
    for (const g of staffAt.docs) {
      void writer.update(g.ref, { staffUids: FieldValue.arrayRemove(uid), [`staffNames.${uid}`]: FieldValue.delete() });
    }
    await writer.close();
    logger.info("Deleted user data", { uid, chats: chats.size, memberships: members.size });
  });

function safeEqual(a: string, b: string): boolean {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
}

// ---------------------------------------------------------------------------
// Gym app
// ---------------------------------------------------------------------------

/**
 * Adds the signed-in user as staff (receptionist) of a gym, using the code the
 * owner shows in the app (`<gymId>.<token>`). Staff can add members, renew and
 * scan entries; they can't see revenue, edit plans or delete members.
 */
export const claimStaff = onCall({ region: REGION, enforceAppCheck: true }, async (request) => {
  const uid = request.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");
  const parts = String(request.data?.code ?? "").trim().split(".");
  if (parts.length !== 2 || parts.some((p) => !p || p.includes("/"))) {
    throw new HttpsError("invalid-argument", "Invalid code.");
  }
  const [gymId, token] = parts;
  const gymRef = db.collection("gyms").doc(gymId);
  const [gym, invite, user] = await Promise.all([
    gymRef.get(),
    gymRef.collection("private").doc("staffInvite").get(),
    db.collection("users").doc(uid).get(),
  ]);
  if (!gym.exists || !invite.exists || !safeEqual(String(invite.get("token") ?? ""), token)) {
    throw new HttpsError("not-found", "Invalid code.");
  }
  if (gym.get("ownerUid") === uid) throw new HttpsError("failed-precondition", "You own this gym.");
  const name = String(user.get("name") ?? request.auth?.token.email ?? "Staff").slice(0, 60);
  await gymRef.update({ staffUids: FieldValue.arrayUnion(uid), [`staffNames.${uid}`]: name });
  return { gymId, gymName: gym.get("name") ?? "" };
});

/**
 * Links a gym membership to the signed-in trainee using the join code the gym
 * gave them (`<gymId>.<memberId>.<token>`). After this the trainee sees their
 * entry QR in the app and receives renewal reminders.
 */
export const claimMembership = onCall({ region: REGION, enforceAppCheck: true }, async (request) => {
  const uid = request.auth?.uid;
  if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");
  const code = String(request.data?.code ?? "").trim();
  const parts = code.split(".");
  if (parts.length !== 3 || parts.some((p) => !p || p.includes("/"))) {
    throw new HttpsError("invalid-argument", "Invalid code.");
  }
  const [gymId, memberId, token] = parts;
  const gymRef = db.collection("gyms").doc(gymId);
  const memberRef = gymRef.collection("members").doc(memberId);

  await db.runTransaction(async (tx) => {
    const [gym, member] = await Promise.all([tx.get(gymRef), tx.get(memberRef)]);
    if (!gym.exists || !member.exists || member.get("qrToken") !== token) {
      throw new HttpsError("not-found", "Invalid code.");
    }
    const linked = member.get("uid");
    if (linked && linked !== uid) throw new HttpsError("already-exists", "Code already used.");
    tx.update(memberRef, { uid });
    tx.set(db.collection("users").doc(uid).collection("memberships").doc(gymId), {
      gymId,
      memberId,
      gymName: gym.get("name") ?? "",
      linkedAt: FieldValue.serverTimestamp(),
    });
  });
  return { ok: true };
});

/**
 * Daily at 10:00 Cairo time: notifies members whose subscription ends within
 * the next 3 days. Each member is reminded once per subscription period.
 */
export const renewalReminders = onSchedule(
  { region: REGION, schedule: "0 10 * * *", timeZone: "Africa/Cairo" },
  async () => {
    const now = new Date();
    const in3Days = new Date(now.getTime() + 3 * 24 * 60 * 60 * 1000);
    const snap = await db
      .collectionGroup("members")
      .where("endDate", ">", Timestamp.fromDate(now))
      .where("endDate", "<=", Timestamp.fromDate(in3Days))
      .get();

    let sent = 0;
    for (const doc of snap.docs) {
      const m = doc.data();
      const endKey = (m.endDate as Timestamp).toMillis();
      if (!m.uid || m.reminderSentFor === endKey) continue;

      const user = await db.collection("users").doc(m.uid).get();
      const fids: string[] = user.get("fcmFids") ?? [];
      const arabic = (user.get("languageCode") ?? "ar") === "ar";
      const gymName = (await doc.ref.parent.parent!.get()).get("name") ?? "GymMate";
      const days = Math.max(1, Math.ceil((endKey - now.getTime()) / (24 * 60 * 60 * 1000)));

      if (fids.length > 0) {
        const res = await getMessaging().sendEachForMulticast({
          fids,
          notification: arabic
            ? { title: gymName, body: `اشتراكك هينتهي بعد ${days} يوم. جدد دلوقتي عشان متقطعش تمرينك 💪` }
            : { title: gymName, body: `Your membership ends in ${days} day(s). Renew now to keep training 💪` },
        });
        sent += res.successCount;
        // Drop installations that no longer exist.
        const dead = fids.filter((_, i) => {
          const code = res.responses[i].error?.code;
          return code === "messaging/registration-token-not-registered" || code === "messaging/invalid-argument";
        });
        if (dead.length) await user.ref.update({ fcmFids: FieldValue.arrayRemove(...dead) });
      }
      await doc.ref.update({ reminderSentFor: endKey });
    }
    logger.info("Renewal reminders", { candidates: snap.size, sent });
  },
);

// ---------------------------------------------------------------------------
// Coach app: payments (Paymob), subscriptions, chat, reviews
// ---------------------------------------------------------------------------

const PAYMOB_SECRET_KEY = defineSecret("PAYMOB_SECRET_KEY");
const PAYMOB_PUBLIC_KEY = defineSecret("PAYMOB_PUBLIC_KEY");
const PAYMOB_HMAC_SECRET = defineSecret("PAYMOB_HMAC_SECRET");
/** Comma-separated Paymob integration IDs to offer (e.g. card, wallet). */
const PAYMOB_INTEGRATION_IDS = defineString("PAYMOB_INTEGRATION_IDS");
const PAYMOB_API_BASE = defineString("PAYMOB_API_BASE", { default: "https://accept.paymob.com" });
const PAYMOB_CHECKOUT_BASE = defineString("PAYMOB_CHECKOUT_BASE", { default: "https://eg.checkout.paymob.com/" });
/** Public URL of the paymobWebhook function (shown after first deploy). */
const PAYMOB_WEBHOOK_URL = defineString("PAYMOB_WEBHOOK_URL");
/** Platform commission (must match platformCommissionPct in the app). */
const COMMISSION_RATE = 0.15;

const DURATION_DAYS: Record<string, number> = { monthly: 30, quarterly: 90, session: 7 };

/**
 * Starts a coach package purchase: creates a pending subscription and a
 * Paymob payment intention, and returns the hosted checkout URL.
 * The subscription is activated only by the verified webhook.
 */
export const createCoachCheckout = onCall(
  { region: REGION, secrets: [PAYMOB_SECRET_KEY, PAYMOB_PUBLIC_KEY], enforceAppCheck: true },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError("unauthenticated", "Sign in first.");
    const coachId = String(request.data?.coachId ?? "");
    const packageId = String(request.data?.packageId ?? "");
    if (!coachId || !packageId || coachId.includes("/") || packageId.includes("/")) {
      throw new HttpsError("invalid-argument", "Missing coach or package.");
    }
    if (coachId === uid) throw new HttpsError("failed-precondition", "You can't subscribe to yourself.");

    const coachRef = db.collection("coaches").doc(coachId);
    const [coach, pkg, client, authUser] = await Promise.all([
      coachRef.get(),
      coachRef.collection("packages").doc(packageId).get(),
      db.collection("users").doc(uid).get(),
      getAuth().getUser(uid),
    ]);
    if (!coach.exists || !coach.get("published")) throw new HttpsError("not-found", "Coach not found.");
    if (!pkg.exists || pkg.get("active") === false) throw new HttpsError("not-found", "Package not available.");

    const price = Number(pkg.get("price"));
    if (!Number.isFinite(price) || price < 10) throw new HttpsError("failed-precondition", "Invalid price.");
    const { commission, coachEarnings } = splitCommission(price, COMMISSION_RATE);
    const clientName: string = client.get("name") ?? "";

    const subRef = db.collection("subscriptions").doc();
    await subRef.set({
      coachId,
      coachName: coach.get("displayName") ?? "",
      clientUid: uid,
      clientName,
      packageId,
      packageName: pkg.get("name") ?? "",
      packageType: pkg.get("type") ?? "monthly",
      price,
      commission,
      coachEarnings,
      status: "pending",
      createdAt: FieldValue.serverTimestamp(),
    });

    const [firstName, ...rest] = clientName.split(" ");
    const body = buildIntentionBody({
      amountEgp: price,
      integrationIds: PAYMOB_INTEGRATION_IDS.value().split(",").map((x) => Number(x.trim())).filter(Boolean),
      itemName: String(pkg.get("name") ?? "Coaching"),
      subscriptionId: subRef.id,
      customer: { firstName, lastName: rest.join(" "), email: authUser.email ?? "", phone: authUser.phoneNumber ?? "" },
      notificationUrl: PAYMOB_WEBHOOK_URL.value(),
    });

    const res = await fetch(`${PAYMOB_API_BASE.value()}/v1/intention/`, {
      method: "POST",
      headers: { Authorization: `Token ${PAYMOB_SECRET_KEY.value()}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    if (!res.ok) {
      logger.error("Paymob intention failed", { status: res.status, body: await res.text() });
      await subRef.update({ status: "cancelled" });
      throw new HttpsError("unavailable", "Payment provider error.");
    }
    const intention = (await res.json()) as { id?: string; client_secret?: string };
    if (!intention.client_secret) throw new HttpsError("unavailable", "Payment provider error.");
    await subRef.update({ paymobIntentionId: intention.id ?? null });

    const url = new URL(PAYMOB_CHECKOUT_BASE.value());
    url.searchParams.set("publicKey", PAYMOB_PUBLIC_KEY.value());
    url.searchParams.set("clientSecret", intention.client_secret);
    return { subscriptionId: subRef.id, checkoutUrl: url.toString() };
  },
);

/**
 * Paymob "transaction processed" webhook. Verifies the HMAC, then activates
 * the subscription, grants the coach access to the client's progress, and
 * opens their chat. Idempotent: repeated callbacks are ignored.
 */
export const paymobWebhook = onRequest({ region: REGION, secrets: [PAYMOB_HMAC_SECRET] }, async (req, res) => {
  if (req.method !== "POST") {
    res.status(405).send("Method not allowed");
    return;
  }
  const obj = req.body?.obj;
  const hmac = (req.query.hmac as string | undefined) ?? req.body?.hmac;
  if (req.body?.type !== "TRANSACTION" || !obj || !verifyTransactionHmac(obj, hmac, PAYMOB_HMAC_SECRET.value())) {
    logger.warn("Rejected Paymob callback", { type: req.body?.type });
    res.status(401).send("Invalid signature");
    return;
  }

  const subId = subscriptionIdFromTransaction(obj);
  if (!subId) {
    res.status(200).send("No reference");
    return;
  }
  const subRef = db.collection("subscriptions").doc(subId);

  await db.runTransaction(async (tx) => {
    const sub = await tx.get(subRef);
    if (!sub.exists) return;
    const data = sub.data()!;
    const clientRef = db.collection("users").doc(data.clientUid);
    const client = await tx.get(clientRef);
    const alreadyClient = ((client.get("activeCoaches") as string[] | undefined) ?? []).includes(data.coachId);
    tx.set(subRef.collection("transactions").doc(String(obj.id)), {
      success: obj.success === true,
      pending: obj.pending === true,
      amountCents: obj.amount_cents,
      receivedAt: FieldValue.serverTimestamp(),
    });
    if (data.status !== "pending") return; // already processed
    if (obj.success !== true || obj.pending === true) {
      if (obj.success === false && obj.pending === false) tx.update(subRef, { status: "cancelled" });
      return;
    }
    if (Math.round(Number(data.price) * 100) !== Number(obj.amount_cents)) {
      logger.error("Amount mismatch", { subId, expected: data.price, got: obj.amount_cents });
      return;
    }

    const now = new Date();
    const days = DURATION_DAYS[data.packageType] ?? 30;
    tx.update(subRef, {
      status: "active",
      paidAt: FieldValue.serverTimestamp(),
      startDate: Timestamp.fromDate(now),
      endDate: Timestamp.fromDate(new Date(now.getTime() + days * 86_400_000)),
      paymobTransactionId: String(obj.id),
    });
    tx.set(
      clientRef,
      { activeCoaches: FieldValue.arrayUnion(data.coachId), coachHistory: FieldValue.arrayUnion(data.coachId) },
      { merge: true },
    );
    tx.set(
      db.collection("chats").doc(`${data.coachId}_${data.clientUid}`),
      { participants: [data.coachId, data.clientUid], coachId: data.coachId, clientUid: data.clientUid, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    if (!alreadyClient) {
      tx.set(db.collection("coaches").doc(data.coachId), { activeClients: FieldValue.increment(1) }, { merge: true });
    }
  });
  res.status(200).send("OK");
});

/** Keeps a coach's rating average in sync with their reviews. */
export const onCoachReviewWritten = onDocumentWritten(
  { region: REGION, document: "coaches/{coachId}/reviews/{clientUid}" },
  async (event) => {
    const coachRef = db.collection("coaches").doc(event.params.coachId);
    const reviews = await coachRef.collection("reviews").get();
    const ratings = reviews.docs.map((d) => Number(d.get("rating"))).filter((r) => r >= 1 && r <= 5);
    const avg = ratings.length ? ratings.reduce((a, b) => a + b, 0) / ratings.length : 0;
    await coachRef.set({ ratingAvg: Math.round(avg * 10) / 10, ratingCount: ratings.length }, { merge: true });
  },
);

/** Daily: expires finished coach subscriptions and revokes the coach's access. */
export const expireCoachSubscriptions = onSchedule(
  { region: REGION, schedule: "30 0 * * *", timeZone: "Africa/Cairo" },
  async () => {
    const snap = await db
      .collection("subscriptions")
      .where("status", "==", "active")
      .where("endDate", "<=", Timestamp.now())
      .get();
    for (const doc of snap.docs) {
      const { coachId, clientUid } = doc.data();
      const stillActive = await db
        .collection("subscriptions")
        .where("coachId", "==", coachId)
        .where("clientUid", "==", clientUid)
        .where("status", "==", "active")
        .where("endDate", ">", Timestamp.now())
        .limit(1)
        .get();
      const batch = db.batch();
      batch.update(doc.ref, { status: "expired" });
      if (stillActive.empty) {
        batch.set(db.collection("users").doc(clientUid), { activeCoaches: FieldValue.arrayRemove(coachId) }, { merge: true });
        batch.set(db.collection("coaches").doc(coachId), { activeClients: FieldValue.increment(-1) }, { merge: true });
      }
      await batch.commit();
    }
    logger.info("Expired coach subscriptions", { count: snap.size });
  },
);
