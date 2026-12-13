import '../../core/models/split.dart';
import '../../core/models/user_profile.dart';

class Exercises {
  static const squat = Exercise(id: 'squat', nameEn: 'Squat', nameAr: 'سكوات', muscle: 'legs', tracked: TrackedMovement.squat);
  static const lunge = Exercise(id: 'lunge', nameEn: 'Lunge', nameAr: 'لانج', muscle: 'legs', tracked: TrackedMovement.lunge);
  static const legPress = Exercise(id: 'leg_press', nameEn: 'Leg Press', nameAr: 'ليج برس', muscle: 'legs');
  static const rdl = Exercise(id: 'rdl', nameEn: 'Romanian Deadlift', nameAr: 'ديدليفت روماني', muscle: 'legs');
  static const calfRaise = Exercise(id: 'calf_raise', nameEn: 'Calf Raise', nameAr: 'سمانة', muscle: 'legs');
  static const legCurl = Exercise(id: 'leg_curl', nameEn: 'Leg Curl', nameAr: 'رجل خلفي', muscle: 'legs', tracked: TrackedMovement.legCurl);
  static const legExtension = Exercise(id: 'leg_extension', nameEn: 'Leg Extension', nameAr: 'رجل أمامي', muscle: 'legs', tracked: TrackedMovement.legExtension);
  static const crunch = Exercise(id: 'crunch', nameEn: 'Crunch', nameAr: 'بطن', muscle: 'abs', tracked: TrackedMovement.crunch);
  static const pushUp = Exercise(id: 'push_up', nameEn: 'Push-up', nameAr: 'ضغط', muscle: 'chest', tracked: TrackedMovement.pushUp);
  static const benchPress = Exercise(id: 'bench_press', nameEn: 'Bench Press', nameAr: 'بنش برس', muscle: 'chest');
  static const inclineDb = Exercise(id: 'incline_db', nameEn: 'Incline Dumbbell Press', nameAr: 'تجميع عالي دمبل', muscle: 'chest');
  static const chestFly = Exercise(id: 'chest_fly', nameEn: 'Chest Fly', nameAr: 'فراشة', muscle: 'chest', tracked: TrackedMovement.chestFly);
  static const shoulderPress = Exercise(id: 'shoulder_press', nameEn: 'Shoulder Press', nameAr: 'ضغط كتف', muscle: 'shoulders', tracked: TrackedMovement.shoulderPress);
  static const lateralRaise = Exercise(id: 'lateral_raise', nameEn: 'Lateral Raise', nameAr: 'رفرفة جانبي', muscle: 'shoulders', tracked: TrackedMovement.lateralRaise);
  static const frontRaise = Exercise(id: 'front_raise', nameEn: 'Front Raise', nameAr: 'رفرفة أمامي', muscle: 'shoulders', tracked: TrackedMovement.frontRaise);
  static const shrugs = Exercise(id: 'shrugs', nameEn: 'Shrugs', nameAr: 'ترابيس', muscle: 'traps', tracked: TrackedMovement.shrugs);
  static const tricepPushdown = Exercise(id: 'tricep_pushdown', nameEn: 'Triceps Pushdown', nameAr: 'تراي كابل', muscle: 'triceps', tracked: TrackedMovement.tricepPushdown);
  static const pullUp = Exercise(id: 'pull_up', nameEn: 'Pull-up', nameAr: 'عقلة', muscle: 'back');
  static const latPulldown = Exercise(id: 'lat_pulldown', nameEn: 'Lat Pulldown', nameAr: 'سحب أمامي', muscle: 'back', tracked: TrackedMovement.latPulldown);
  static const seatedRow = Exercise(id: 'seated_row', nameEn: 'Seated Cable Row', nameAr: 'سحب أرضي', muscle: 'back', tracked: TrackedMovement.seatedRow);
  static const row = Exercise(id: 'row', nameEn: 'Barbell Row', nameAr: 'منشار بار', muscle: 'back');
  static const facePull = Exercise(id: 'face_pull', nameEn: 'Face Pull', nameAr: 'فيس بول', muscle: 'shoulders');
  static const bicepCurl = Exercise(id: 'bicep_curl', nameEn: 'Biceps Curl', nameAr: 'باي دمبل', muscle: 'biceps', tracked: TrackedMovement.bicepCurl);
}



