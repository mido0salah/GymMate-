import 'user_profile.dart';

/// Exercises the camera can track for rep counting and form checks.
enum TrackedMovement { squat, pushUp, bicepCurl, shoulderPress, lunge }

class Exercise {
  const Exercise({
    required this.id,
    required this.nameEn,
    required this.nameAr,
    required this.muscle,
    this.tracked,
  });

  final String id;
  final String nameEn;
  final String nameAr;
  final String muscle;
  final TrackedMovement? tracked;

  String name(String lang) => lang == 'ar' ? nameAr : nameEn;
}

class PlannedExercise {
  const PlannedExercise(this.exercise, {required this.sets, required this.reps});
  final Exercise exercise;
  final int sets;
  final String reps;
}

class SplitDay {
  const SplitDay({required this.nameEn, required this.nameAr, required this.exercises});
  final String nameEn;
  final String nameAr;
  final List<PlannedExercise> exercises;
  String name(String lang) => lang == 'ar' ? nameAr : nameEn;
}

class WorkoutSplit {
  const WorkoutSplit({
    required this.id,
    required this.nameEn,
    required this.nameAr,
    required this.level,
    required this.daysPerWeek,
    required this.days,
  });

  final String id;
  final String nameEn;
  final String nameAr;
  final Level level;
  final int daysPerWeek;
  final List<SplitDay> days;
  String name(String lang) => lang == 'ar' ? nameAr : nameEn;
}
