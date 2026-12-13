import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/l10n/strings.dart';
import '../core/models/user_profile.dart';
import '../core/models/workout_session.dart';
import '../core/services/repositories.dart';

final authRepoProvider = Provider((_) => AuthRepository(FirebaseAuth.instance));
final userRepoProvider = Provider(
  (_) => UserRepository(FirebaseFirestore.instance, FirebaseFunctions.instance),
);

final authStateProvider = StreamProvider<User?>(
  (ref) => ref.watch(authRepoProvider).authChanges(),
);

final profileProvider = StreamProvider<UserProfile?>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(null);
  return ref.watch(userRepoProvider).watchProfile(user.uid);
});

final sessionsProvider = StreamProvider<List<WorkoutSession>>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(const []);
  return ref.watch(userRepoProvider).watchSessions(user.uid);
});

final mealPlanProvider = StreamProvider<Map<String, dynamic>?>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(null);
  return ref.watch(userRepoProvider).watchLatestMealPlan(user.uid);
});

/// UI language before the profile loads (sign-in screens).
class LocaleNotifier extends Notifier<String> {
  @override
  String build() {
    final p = ref.watch(profileProvider).value;
    return p?.languageCode ?? 'ar';
  }

  void set(String code) => state = code;
}

final localeProvider = NotifierProvider<LocaleNotifier, String>(LocaleNotifier.new);
final stringsProvider = Provider((ref) => S(ref.watch(localeProvider)));
