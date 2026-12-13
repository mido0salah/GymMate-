import 'package:cloud_firestore/cloud_firestore.dart';

class ExerciseSet {
  const ExerciseSet({
    required this.exerciseId,
    required this.reps,
    required this.weightKg,
    this.formScore,
  });

  final String exerciseId;
  final int reps;
  final double weightKg;

  /// 0-100, share of reps with good form when tracked by camera.
  final int? formScore;

  double get volume => reps * weightKg;

  Map<String, dynamic> toMap() => {
        'exerciseId': exerciseId,
        'reps': reps,
        'weightKg': weightKg,
        if (formScore != null) 'formScore': formScore,
      };

  factory ExerciseSet.fromMap(Map<String, dynamic> m) => ExerciseSet(
        exerciseId: m['exerciseId'] as String,
        reps: (m['reps'] as num).toInt(),
        weightKg: (m['weightKg'] as num).toDouble(),
        formScore: (m['formScore'] as num?)?.toInt(),
      );
}

class WorkoutSession {
  const WorkoutSession({
    this.id,
    required this.date,
    required this.dayName,
    required this.sets,
    required this.durationSec,
  });

  final String? id;
  final DateTime date;
  final String dayName;
  final List<ExerciseSet> sets;
  final int durationSec;

  int get totalReps => sets.fold(0, (a, s) => a + s.reps);
  double get totalVolume => sets.fold(0.0, (a, s) => a + s.volume);

  Map<String, dynamic> toMap() => {
        'date': Timestamp.fromDate(date),
        'dayName': dayName,
        'sets': sets.map((s) => s.toMap()).toList(),
        'durationSec': durationSec,
        'totalReps': totalReps,
        'totalVolume': totalVolume,
      };

  factory WorkoutSession.fromMap(String id, Map<String, dynamic> m) =>
      WorkoutSession(
        id: id,
        date: (m['date'] as Timestamp).toDate(),
        dayName: m['dayName'] as String? ?? '',
        sets: ((m['sets'] as List?) ?? [])
            .map((e) => ExerciseSet.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList(),
        durationSec: (m['durationSec'] as num?)?.toInt() ?? 0,
      );
}
