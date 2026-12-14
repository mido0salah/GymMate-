// Runs the app's API layer against a real GymMate server:
//   GYMMATE_API=http://localhost:8080 flutter test test/platform_api_test.dart
// (the server must run with DEV_LOGIN=true). Skipped when GYMMATE_API is unset.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final base = Platform.environment['GYMMATE_API'];

  test('week starts on Saturday', () {
    expect(weekStartSaturday(DateTime(2026, 12, 14)), '2026-12-12'); // Monday
    expect(weekStartSaturday(DateTime(2026, 12, 12)), '2026-12-12'); // Saturday
    expect(weekStartSaturday(DateTime(2026, 12, 11)), '2026-12-05'); // Friday
    expect(weekStartSaturday(DateTime(2026, 12, 13)), '2026-12-12'); // Sunday
  });

  test('client ids are v4 UUIDs', () {
    final id = newId();
    expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(id), isTrue);
    expect(newId(), isNot(id));
  });

  test('network failures become readable errors', () async {
    final api = ApiClient(baseUrl: 'http://127.0.0.1:9');
    await expectLater(api.get('/me'), throwsA(isA<ApiException>().having((e) => e.isNetwork, 'isNetwork', isTrue)));
  });

  group('against a live server', skip: base == null ? 'set GYMMATE_API to run' : null, () {
    late ApiClient member, coach;
    final stamp = DateTime.now().millisecondsSinceEpoch;

    Future<ApiClient> signIn(String email, String name) async {
      final r = await ApiClient(baseUrl: base!).post('/dev/login', {'email': email, 'name': name}) as Map<String, dynamic>;
      return ApiClient(baseUrl: base, token: r['accessToken'] as String);
    }

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      member = await signIn('member$stamp@test.gymmate.app', 'Test Member');
      coach = await signIn('karim.samir@demo.gymmate.app', 'Karim Samir');
    });

    test('profile, program, offline-safe workout, records, summary', () async {
      await member.patch('/me/profile', {
        'displayName': 'Test Member', 'birthDate': '1998-05-01', 'sex': 'male', 'heightCm': 178, 'weightKg': 80, 'goal': 'build_muscle',
        'activityLevel': 'moderate', 'experience': 'beginner', 'language': 'ar',
      });
      final me = Me(await member.get('/me') as Map<String, dynamic>);
      expect(me.profileComplete, isTrue);

      final templates = [for (final t in ((await member.get('/program-templates')) as Map)['items'] as List) Program(t as Map<String, dynamic>)];
      await member.post('/program-templates/${templates.first.id}/copy');
      final list = [for (final p in ((await member.get('/me/programs')) as Map)['items'] as List) Program(p as Map<String, dynamic>)];
      final active = Program(await member.get('/me/programs/${list.firstWhere((p) => p.isActive).id}') as Map<String, dynamic>);
      final day = active.days.first;
      final ex = day.exercises.first;
      expect(ex.name('ar'), isNotEmpty);

      final clientId = newId();
      final body = {
        'programId': active.id,
        'dayId': day.id,
        'startedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 50)).toIso8601String(),
        'endedAt': DateTime.now().toUtc().toIso8601String(),
        'sets': [
          {'exerciseId': ex.exerciseId, 'setIndex': 0, 'reps': 10, 'weightKg': 40, 'isWarmup': false,
           'ai': {'reps': 10, 'badReps': 1, 'formScore': 90, 'confidence': 0.93, 'model': 'mlkit-pose+rules-1'}},
        ],
      };
      final first = await Outbox.send(member, clientId, body);
      expect(first, isNotNull);
      // Same clientId again (e.g. a retry after a timeout): still one workout.
      await Outbox.send(member, clientId, body);
      expect(await Outbox.pending(), isEmpty);
      final workouts = [for (final w in ((await member.get('/me/workouts')) as Map)['items'] as List) WorkoutItem(w as Map<String, dynamic>)];
      expect(workouts, hasLength(1));
      expect(workouts.first.minutes, greaterThanOrEqualTo(49));

      final records = [for (final r in ((await member.get('/me/personal-records')) as Map)['items'] as List) PersonalRecord(r as Map<String, dynamic>)];
      expect(records, isNotEmpty);
      final summary = ProgressSummary(await member.get('/me/progress/summary', query: {'tz': 'Africa/Cairo'}) as Map<String, dynamic>);
      expect(summary.workouts, 1);
    });

    test('find a coach, request, accept, chat, check-in, live event', () async {
      final coaches = [for (final c in ((await member.get('/coaches')) as Map)['items'] as List) CoachProfile(c as Map<String, dynamic>)];
      final karim = coaches.firstWhere((c) => c.displayName == 'Karim Samir');
      final link = CoachLink(await member.post('/coaches/${karim.userId}/request', {'mode': 'online'}) as Map<String, dynamic>);
      expect(link.status, 'pending');

      final events = member.events().where((e) => e.$1 == 'message.created').first.timeout(const Duration(seconds: 10));
      await coach.post('/coach/requests/${link.id}/respond', {'accept': true});
      final convs = [for (final c in ((await coach.get('/conversations')) as Map)['items'] as List) Conversation(c as Map<String, dynamic>)];
      final conv = convs.firstWhere((c) => c.coachClientId == link.id);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await coach.post('/conversations/${conv.id}/messages', {'clientId': newId(), 'body': 'أهلاً! جاهز نبدأ؟'});
      final e = await events;
      expect(e.$2['conversationId'], conv.id);
      final mine = [for (final c in ((await member.get('/conversations')) as Map)['items'] as List) Conversation(c as Map<String, dynamic>)];
      expect(mine.firstWhere((c) => c.id == conv.id).unread, 1);

      final week = weekStartSaturday(DateTime.now());
      final c = Checkin(await member.put('/me/coaches/${link.id}/checkins/$week', {'weightKg': 79.5, 'adherencePct': 85, 'energy': 4, 'sleepHours': 7, 'notes': ''}) as Map<String, dynamic>);
      final reply = Checkin(await coach.post('/coach/checkins/${c.id}/reply', {'reply': 'ممتاز'}) as Map<String, dynamic>);
      expect(reply.coachReply, 'ممتاز');

      final clientWorkouts = (await coach.get('/coach/clients/${link.clientUserId}/workouts')) as Map;
      expect(clientWorkouts['items'], hasLength(1));
      await member.post('/me/coaches/${link.id}/end');
    });
  });
}
