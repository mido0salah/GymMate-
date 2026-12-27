// Coach matching (spec section 10). Rule-based and explainable: every point a
// coach gets comes with a reason the member can read, so the ranking can be
// checked and never depends on who paid. Sponsored listings are kept apart.

export type Goal = "lose_fat" | "build_muscle" | "tone" | "maintain";
export type Experience = "beginner" | "intermediate" | "advanced";

export const GOAL_SPECIALTIES: Record<Goal, string[]> = {
  lose_fat: ["fat_loss", "nutrition"],
  build_muscle: ["muscle_gain", "bodybuilding", "strength"],
  tone: ["fat_loss", "women", "calisthenics"],
  maintain: ["endurance", "calisthenics", "strength"],
};

export interface MatchMember {
  goal: Goal | null;
  experience: Experience | null;
  sex: "male" | "female" | null;
  language: "ar" | "en";
  city: string | null;
}

export interface MatchCoach {
  specialties: string[];
  languages: string[];
  modes: string[];
  city: string;
  verified: boolean;
  ratingAvg: number;
  ratingCount: number;
  yearsExperience: number;
  fromPrice: number | null;
}

export type Reason =
  | { code: "goal"; specialty: string }
  | { code: "beginners" }
  | { code: "advanced" }
  | { code: "women" }
  | { code: "language"; language: string }
  | { code: "city"; city: string }
  | { code: "verified" }
  | { code: "rating"; value: number; count: number }
  | { code: "experience"; years: number }
  | { code: "budget"; price: number };

export const MIN_RATINGS = 3;

export function scoreCoach(m: MatchMember, c: MatchCoach, o: { mode?: "online" | "in_gym" | undefined; maxPrice?: number | undefined } = {}): { score: number; reasons: Reason[] } {
  const reasons: Reason[] = [];
  let score = 0;
  if (m.goal) {
    const hits = GOAL_SPECIALTIES[m.goal].filter((s) => c.specialties.includes(s));
    if (hits.length) {
      score += 35 + Math.min(hits.length - 1, 2) * 5;
      reasons.push({ code: "goal", specialty: hits[0]! });
    }
  }
  if (m.experience === "beginner" && c.specialties.includes("beginners")) { score += 10; reasons.push({ code: "beginners" }); }
  if (m.experience === "advanced" && (c.specialties.includes("powerlifting") || c.specialties.includes("strength")) && c.yearsExperience >= 5) { score += 6; reasons.push({ code: "advanced" }); }
  if (m.sex === "female" && c.specialties.includes("women")) { score += 8; reasons.push({ code: "women" }); }
  if (c.languages.includes(m.language)) { score += 10; reasons.push({ code: "language", language: m.language }); }
  const inGym = o.mode === "in_gym" || (!o.mode && !c.modes.includes("online"));
  if (inGym && m.city && c.city && c.city.trim().toLowerCase() === m.city.trim().toLowerCase()) { score += 10; reasons.push({ code: "city", city: c.city }); }
  if (c.verified) { score += 8; reasons.push({ code: "verified" }); }
  if (c.ratingCount >= MIN_RATINGS) {
    score += Math.round(c.ratingAvg * 2);
    if (c.ratingAvg >= 4) reasons.push({ code: "rating", value: Math.round(c.ratingAvg * 10) / 10, count: c.ratingCount });
  }
  if (c.yearsExperience > 0) {
    score += Math.min(c.yearsExperience, 10) / 2;
    if (c.yearsExperience >= 3) reasons.push({ code: "experience", years: c.yearsExperience });
  }
  if (o.maxPrice !== undefined && c.fromPrice !== null && c.fromPrice <= o.maxPrice) reasons.push({ code: "budget", price: c.fromPrice });
  return { score: Math.min(100, Math.round(score)), reasons };
}
