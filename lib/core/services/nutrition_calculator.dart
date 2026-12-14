import '../models/user_profile.dart';

class MacroTargets {
  const MacroTargets({
    required this.bmr,
    required this.tdee,
    required this.calories,
    required this.proteinG,
    required this.carbsG,
    required this.fatG,
    required this.proteinPct,
    required this.carbsPct,
    required this.fatPct,
  });

  final int bmr;
  final int tdee;
  final int calories;
  final int proteinG;
  final int carbsG;
  final int fatG;
  final double proteinPct;
  final double carbsPct;
  final double fatPct;
}

/// Calorie and macro targets, following the GymMate diet-plan notebook:
///
/// - BMR: Mifflin-St Jeor.
/// - TDEE: BMR × activity multiplier.
/// - Target: cut = TDEE − 500 kcal, bulk = TDEE + 500 kcal, tone = TDEE.
/// - Macro split (protein/carbs/fat): cut 40/30/30, bulk 30/50/20, tone 30/40/30.
///
/// For safety the target never drops below a minimum intake
/// (1500 kcal men, 1200 kcal women) or below BMR.
class NutritionCalculator {
  static const deficitKcal = 500;
  static const surplusKcal = 500;

  static ({double protein, double carbs, double fat}) split(Goal g) => switch (g) {
        Goal.cut => (protein: 0.40, carbs: 0.30, fat: 0.30),
        Goal.bulk => (protein: 0.30, carbs: 0.50, fat: 0.20),
        Goal.tone => (protein: 0.30, carbs: 0.40, fat: 0.30),
      };

  static MacroTargets calculate(UserProfile p) {
    final base = 10 * p.weightKg + 6.25 * p.heightCm - 5 * p.age;
    final bmr = p.sex == Sex.male ? base + 5 : base - 161;
    final tdee = bmr * p.activity.factor;

    var calories = switch (p.goal) {
      Goal.cut => tdee - deficitKcal,
      Goal.bulk => tdee + surplusKcal,
      Goal.tone => tdee,
    };
    final floor = p.sex == Sex.male ? 1500.0 : 1200.0;
    if (calories < floor) calories = floor;
    if (calories < bmr) calories = bmr;

    final m = split(p.goal);
    return MacroTargets(
      bmr: bmr.round(),
      tdee: tdee.round(),
      calories: calories.round(),
      proteinG: (calories * m.protein / 4).round(),
      carbsG: (calories * m.carbs / 4).round(),
      fatG: (calories * m.fat / 9).round(),
      proteinPct: m.protein,
      carbsPct: m.carbs,
      fatPct: m.fat,
    );
  }
}
