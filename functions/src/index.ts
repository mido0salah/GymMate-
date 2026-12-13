import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore, Timestamp } from "firebase-admin/firestore";
import * as functionsV1 from "firebase-functions/v1";
import { HttpsError, onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { getMessaging } from "firebase-admin/messaging";
import { defineSecret } from "firebase-functions/params";
import { logger } from "firebase-functions";
import { z } from "zod";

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

/** Same formula as the app's NutritionCalculator, so numbers match on screen. */
export function macroTargets(p: Profile) {
  const base = 10 * p.weightKg + 6.25 * p.heightCm - 5 * p.age;
  const bmr = p.sex === "male" ? base + 5 : base - 161;
  const tdee = bmr * ACTIVITY[p.activity];
  const calories = p.goal === "cut" ? tdee * 0.8 : p.goal === "bulk" ? tdee * 1.1 : tdee;
  const protein = p.weightKg * (p.goal === "cut" ? 2.2 : p.goal === "bulk" ? 1.8 : 2.0);
  const fat = (calories * 0.25) / 9;
  const carbs = Math.max(0, (calories - protein * 4 - fat * 9) / 4);
  return {
    calories: Math.round(calories),
    proteinG: Math.round(protein),
    carbsG: Math.round(carbs),
    fatG: Math.round(fat),
  };
}

/**
 * Generates a one-day meal plan that hits the user's macro targets and stores
 * it under users/{uid}/mealPlans. The API key never reaches the app.
 */
export const generateMealPlan = onCall(
  { region: REGION, secrets: [ANTHROPIC_API_KEY], timeoutSeconds: 120, enforceAppCheck: false },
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
    await db.recursiveDelete(db.collection("users").doc(user.uid));
    logger.info("Deleted user data", { uid: user.uid });
  });

// ---------------------------------------------------------------------------
// Gym app
// ---------------------------------------------------------------------------

/**
 * Links a gym membership to the signed-in trainee using the join code the gym
 * gave them (`<gymId>.<memberId>.<token>`). After this the trainee sees their
 * entry QR in the app and receives renewal reminders.
 */
export const claimMembership = onCall({ region: REGION }, async (request) => {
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
