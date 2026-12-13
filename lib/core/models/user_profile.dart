enum Goal { cut, bulk, tone }

enum Sex { male, female }

enum Level { beginner, intermediate, advanced }

enum ActivityLevel { sedentary, light, moderate, active, veryActive }

extension ActivityFactor on ActivityLevel {
  double get factor => switch (this) {
        ActivityLevel.sedentary => 1.2,
        ActivityLevel.light => 1.375,
        ActivityLevel.moderate => 1.55,
        ActivityLevel.active => 1.725,
        ActivityLevel.veryActive => 1.9,
      };
}

/// The role a user has in GymMate. Phase 1 ships the trainee experience;
/// gym owners and coaches arrive in later phases.
enum UserRole { trainee, gymOwner, coach }

class UserProfile {
  const UserProfile({
    required this.uid,
    required this.name,
    required this.sex,
    required this.age,
    required this.heightCm,
    required this.weightKg,
    required this.goal,
    required this.level,
    required this.activity,
    this.role = UserRole.trainee,
    this.languageCode = 'ar',
  });

  final String uid;
  final String name;
  final Sex sex;
  final int age;
  final double heightCm;
  final double weightKg;
  final Goal goal;
  final Level level;
  final ActivityLevel activity;
  final UserRole role;
  final String languageCode;

  UserProfile copyWith({
    String? name,
    Sex? sex,
    int? age,
    double? heightCm,
    double? weightKg,
    Goal? goal,
    Level? level,
    ActivityLevel? activity,
    String? languageCode,
  }) =>
      UserProfile(
        uid: uid,
        name: name ?? this.name,
        sex: sex ?? this.sex,
        age: age ?? this.age,
        heightCm: heightCm ?? this.heightCm,
        weightKg: weightKg ?? this.weightKg,
        goal: goal ?? this.goal,
        level: level ?? this.level,
        activity: activity ?? this.activity,
        role: role,
        languageCode: languageCode ?? this.languageCode,
      );

  Map<String, dynamic> toMap() => {
        'name': name,
        'sex': sex.name,
        'age': age,
        'heightCm': heightCm,
        'weightKg': weightKg,
        'goal': goal.name,
        'level': level.name,
        'activity': activity.name,
        'role': role.name,
        'languageCode': languageCode,
      };

  factory UserProfile.fromMap(String uid, Map<String, dynamic> m) => UserProfile(
        uid: uid,
        name: m['name'] as String? ?? '',
        sex: Sex.values.byName(m['sex'] as String? ?? 'male'),
        age: (m['age'] as num?)?.toInt() ?? 25,
        heightCm: (m['heightCm'] as num?)?.toDouble() ?? 170,
        weightKg: (m['weightKg'] as num?)?.toDouble() ?? 70,
        goal: Goal.values.byName(m['goal'] as String? ?? 'tone'),
        level: Level.values.byName(m['level'] as String? ?? 'beginner'),
        activity:
            ActivityLevel.values.byName(m['activity'] as String? ?? 'moderate'),
        role: UserRole.values.byName(m['role'] as String? ?? 'trainee'),
        languageCode: m['languageCode'] as String? ?? 'ar',
      );
}
