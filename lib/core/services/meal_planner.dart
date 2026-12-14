import 'dart:math';

import 'food_database.dart';
import 'nutrition_calculator.dart';

enum MealType { breakfast, lunch, snack, dinner }

class MealItem {
  const MealItem(this.food, this.grams);
  final Food food;
  final double grams;

  double get kcal => food.kcal * grams / 100;
  double get protein => food.protein * grams / 100;
  double get carbs => food.carbs * grams / 100;
  double get fat => food.fat * grams / 100;
}

class Meal {
  const Meal(this.type, this.items);
  final MealType type;
  final List<MealItem> items;

  double get kcal => items.fold(0, (a, i) => a + i.kcal);
  double get protein => items.fold(0, (a, i) => a + i.protein);
  double get carbs => items.fold(0, (a, i) => a + i.carbs);
  double get fat => items.fold(0, (a, i) => a + i.fat);
}

class DayPlan {
  const DayPlan(this.meals);
  final List<Meal> meals;

  double get kcal => meals.fold(0, (a, m) => a + m.kcal);
  double get protein => meals.fold(0, (a, m) => a + m.protein);
  double get carbs => meals.fold(0, (a, m) => a + m.carbs);
  double get fat => meals.fold(0, (a, m) => a + m.fat);
}

/// Offline weekly meal planner, ported from the GymMate diet-plan notebook
/// and improved:
///
/// - Same meal structure (breakfast 25%, lunch 35%, snack 15%, dinner 25%)
///   and food categories per meal.
/// - Same scoring idea (macro fit + variety penalty + a little randomness),
///   but foods are matched against what the meal still *needs* (the remaining
///   protein/carb/fat gap), not just the overall ratio, so totals land closer
///   to target.
/// - Realistic portions per food (e.g. nuts 15–40 g), rounded to kitchen steps.
/// - A final pass rescales portions so each day hits its calorie target.
/// - Deterministic for a given [seed], so the plan is stable for the week.
class MealPlanner {
  MealPlanner({required this.targets, required int seed, List<Food>? foodList})
      : _rng = Random(seed),
        _foods = foodList ?? foods;

  final MacroTargets targets;
  final Random _rng;
  final List<Food> _foods;
  final Map<String, int> _usedThisWeek = {};

  static const mealShare = {
    MealType.breakfast: 0.25,
    MealType.lunch: 0.35,
    MealType.snack: 0.15,
    MealType.dinner: 0.25,
  };

  static const mealCategories = {
    MealType.breakfast: {FoodCategory.eggsDairy, FoodCategory.grains, FoodCategory.fruits, FoodCategory.legumes},
    MealType.lunch: {FoodCategory.leanMeat, FoodCategory.fish, FoodCategory.vegetables, FoodCategory.grains},
    MealType.snack: {FoodCategory.nutsSeeds, FoodCategory.fruits, FoodCategory.eggsDairy, FoodCategory.snacks},
    MealType.dinner: {FoodCategory.leanMeat, FoodCategory.fish, FoodCategory.vegetables, FoodCategory.legumes},
  };

  /// Target number of foods per meal.
  static const _slots = {MealType.breakfast: 3, MealType.lunch: 4, MealType.snack: 2, MealType.dinner: 3};

  /// Foods that only make sense at some meals (everything else follows its
  /// category). Keeps oats at breakfast and rice/pasta at lunch or dinner.
  static const _onlyAt = {
    'oats': {MealType.breakfast, MealType.snack},
    'milk': {MealType.breakfast, MealType.snack},
    'greek_yogurt': {MealType.breakfast, MealType.snack},
    'pasta': {MealType.lunch, MealType.dinner},
    'white_rice': {MealType.lunch, MealType.dinner},
    'brown_rice': {MealType.lunch, MealType.dinner},
    'potato': {MealType.lunch, MealType.dinner},
    'sweet_potato': {MealType.lunch, MealType.dinner, MealType.snack},
    'beef_liver': {MealType.lunch, MealType.dinner},
  };

  bool _fits(Food f, MealType t, Set<FoodCategory> cats) {
    final only = _onlyAt[f.id];
    if (only != null) return only.contains(t);
    return cats.contains(f.category);
  }

  List<DayPlan> week() => [for (var d = 0; d < 7; d++) day()];

  DayPlan day() {
    final usedToday = <String>{};
    final meals = [
      for (final t in MealType.values) _meal(t, targets.calories * mealShare[t]!, usedToday),
    ];
    return _optimizePortions(DayPlan(meals));
  }