final List<WorkoutSplit> builtInSplits = [
  WorkoutSplit(
    id: 'full_body_3',
    nameEn: 'Full Body (3 days)',
    nameAr: 'فول بادي (٣ أيام)',
    level: Level.beginner,
    daysPerWeek: 3,
    days: [
      SplitDay(nameEn: 'Full Body A', nameAr: 'فول بادي A', exercises: [
        PlannedExercise(Exercises.squat, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.pushUp, sets: 3, reps: '8-12'),
        PlannedExercise(Exercises.latPulldown, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.shoulderPress, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.bicepCurl, sets: 2, reps: '12'),
        PlannedExercise(Exercises.crunch, sets: 3, reps: '15'),
      ]),
      SplitDay(nameEn: 'Full Body B', nameAr: 'فول بادي B', exercises: [
        PlannedExercise(Exercises.lunge, sets: 3, reps: '10 each'),
        PlannedExercise(Exercises.benchPress, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.row, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.lateralRaise, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.tricepPushdown, sets: 2, reps: '12'),
        PlannedExercise(Exercises.legCurl, sets: 2, reps: '12'),
      ]),
    ],
  ),
  WorkoutSplit(
    id: 'upper_lower_4',
    nameEn: 'Upper / Lower (4 days)',
    nameAr: 'أبر / لور (٤ أيام)',
    level: Level.intermediate,
    daysPerWeek: 4,
    days: [
      SplitDay(nameEn: 'Upper', nameAr: 'الجزء العلوي', exercises: [
        PlannedExercise(Exercises.benchPress, sets: 4, reps: '6-8'),
        PlannedExercise(Exercises.row, sets: 4, reps: '6-8'),
        PlannedExercise(Exercises.shoulderPress, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.latPulldown, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.bicepCurl, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.tricepPushdown, sets: 3, reps: '10-12'),
      ]),
      SplitDay(nameEn: 'Lower', nameAr: 'الجزء السفلي', exercises: [
        PlannedExercise(Exercises.squat, sets: 4, reps: '6-8'),
        PlannedExercise(Exercises.rdl, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.legPress, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.legExtension, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.legCurl, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.calfRaise, sets: 4, reps: '12-15'),
        PlannedExercise(Exercises.crunch, sets: 3, reps: '15-20'),
      ]),
    ],
  ),
  WorkoutSplit(
    id: 'ppl_6',
    nameEn: 'Push / Pull / Legs (6 days)',
    nameAr: 'بوش / بول / ليجز (٦ أيام)',
    level: Level.advanced,
    daysPerWeek: 6,
    days: [
      SplitDay(nameEn: 'Push', nameAr: 'دفع', exercises: [
        PlannedExercise(Exercises.benchPress, sets: 4, reps: '5-8'),
        PlannedExercise(Exercises.inclineDb, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.chestFly, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.shoulderPress, sets: 3, reps: '8-10'),
        PlannedExercise(Exercises.lateralRaise, sets: 4, reps: '12-15'),
        PlannedExercise(Exercises.frontRaise, sets: 2, reps: '12-15'),
        PlannedExercise(Exercises.tricepPushdown, sets: 3, reps: '10-12'),
      ]),
      SplitDay(nameEn: 'Pull', nameAr: 'سحب', exercises: [
        PlannedExercise(Exercises.pullUp, sets: 4, reps: '6-10'),
        PlannedExercise(Exercises.row, sets: 4, reps: '6-8'),
        PlannedExercise(Exercises.latPulldown, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.seatedRow, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.facePull, sets: 3, reps: '15'),
        PlannedExercise(Exercises.shrugs, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.bicepCurl, sets: 4, reps: '10-12'),
      ]),
      SplitDay(nameEn: 'Legs', nameAr: 'رجل', exercises: [
        PlannedExercise(Exercises.squat, sets: 4, reps: '5-8'),
        PlannedExercise(Exercises.rdl, sets: 4, reps: '8'),
        PlannedExercise(Exercises.legPress, sets: 3, reps: '10-12'),
        PlannedExercise(Exercises.legExtension, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.legCurl, sets: 3, reps: '12-15'),
        PlannedExercise(Exercises.calfRaise, sets: 4, reps: '12-15'),
        PlannedExercise(Exercises.crunch, sets: 3, reps: '20'),
      ]),
    ],
  ),
];
