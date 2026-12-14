import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/l10n/strings.dart';
import '../core/models/user_profile.dart';
import '../core/models/workout_session.dart';
import '../core/models/coach.dart';
import '../core/models/gym.dart';
import '../core/services/coach_repository.dart';
import '../core/services/gym_repository.dart';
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

// ---- Gym app ----
final gymRepoProvider = Provider(
  (_) => GymRepository(FirebaseFirestore.instance, FirebaseFunctions.instance),
);

final ownedGymsProvider = StreamProvider<List<Gym>>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(const []);
  return ref.watch(gymRepoProvider).watchOwnedGyms(user.uid);
});

/// Branch currently open in the gym dashboard.
class SelectedGymNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void select(String id) => state = id;
}

final selectedGymIdProvider = NotifierProvider<SelectedGymNotifier, String?>(SelectedGymNotifier.new);

final currentGymProvider = Provider<Gym?>((ref) {
  final gyms = ref.watch(ownedGymsProvider).value ?? const [];
  if (gyms.isEmpty) return null;
  final id = ref.watch(selectedGymIdProvider);
  return gyms.firstWhere((g) => g.id == id, orElse: () => gyms.first);
});

final membersProvider = StreamProvider.family<List<Member>, String>(
  (ref, gymId) => ref.watch(gymRepoProvider).watchMembers(gymId),
);
final plansProvider = StreamProvider.family<List<MembershipPlan>, String>(
  (ref, gymId) => ref.watch(gymRepoProvider).watchPlans(gymId),
);

DateTime _monthsAgo(int n) {
  final now = DateTime.now();
  return DateTime(now.year, now.month - n);
}

final paymentsProvider = StreamProvider.family<List<Payment>, String>(
  (ref, gymId) => ref.watch(gymRepoProvider).watchPayments(gymId, since: _monthsAgo(5)),
);
final recentCheckInsProvider = StreamProvider.family<List<CheckIn>, String>((ref, gymId) {
  final now = DateTime.now();
  return ref.watch(gymRepoProvider).watchCheckIns(gymId, since: DateTime(now.year, now.month, now.day));
});

final myMembershipsProvider = StreamProvider<List<Map<String, dynamic>>>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(const []);
  return ref.watch(gymRepoProvider).watchMyMemberships(user.uid);
});

// ---- Coach app ----
final coachRepoProvider = Provider(
  (_) => CoachRepository(FirebaseFirestore.instance, FirebaseFunctions.instance),
);

final publishedCoachesProvider = StreamProvider<List<CoachProfile>>(
  (ref) => ref.watch(coachRepoProvider).watchPublishedCoaches(),
);

final coachProvider = StreamProvider.family<CoachProfile?, String>(
  (ref, uid) => ref.watch(coachRepoProvider).watchCoach(uid),
);

final mySubscriptionsProvider = StreamProvider<List<CoachSubscription>>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(const []);
  return ref.watch(coachRepoProvider).watchMySubscriptions(user.uid);
});

final coachSubscriptionsProvider = StreamProvider<List<CoachSubscription>>((ref) {
  final user = ref.watch(authStateProvider).value;
  if (user == null) return Stream.value(const []);
  return ref.watch(coachRepoProvider).watchCoachSubscriptions(user.uid);
});

/// Commission the platform keeps, shown to coaches. Must match the backend.
const platformCommissionPct = 15;
