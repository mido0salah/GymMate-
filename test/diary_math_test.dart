import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/services/diary_math.dart';
import 'package:gymmate/core/services/food_database.dart';

void main() {
  final chicken = foods.firstWhere((f) => f.id == 'chicken_breast');

  test('portion scales the per-100 g values', () {
    final p = portionOf(chicken, 150);
    expect(p.protein, 46.5);
    expect(p.fat, 5.4);
    expect(p.calories, closeTo(chicken.kcal * 1.5, 0.1));
  });

  test('water goal follows body weight within limits', () {
    expect(waterTargetMl(80), 2750);
    expect(waterTargetMl(30), 1500);
    expect(waterTargetMl(200), 4000);
    expect(waterTargetMl(null), 2500);
  });

  test('search matches Arabic and English, every word', () {
    expect(searchFoods('فراخ').map((f) => f.id), contains('chicken_breast'));
    expect(searchFoods('chicken breast').map((f) => f.id), ['chicken_breast']);
    expect(searchFoods('').length, foods.length);
    expect(searchFoods('zzzz'), isEmpty);
  });
}
