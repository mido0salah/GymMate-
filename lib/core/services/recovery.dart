/// How recovered each muscle is, from when it was last trained and how hard
/// (Fitbod's muscle map, simplified). 100 = fresh.
library;

const mainMuscles = ['chest', 'back', 'shoulders', 'biceps', 'triceps', 'abs', 'quads', 'hamstrings', 'glutes', 'calves'];

/// Hours a muscle needs after that many working sets in the week.
int recoveryHours(int sets) => sets >= 10 ? 72 : sets >= 5 ? 60 : 48;

int recoveryPct({required DateTime lastTrained, required int sets, required DateTime now}) {
  final h = now.difference(lastTrained).inMinutes / 60;
  return (h / recoveryHours(sets) * 100).clamp(0, 100).round();
}

String muscleName(String m, String lang) {
  const ar = {
    'chest': 'صدر', 'back': 'ضهر', 'shoulders': 'كتف', 'biceps': 'باي', 'triceps': 'تراي', 'forearms': 'سواعد', 'traps': 'ترابيس', 'abs': 'بطن',
    'glutes': 'مؤخرة', 'quads': 'أمامية', 'hamstrings': 'خلفية', 'calves': 'سمانة', 'legs': 'رجل', 'full_body': 'الجسم كله', 'cardio': 'كارديو',
  };
  const en = {
    'chest': 'Chest', 'back': 'Back', 'shoulders': 'Shoulders', 'biceps': 'Biceps', 'triceps': 'Triceps', 'forearms': 'Forearms', 'traps': 'Traps', 'abs': 'Abs',
    'glutes': 'Glutes', 'quads': 'Quads', 'hamstrings': 'Hamstrings', 'calves': 'Calves', 'legs': 'Legs', 'full_body': 'Full body', 'cardio': 'Cardio',
  };
  return (lang == 'ar' ? ar[m] : en[m]) ?? m;
}
