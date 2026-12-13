import '../models/user_profile.dart';

class MacroTargets {
  const MacroTargets({
    required this.bmr,
    required this.tdee,
    required this.calories,
    required this.proteinG,
    required this.carbsG,
    required this.fatG,
  });

  final int bmr;
  final int tdee;
  final int calories;
  final int proteinG;
  final int carbsG;
  final int fatG;
}

/// Calorie and macro targets using the Mifflin-St Jeor equation.
///
/// Cut: -20% of TDEE, bulk: +10%, tone: maintenance. Protein is set per kg of
/// bodyweight (higher while cutting to protect muscle), fat at 25% of calories,
/// and carbs fill the rest.
class NutritionCalculator {
  static MacroTargets calculate(UserProfile p) {
    final base = 10 * p.weightKg + 6.25 * p.heightCm - 5 * p.age;
    final bmr = p.sex == Sex.male ? base + 5 : base - 161;
    final tdee = bmr * p.activity.factor;

    final calories = switch (p.goal) {
      Goal.cut => tdee * 0.8,
      Goal.bulk => tdee * 1.1,
      Goal.tone => tdee,
    };

    final proteinPerKg = switch (p.goal) {
      Goal.cut => 2.2,
      Goal.bulk => 1.8,
      Goal.tone => 2.0,
    };
    final protein = p.weightKg * proteinPerKg;
    final fat = calories * 0.25 / 9;
    final carbs = ((calories - protein * 4 - fat * 9) / 4).clamp(0, double.infinity);

    return MacroTargets(
      bmr: bmr.round(),
      tdee: tdee.round(),
      calories: calories.round(),
      proteinG: protein.round(),
      carbsG: carbs.round(),
      fatG: fat.round(),
    );
  }
}
