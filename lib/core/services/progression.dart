/// Training helpers that Hevy, Strong and Fitbod keep behind a paywall:
/// the next weight to try (double progression) and the plates to load.
library;

class PastSet {
  const PastSet({required this.reps, this.weightKg});
  final int reps;
  final double? weightKg;
}

enum SuggestionReason { addWeight, addReps, repeat, firstTime }

class Suggestion {
  const Suggestion({required this.reps, required this.reason, this.weightKg});
  final double? weightKg;
  final int reps;
  final SuggestionReason reason;
}

/// How much to add next time: 2.5 kg on heavier lifts, 1 kg on light ones
/// (dumbbells, cables) where 2.5 kg is a big jump.
double weightStep(double weightKg) => weightKg >= 20 ? 2.5 : 1;

double _roundTo(double v, double step) => (v / step).roundToDouble() * step;

/// Double progression: hit the top of the rep range on every working set,
/// then add weight and start again at the bottom of the range.
Suggestion suggestNext({required List<PastSet> last, required int repsMin, required int repsMax, double? programWeightKg}) {
  if (last.isEmpty) return Suggestion(weightKg: programWeightKg, reps: repsMin, reason: SuggestionReason.firstTime);
  final weights = last.map((s) => s.weightKg).whereType<double>().toList();
  if (weights.isEmpty) {
    // Bodyweight: add a rep until the sets get long, then keep it.
    final best = last.map((s) => s.reps).reduce((a, b) => a > b ? a : b);
    final allTop = last.every((s) => s.reps >= repsMax);
    return Suggestion(reps: allTop ? best + 1 : (best + 1).clamp(repsMin, repsMax), reason: SuggestionReason.addReps);
  }
  final top = weights.reduce((a, b) => a > b ? a : b);
  final atTop = last.where((s) => s.weightKg == top).toList();
  if (atTop.every((s) => s.reps >= repsMax)) {
    final next = _roundTo(top + weightStep(top), weightStep(top) == 1 ? 0.5 : 1.25);
    return Suggestion(weightKg: next, reps: repsMin, reason: SuggestionReason.addWeight);
  }
  final worst = atTop.map((s) => s.reps).reduce((a, b) => a < b ? a : b);
  if (worst < repsMin) return Suggestion(weightKg: top, reps: repsMin, reason: SuggestionReason.repeat);
  return Suggestion(weightKg: top, reps: (worst + 1).clamp(repsMin, repsMax), reason: SuggestionReason.addReps);
}

/// Plates for each side of the bar, heaviest first. Null when the weight
/// can't be made exactly with these plates (or is less than the bar).
List<double>? platesPerSide(double totalKg, {double barKg = 20, List<double> plates = const [25, 20, 15, 10, 5, 2.5, 1.25]}) {
  if (totalKg < barKg) return null;
  var side = (totalKg - barKg) / 2;
  final out = <double>[];
  for (final p in plates) {
    while (side + 1e-9 >= p) {
      out.add(p);
      side -= p;
    }
  }
  return side.abs() < 1e-6 ? out : null;
}

/// 90 -> "1:30".
String fmtClock(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// 20 -> "20", 1.25 -> "1.25", 2.5 -> "2.5".
String fmtPlate(double v) => v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
