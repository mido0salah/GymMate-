/** Personal-record detection from logged sets. Pure, unit tested. */

export type PrKind = "estimated_1rm" | "max_weight" | "max_reps" | "max_volume";

export interface LoggedSet {
  exerciseId: string;
  reps: number | null;
  weightKg: number | null;
  isWarmup: boolean;
}

export interface PrCandidate {
  exerciseId: string;
  kind: PrKind;
  value: number;
}

/** Epley estimate; only trusted up to 12 reps. */
export function estimateOneRepMax(weightKg: number, reps: number): number | null {
  if (weightKg <= 0 || reps < 1 || reps > 12) return null;
  return reps === 1 ? weightKg : weightKg * (1 + reps / 30);
}

const round = (n: number) => Math.round(n * 100) / 100;

/** Best value of each record kind per exercise in one session. */
export function sessionBests(sets: LoggedSet[]): PrCandidate[] {
  const best = new Map<string, number>();
  const bump = (exerciseId: string, kind: PrKind, v: number | null) => {
    if (v === null || !(v > 0)) return;
    const k = `${exerciseId}|${kind}`;
    if (v > (best.get(k) ?? 0)) best.set(k, v);
  };
  const volume = new Map<string, number>();
  for (const s of sets) {
    if (s.isWarmup || !s.reps) continue;
    const w = s.weightKg ?? 0;
    if (w > 0) {
      bump(s.exerciseId, "max_weight", w);
      bump(s.exerciseId, "estimated_1rm", estimateOneRepMax(w, s.reps));
      volume.set(s.exerciseId, (volume.get(s.exerciseId) ?? 0) + w * s.reps);
    } else {
      bump(s.exerciseId, "max_reps", s.reps); // bodyweight
    }
  }
  for (const [exerciseId, v] of volume) bump(exerciseId, "max_volume", v);
  return [...best].map(([k, value]) => {
    const [exerciseId, kind] = k.split("|") as [string, PrKind];
    return { exerciseId, kind, value: round(value) };
  });
}

export interface NewRecord extends PrCandidate {
  /** Previous best, or null when this is the first time (a baseline, not worth celebrating). */
  previous: number | null;
}

/** Session bests that beat the previous records. */
export function newRecords(sets: LoggedSet[], previous: Map<string, number>): NewRecord[] {
  return sessionBests(sets)
    .map((c) => ({ ...c, previous: previous.get(`${c.exerciseId}|${c.kind}`) ?? null }))
    .filter((c) => c.previous === null || c.value > c.previous);
}
