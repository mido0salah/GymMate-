import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/user_profile.dart';
import 'package:gymmate/core/services/food_database.dart';
import 'package:gymmate/core/services/meal_planner.dart';
import 'package:gymmate/core/services/nutrition_calculator.dart';

UserProfile profile(Goal g, {Sex sex = Sex.male, double weight = 80}) => UserProfile(
      uid: 'u', name: 'T', sex: sex, age: 30, heightCm: 180, weightKg: weight,
      goal: g, level: Level.beginner, activity: ActivityLevel.moderate,
    );

void main() {
  test('food values are per 100 g and plausible', () {
    for (final f in foods) {
      expect(f.protein + f.carbs + f.fat, lessThanOrEqualTo(100), reason: f.id);
      expect(f.kcal, inInclusiveRange(10, 900), reason: f.id);
      expect(f.minG, lessThanOrEqualTo(f.maxG), reason: f.id);
    }
    final oats = foods.firstWhere((f) => f.id == 'oats');
    expect(oats.carbs, greaterThan(60)); // the notebook had 27 g, which is cooked/serving
  });

  test('weekly plans hit calories and macros across many profiles', () {
    var days = 0, closeDays = 0;
    for (final g in Goal.values) {
      for (final seed in List.generate(10, (i) => i)) {
        for (final (sex, w) in [(Sex.male, 80.0), (Sex.female, 60.0), (Sex.male, 110.0)]) {
          final t = NutritionCalculator.calculate(profile(g, sex: sex, weight: w));
          final week = MealPlanner(targets: t, seed: seed).week();
          expect(week.length, 7);
          for (final day in week) {
            days++;
            expect(day.meals.length, 4);
            final k = day.kcal / t.calories, p = day.protein / t.proteinG;
            final c = day.carbs / t.carbsG, f = day.fat / t.fatG;
            final why = '$g seed $seed $sex $w: kcal $k p $p c $c f $f';
            // Every day: calories within 10%, each macro within 25%.
            expect(k, inInclusiveRange(0.9, 1.1), reason: why);
            for (final r in [p, c, f]) {
              expect(r, inInclusiveRange(0.75, 1.25), reason: why);
            }
            if ([p, c, f].every((r) => (r - 1).abs() <= 0.15)) closeDays++;
          }
        }
      }
    }
    // Most days land within 15% on every macro.
    expect(closeDays / days, greaterThan(0.85), reason: '$closeDays / $days');
  });

  test('no food repeats within a day, and the week is varied', () {
    final t = NutritionCalculator.calculate(profile(Goal.tone));
    final week = MealPlanner(targets: t, seed: 1).week();
    final distinct = <String>{};
    for (final day in week) {
      final ids = day.meals.expand((m) => m.items).map((i) => i.food.id).where((id) => id != 'olive_oil').toList();
      expect(ids.toSet().length, ids.length);
      distinct.addAll(ids);
    }
    expect(distinct.length, greaterThan(20));
  });

  test('portions stay realistic', () {
    final t = NutritionCalculator.calculate(profile(Goal.bulk, weight: 100));
    for (final day in MealPlanner(targets: t, seed: 3).week()) {
      for (final it in day.meals.expand((m) => m.items)) {
        expect(it.grams, inInclusiveRange(it.food.minG, it.food.maxG), reason: it.food.id);
      }
    }
  });

  test('same seed gives the same plan', () {
    final t = NutritionCalculator.calculate(profile(Goal.cut));
    String sig(List<DayPlan> w) => w.map((d) => d.meals.expand((m) => m.items).map((i) => '${i.food.id}:${i.grams}').join(',')).join('|');
    expect(sig(MealPlanner(targets: t, seed: 7).week()), sig(MealPlanner(targets: t, seed: 7).week()));
    expect(sig(MealPlanner(targets: t, seed: 7).week()), isNot(sig(MealPlanner(targets: t, seed: 8).week())));
  });
}
