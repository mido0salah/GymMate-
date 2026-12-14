import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/user_profile.dart';
import 'package:gymmate/core/models/workout_session.dart';
import 'package:gymmate/core/services/nutrition_calculator.dart';
import 'package:gymmate/features/progress/progress_screen.dart';

UserProfile profile(Goal goal) => UserProfile(
      uid: 'u',
      name: 'Test',
      sex: Sex.male,
      age: 30,
      heightCm: 180,
      weightKg: 80,
      goal: goal,
      level: Level.beginner,
      activity: ActivityLevel.moderate,
    );

void main() {
  test('Mifflin-St Jeor BMR and TDEE', () {
    final t = NutritionCalculator.calculate(profile(Goal.tone));
    // 10*80 + 6.25*180 - 5*30 + 5 = 1780
    expect(t.bmr, 1780);
    expect(t.tdee, (1780 * 1.55).round());
    expect(t.calories, t.tdee);
  });

  test('cut is TDEE - 500, bulk TDEE + 500 (notebook)', () {
    final tone = NutritionCalculator.calculate(profile(Goal.tone));
    final cut = NutritionCalculator.calculate(profile(Goal.cut));
    final bulk = NutritionCalculator.calculate(profile(Goal.bulk));
    expect(cut.calories, (1780 * 1.55 - 500).round());
    expect(bulk.calories, (1780 * 1.55 + 500).round());
    expect(tone.calories, (1780 * 1.55).round());
  });

  test('macro splits follow the goal: 40/30/30, 30/50/20, 30/40/30', () {
    final cut = NutritionCalculator.calculate(profile(Goal.cut));
    expect(cut.proteinG, (cut.calories * 0.40 / 4).round());
    expect(cut.carbsG, (cut.calories * 0.30 / 4).round());
    expect(cut.fatG, (cut.calories * 0.30 / 9).round());
    final bulk = NutritionCalculator.calculate(profile(Goal.bulk));
    expect(bulk.carbsG, (bulk.calories * 0.50 / 4).round());
    expect(bulk.fatG, (bulk.calories * 0.20 / 9).round());
  });

  test('macros add up to the calorie target', () {
    for (final g in Goal.values) {
      final t = NutritionCalculator.calculate(profile(g));
      final kcal = t.proteinG * 4 + t.carbsG * 4 + t.fatG * 9;
      expect((kcal - t.calories).abs(), lessThan(15));
    }
  });

  test('never goes below a safe minimum', () {
    final small = UserProfile(
      uid: 'u', name: 'S', sex: Sex.female, age: 60, heightCm: 150, weightKg: 45,
      goal: Goal.cut, level: Level.beginner, activity: ActivityLevel.sedentary,
    );
    expect(NutritionCalculator.calculate(small).calories, greaterThanOrEqualTo(1200));
  });

  test('weekly volume buckets sessions by Monday', () {
    final now = DateTime(2026, 12, 13); // Sunday
    final sessions = [
      WorkoutSession(
        date: DateTime(2026, 12, 8),
        dayName: 'A',
        durationSec: 0,
        sets: const [ExerciseSet(exerciseId: 'squat', reps: 10, weightKg: 100)],
      ),
      WorkoutSession(
        date: DateTime(2026, 12, 1),
        dayName: 'B',
        durationSec: 0,
        sets: const [ExerciseSet(exerciseId: 'squat', reps: 5, weightKg: 100)],
      ),
    ];
    final w = weeklyVolume(sessions, weeks: 3, now: now);
    expect(w.map((e) => e.$2).toList(), [0, 500, 1000]);
    expect(w.last.$1, DateTime(2026, 12, 7));
  });
}
