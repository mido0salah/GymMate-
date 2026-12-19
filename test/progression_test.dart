import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/services/progression.dart';

void main() {
  group('suggestNext', () {
    test('first time uses the program weight and the bottom of the range', () {
      final s = suggestNext(last: const [], repsMin: 8, repsMax: 12, programWeightKg: 40);
      expect(s.reason, SuggestionReason.firstTime);
      expect(s.weightKg, 40);
      expect(s.reps, 8);
    });

    test('adds weight once every set hits the top of the range', () {
      final s = suggestNext(last: const [PastSet(reps: 12, weightKg: 60), PastSet(reps: 12, weightKg: 60)], repsMin: 8, repsMax: 12);
      expect(s.reason, SuggestionReason.addWeight);
      expect(s.weightKg, 62.5);
      expect(s.reps, 8);
    });

    test('light lifts go up by 1 kg', () {
      final s = suggestNext(last: const [PastSet(reps: 15, weightKg: 8)], repsMin: 12, repsMax: 15);
      expect(s.weightKg, 9);
    });

    test('otherwise aims for one more rep at the same weight', () {
      final s = suggestNext(last: const [PastSet(reps: 10, weightKg: 60), PastSet(reps: 9, weightKg: 60)], repsMin: 8, repsMax: 12);
      expect(s.reason, SuggestionReason.addReps);
      expect(s.weightKg, 60);
      expect(s.reps, 10);
    });

    test('repeats the weight when sets fell short of the range', () {
      final s = suggestNext(last: const [PastSet(reps: 5, weightKg: 80)], repsMin: 8, repsMax: 10);
      expect(s.reason, SuggestionReason.repeat);
      expect(s.weightKg, 80);
    });

    test('bodyweight adds reps', () {
      final s = suggestNext(last: const [PastSet(reps: 10), PastSet(reps: 9)], repsMin: 8, repsMax: 12);
      expect(s.weightKg, isNull);
      expect(s.reps, 11);
    });
  });

  group('platesPerSide', () {
    test('loads the heaviest plates first', () {
      expect(platesPerSide(100), [25, 15]);
      expect(platesPerSide(62.5), [20, 1.25]);
      expect(platesPerSide(20), isEmpty);
    });
    test('null when it cannot be made or is under the bar', () {
      expect(platesPerSide(15), isNull);
      expect(platesPerSide(61), isNull);
    });
    test('another bar weight', () => expect(platesPerSide(30, barKg: 10), [10]));
  });

  test('fmtPlate', () {
    expect(fmtPlate(20), '20');
    expect(fmtPlate(1.25), '1.25');
    expect(fmtPlate(2.5), '2.5');
  });

  test('fmtClock', () {
    expect(fmtClock(90), '1:30');
    expect(fmtClock(5), '0:05');
    expect(fmtClock(-3), '0:00');
  });
}
