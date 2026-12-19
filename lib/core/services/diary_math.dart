import 'food_database.dart';

/// Calories and macros of [grams] of a food from the list (values are per 100 g).
({double calories, double protein, double carbs, double fat}) portionOf(Food f, double grams) {
  double r(double v) => (v * grams / 100 * 10).roundToDouble() / 10;
  return (calories: r(f.kcal), protein: r(f.protein), carbs: r(f.carbs), fat: r(f.fat));
}

/// Daily water goal: about 35 ml per kg, between 1.5 and 4 litres, rounded to a glass (250 ml).
int waterTargetMl(double? weightKg) {
  final ml = ((weightKg ?? 70) * 35).clamp(1500, 4000);
  return (ml / 250).round() * 250;
}

/// Foods whose Arabic or English name contains every word typed.
List<Food> searchFoods(String q, {List<Food> from = foods}) {
  final words = q.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return from;
  return from.where((f) {
    final hay = '${f.nameAr} ${f.nameEn}'.toLowerCase();
    return words.every(hay.contains);
  }).toList();
}
