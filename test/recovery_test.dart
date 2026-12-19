import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/services/recovery.dart';

void main() {
  final now = DateTime.utc(2026, 12, 19, 12);
  test('more sets need longer', () {
    expect(recoveryHours(3), 48);
    expect(recoveryHours(6), 60);
    expect(recoveryHours(12), 72);
  });
  test('percent recovered grows with time and caps at 100', () {
    expect(recoveryPct(lastTrained: now.subtract(const Duration(hours: 24)), sets: 3, now: now), 50);
    expect(recoveryPct(lastTrained: now.subtract(const Duration(hours: 36)), sets: 12, now: now), 50);
    expect(recoveryPct(lastTrained: now.subtract(const Duration(days: 5)), sets: 12, now: now), 100);
    expect(recoveryPct(lastTrained: now, sets: 3, now: now), 0);
  });
  test('names', () {
    expect(muscleName('quads', 'ar'), 'أمامية');
    expect(muscleName('quads', 'en'), 'Quads');
  });
}
