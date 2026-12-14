// Plain data classes for API responses. Field names follow the API.

double? _d(Object? v) => v == null ? null : (v as num).toDouble();
DateTime? _t(Object? v) => v == null ? null : DateTime.parse(v as String).toLocal();

class Me {
  Me(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String? get email => json['email'] as String?;
  Map<String, dynamic> get profile => json['profile'] as Map<String, dynamic>;
  String get displayName => profile['displayName'] as String? ?? '';
  String get language => profile['language'] as String? ?? 'ar';
  List<String> get roles => [for (final r in json['roles'] as List) (r as Map)['role'] as String];
  bool get isCoach => roles.contains('online_coach') || roles.contains('gym_coach');
  List<String> gymIdsWith(Set<String> roleCodes) => [
        for (final r in json['roles'] as List)
          if (roleCodes.contains((r as Map)['role']) && r['gymId'] != null) r['gymId'] as String,
      ];

  /// Enough of the profile is filled in for training and nutrition targets.
  bool get profileComplete =>
      displayName.isNotEmpty &&
      profile['sex'] != null &&
      profile['heightCm'] != null &&
      profile['weightKg'] != null &&
      profile['birthDate'] != null &&
      profile['goal'] != null;
}

class ProgramExercise {
  ProgramExercise(this.json);
  final Map<String, dynamic> json;
  String get exerciseId => json['exerciseId'] as String;
  String get slug => json['slug'] as String;
  String name(String lang) => (lang == 'ar' ? json['nameAr'] : json['nameEn']) as String;
  String? get trackedMovement => json['trackedMovement'] as String?;
  int get sets => json['sets'] as int;
  int get repsMin => json['repsMin'] as int;
  int get repsMax => json['repsMax'] as int;
  double? get weightKg => _d(json['weightKg']);
  int? get restSeconds => json['restSeconds'] as int?;
  String get repsLabel => repsMin == repsMax ? '$repsMin' : '$repsMin–$repsMax';
}

class ProgramDay {
  ProgramDay(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  int get index => json['index'] as int;
  String title(String lang) => (lang == 'ar' ? json['titleAr'] : json['titleEn']) as String;
  List<ProgramExercise> get exercises => [for (final e in json['exercises'] as List) ProgramExercise(e as Map<String, dynamic>)];
}

class Program {
  Program(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get source => json['source'] as String;
  String title(String lang) => (lang == 'ar' ? json['titleAr'] : json['titleEn']) as String;
  String get level => json['level'] as String? ?? '';
  bool get isActive => json['isActive'] as bool? ?? false;
  int get version => json['version'] as int? ?? 1;
  List<ProgramDay> get days => [for (final d in (json['days'] as List? ?? const [])) ProgramDay(d as Map<String, dynamic>)];
  int get dayCount => json['dayCount'] as int? ?? days.length;
}

class WorkoutItem {
  WorkoutItem(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  DateTime get startedAt => _t(json['startedAt'])!;
  DateTime? get endedAt => _t(json['endedAt']);
  int get setCount => json['setCount'] as int? ?? 0;
  double get volumeKg => _d(json['volumeKg']) ?? 0;
  int get minutes => endedAt == null ? 0 : endedAt!.difference(startedAt).inMinutes;
}

class NewRecord {
  NewRecord(this.json);
  final Map<String, dynamic> json;
  String get exerciseId => json['exerciseId'] as String;
  String get kind => json['kind'] as String;
  double get value => _d(json['value'])!;
  double? get previous => _d(json['previous']);
}

class PersonalRecord {
  PersonalRecord(this.json);
  final Map<String, dynamic> json;
  String get exerciseId => json['exerciseId'] as String;
  String name(String lang) => (lang == 'ar' ? json['nameAr'] : json['nameEn']) as String;
  String get kind => json['kind'] as String;
  double get value => _d(json['value'])!;
  DateTime get achievedAt => _t(json['achievedAt'])!;
}

class WeekStat {
  WeekStat(this.json);
  final Map<String, dynamic> json;
  String get weekStart => json['weekStart'] as String;
  int get workouts => json['workouts'] as int;
  double get volumeKg => _d(json['volumeKg']) ?? 0;
  int get minutes => (json['minutes'] as num).toInt();
}

class ProgressSummary {
  ProgressSummary(this.json);
  final Map<String, dynamic> json;
  List<WeekStat> get weeks => [for (final w in json['weeks'] as List) WeekStat(w as Map<String, dynamic>)];
  Map<String, dynamic> get totals => json['totals'] as Map<String, dynamic>;
  int get workouts => totals['workouts'] as int;
  double get volumeKg => _d(totals['volumeKg']) ?? 0;
  int get streakWeeks => totals['currentStreakWeeks'] as int;
}

class Measurement {
  Measurement(this.json);
  final Map<String, dynamic> json;
  String get date => json['date'] as String;
  double? get weightKg => _d(json['weightKg']);
  double? get waistCm => _d(json['waistCm']);
  double? get bodyFatPct => _d(json['bodyFatPct']);
}

class CoachProfile {
  CoachProfile(this.json);
  final Map<String, dynamic> json;
  String get userId => json['userId'] as String;
  String get displayName => json['displayName'] as String;
  String get headline => json['headline'] as String? ?? '';
  String get bio => json['bio'] as String? ?? '';
  List<String> get specialties => [...(json['specialties'] as List).cast<String>()];
  List<String> get modes => [...(json['modes'] as List).cast<String>()];
  int get years => json['yearsExperience'] as int? ?? 0;
  String get city => json['city'] as String? ?? '';
  String get status => json['status'] as String? ?? 'draft';
  bool get verified => json['verified'] as bool? ?? false;
  double get rating => _d(json['ratingAvg']) ?? 0;
  int get ratingCount => json['ratingCount'] as int? ?? 0;
}

class CoachLink {
  CoachLink(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get coachUserId => json['coachUserId'] as String;
  String get clientUserId => json['clientUserId'] as String;
  String get otherName => json['otherName'] as String;
  String get mode => json['mode'] as String;
  String get status => json['status'] as String;
  String get source => json['source'] as String;
  DateTime? get lastWorkoutAt => _t(json['lastWorkoutAt']);
}

class Checkin {
  Checkin(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get weekStart => json['weekStart'] as String;
  double? get weightKg => _d(json['weightKg']);
  int? get adherencePct => json['adherencePct'] as int?;
  int? get energy => json['energy'] as int?;
  double? get sleepHours => _d(json['sleepHours']);
  String get notes => json['notes'] as String? ?? '';
  String? get coachReply => json['coachReply'] as String?;
}

class Conversation {
  Conversation(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String? get coachClientId => json['coachClientId'] as String?;
  String get title => json['title'] as String? ?? '';
  String? get lastMessage => json['lastMessage'] as String?;
  DateTime? get lastMessageAt => _t(json['lastMessageAt']);
  int get unread => json['unread'] as int? ?? 0;
  bool get canWrite => json['canWrite'] as bool? ?? false;
}

class ChatMessage {
  ChatMessage(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String? get senderId => json['senderId'] as String?;
  String get clientId => json['clientId'] as String;
  String get body => json['body'] as String;
  DateTime get createdAt => _t(json['createdAt'])!;
}

/// Saturday that starts the week containing [d] (matches the server).
String weekStartSaturday(DateTime d) {
  final back = (d.weekday % 7 + 1) % 7; // Mon=1 → 2 days back … Sat=6 → 0
  final s = DateTime(d.year, d.month, d.day).subtract(Duration(days: back));
  return '${s.year.toString().padLeft(4, '0')}-${s.month.toString().padLeft(2, '0')}-${s.day.toString().padLeft(2, '0')}';
}