  /// Fits portion sizes so the day matches calories, protein, carbs and fat
  /// as closely as possible, within each food's realistic portion range.
  /// Coordinate descent on a weighted least-squares error (each step solves
  /// one portion exactly with the others fixed), then rounds to kitchen steps.
  DayPlan _optimizePortions(DayPlan d) {
    final items = [for (final m in d.meals) ...m.items];
    final g = [for (final it in items) it.grams];
    // Per-gram contributions: kcal, protein, carbs, fat.
    final a = [
      for (final it in items) [it.food.kcal / 100, it.food.protein / 100, it.food.carbs / 100, it.food.fat / 100],
    ];
    final t = [targets.calories.toDouble(), targets.proteinG.toDouble(), targets.carbsG.toDouble(), targets.fatG.toDouble()];
    const w = [3.0, 1.5, 1.0, 1.0]; // calories matter most, then protein

    for (var sweep = 0; sweep < 40; sweep++) {
      for (var i = 0; i < g.length; i++) {
        var num = 0.0, den = 0.0;
        for (var k = 0; k < 4; k++) {
          var others = 0.0;
          for (var j = 0; j < g.length; j++) {
            if (j != i) others += a[j][k] * g[j];
          }
          final inv = w[k] / (t[k] * t[k]);
          num += inv * a[i][k] * (others - t[k]);
          den += inv * a[i][k] * a[i][k];
        }
        if (den == 0) continue;
        final f = items[i].food;
        g[i] = (-num / den).clamp(f.minG, f.maxG).toDouble();
      }
    }

    var idx = 0;
    return DayPlan([
      for (final m in d.meals)
        Meal(m.type, [for (final it in m.items) MealItem(it.food, _round(it.food, g[idx++]))]),
    ]);
  }

  Meal _meal(MealType type, double kcalTarget, Set<String> usedToday) {
    final cats = mealCategories[type]!;
    final need = {
      'p': kcalTarget * targets.proteinPct / 4,
      'c': kcalTarget * targets.carbsPct / 4,
      'f': kcalTarget * targets.fatPct / 9,
    };
    final items = <MealItem>[];
    final usedCats = <FoodCategory>{};
    var slots = _slots[type]!;
    var extra = 2; // allow up to two more foods for big targets

    while (true) {
      final kcal = items.fold<double>(0, (a, i) => a + i.kcal);
      final remaining = kcalTarget - kcal;
      if (remaining < kcalTarget * 0.1) break;
      if (slots == 0) {
        if (extra == 0) break;
        extra--;
        slots = 1;
      }

      final candidates = _foods
          .where((f) => _fits(f, type, cats) && !usedToday.contains(f.id))
          .where((f) => f.kcal * f.minG / 100 <= remaining * 1.1)
          .toList();
      if (candidates.isEmpty) break;

      // Remaining macro gap, as shares of calories still needed.
      final gp = 4 * max(0.0, need['p']! - items.fold<double>(0, (a, i) => a + i.protein));
      final gc = 4 * max(0.0, need['c']! - items.fold<double>(0, (a, i) => a + i.carbs));
      final gf = 9 * max(0.0, need['f']! - items.fold<double>(0, (a, i) => a + i.fat));
      final gt = gp + gc + gf;
      final (rp, rc, rf) = gt == 0 ? (targets.proteinPct, targets.carbsPct, targets.fatPct) : (gp / gt, gc / gt, gf / gt);

      Food? best;
      var bestScore = double.infinity;
      for (final f in candidates) {
        final score = 1.5 * (f.proteinRatio - rp).abs() + (f.carbsRatio - rc).abs() + (f.fatRatio - rf).abs() +
            0.25 * (_usedThisWeek[f.id] ?? 0) +
            (usedCats.contains(f.category) ? 0.8 : 0) + // prefer a varied plate
            0.2 * _rng.nextDouble();
        if (score < bestScore) {
          bestScore = score;
          best = f;
        }
      }
      final f = best!;
      final grams = _portion(f, remaining / slots);
      items.add(MealItem(f, grams));
      usedToday.add(f.id);
      usedCats.add(f.category);
      _usedThisWeek[f.id] = (_usedThisWeek[f.id] ?? 0) + 1;
      slots--;
    }
    // Cooking fat for hot meals; the optimizer picks 5–25 g.
    if (type == MealType.lunch || type == MealType.dinner) {
      final oil = _foods.where((f) => f.category == FoodCategory.fats).firstOrNull;
      if (oil != null) items.add(MealItem(oil, oil.minG));
    }
    return Meal(type, items);
  }

  double _portion(Food f, double kcal) {
    if (f.kcal == 0) return f.minG;
    final g = kcal / f.kcal * 100;
    return _round(f, g.clamp(f.minG, f.maxG).toDouble());
  }

  double _round(Food f, double g) => max(f.minG, min(f.maxG, (g / f.step).round() * f.step));
}
