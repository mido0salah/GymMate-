import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/coach/coach_dashboard.dart';
import 'package:gymmate/platform/platform_app.dart';
import 'package:gymmate/platform/screens/workout_screen.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const coachId = '22222222-2222-4222-8222-222222222222';
final exercise = {
  'exerciseId': 'e1', 'slug': 'squat', 'nameEn': 'Squat', 'nameAr': 'سكوات', 'trackedMovement': 'squat', 'sets': 3, 'repsMin': 8, 'repsMax': 12,
  'weightKg': 60, 'restSeconds': 90, 'notes': null,
};
final program = {
  'id': 'p1', 'source': 'coach', 'titleEn': 'Strength block', 'titleAr': 'بلوك قوة', 'level': 'beginner', 'goal': null, 'isActive': true, 'version': 2,
  'createdBy': coachId, 'updatedAt': '2026-12-01T10:00:00Z', 'dayCount': 1,
  'days': [{'id': 'd1', 'index': 0, 'titleEn': 'Legs', 'titleAr': 'رجل', 'exercises': [exercise]}],
};
final coach = {
  'userId': coachId, 'displayName': 'Karim Samir', 'headline': 'Strength coach', 'bio': 'x' * 60, 'specialties': ['strength'], 'languages': ['ar'],
  'modes': ['online'], 'yearsExperience': 10, 'city': 'Cairo', 'status': 'published', 'verified': true, 'ratingAvg': 0, 'ratingCount': 0, 'maxClients': 50,
};

final membership = {
  'id': 'ms1', 'planId': 'pl1', 'planNameEn': 'Monthly', 'planNameAr': 'شهري', 'status': 'active', 'startsOn': '2026-12-01', 'endsOn': '2026-12-30', 'daysLeft': 17,
  'price': 650, 'amountPaid': 650, 'visitsUsed': 6, 'visitLimit': null, 'maxFreezeDays': 7, 'freezeDaysUsed': 0, 'frozenOn': null, 'freezeUntil': null,
};

Object? route(String method, String path) {
  final me = {
    'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
    'profile': {
      'displayName': 'Abo Salah', 'avatarPath': null, 'birthDate': '1998-01-01', 'sex': 'male', 'heightCm': 178, 'weightKg': 80, 'goal': 'build_muscle',
      'activityLevel': 'moderate', 'experience': 'beginner', 'language': 'ar',
    },
    'roles': [{'role': 'member', 'gymId': null, 'branchId': null}, {'role': 'online_coach', 'gymId': null, 'branchId': null}, {'role': 'gym_owner', 'gymId': 'g1', 'branchId': null}],
  };
  return switch (path) {
    '/api/v1/me' => me,
    '/api/v1/me/programs' => {'items': [program]},
    '/api/v1/me/programs/p1' => program,
    '/api/v1/program-templates' => {'items': [{...program, 'id': 't1', 'source': 'template'}]},
    '/api/v1/me/workouts' => {'items': [{'id': 'w1', 'clientId': 'c', 'programId': 'p1', 'dayId': 'd1', 'gymId': null, 'startedAt': '2026-12-10T17:00:00Z', 'endedAt': '2026-12-10T18:00:00Z', 'perceivedEffort': null, 'notes': null, 'setCount': 12, 'volumeKg': 4200}], 'nextCursor': null},
    '/api/v1/me/progress/summary' => {
        'weeks': [for (var i = 0; i < 8; i++) {'weekStart': '2026-10-${(17 + i).toString().padLeft(2, '0')}', 'workouts': i % 3, 'volumeKg': i * 1000.0, 'minutes': 60}],
        'totals': {'workouts': 9, 'volumeKg': 28000, 'currentStreakWeeks': 3},
      },
    '/api/v1/me/personal-records' => {'items': [{'exerciseId': 'e1', 'nameEn': 'Squat', 'nameAr': 'سكوات', 'kind': 'max_weight', 'value': 100, 'achievedAt': '2026-12-10T18:00:00Z'}]},
    '/api/v1/me/measurements' => {'items': [{'date': '2026-12-10', 'weightKg': 80}, {'date': '2026-12-03', 'weightKg': 81.2}]},
    '/api/v1/me/coaches' => {'items': [{'id': 'l1', 'coachUserId': coachId, 'clientUserId': uid, 'otherName': 'Karim Samir', 'mode': 'online', 'status': 'active', 'source': 'request', 'startedAt': '2026-12-01T10:00:00Z', 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': null}]},
    '/api/v1/coaches' => {'items': [coach]},
    '/api/v1/conversations' => {'items': [{'id': 'c1', 'kind': 'coach_client', 'coachClientId': 'l1', 'title': 'Karim Samir', 'otherUserIds': [coachId], 'lastMessage': 'Hi', 'lastMessageAt': '2026-12-10T18:00:00Z', 'unread': 2, 'canWrite': true}]},
    '/api/v1/coach/profile' => coach,
    '/api/v1/coach/clients' => {'items': [
        {'id': 'l2', 'coachUserId': uid, 'clientUserId': coachId, 'otherName': 'Mona', 'mode': 'online', 'status': 'pending', 'source': 'request', 'startedAt': null, 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': null},
        {'id': 'l3', 'coachUserId': uid, 'clientUserId': coachId, 'otherName': 'Omar', 'mode': 'in_gym', 'status': 'active', 'source': 'invite', 'startedAt': '2026-12-01T10:00:00Z', 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': '2026-12-12T10:00:00Z'},
      ]},
    '/api/v1/me/gyms' => {'items': [{'memberId': 'gm1', 'gymId': 'g1', 'gymName': 'Power Zone', 'fullName': 'Abo Salah', 'visitsThisMonth': 6, 'upcoming': null, 'current': membership}]},
    '/api/v1/me/notifications' => {'items': [{'id': 'n1', 'type': 'membership.expiring', 'title': 'اشتراكك قرب يخلص', 'body': 'x', 'data': {}, 'read': false, 'createdAt': '2026-12-10T18:00:00Z'}], 'unread': 1},
    '/api/v1/gyms' => {'items': [{'id': 'g1', 'name': 'Power Zone', 'slug': 'power-zone', 'ownerUserId': uid, 'city': 'Cairo', 'currency': 'EGP', 'status': 'active', 'createdAt': '2026-12-01T10:00:00Z'}]},
    '/api/v1/gyms/g1/branches' => {'items': [{'id': 'b1', 'gymId': 'g1', 'name': 'Nasr City'}]},
    '/api/v1/gyms/g1/plans' => {'items': [{'id': 'pl1', 'nameEn': 'Monthly', 'nameAr': 'شهري', 'durationDays': 30, 'price': 650, 'maxFreezeDays': 7, 'visitLimit': null, 'status': 'active'}]},
    '/api/v1/gyms/g1/members' => {'items': [{'id': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'homeBranchId': 'b1', 'joinCode': 'ABCD2345', 'linked': true, 'status': 'active', 'notes': '', 'createdAt': '2026-12-01T10:00:00Z', 'current': membership, 'lastCheckInAt': null}], 'nextCursor': null},
    '/api/v1/gyms/g1/members/gm1' => {'id': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'homeBranchId': 'b1', 'joinCode': 'ABCD2345', 'linked': true, 'status': 'active', 'notes': '', 'createdAt': '2026-12-01T10:00:00Z', 'current': membership, 'lastCheckInAt': null, 'memberships': [membership], 'checkIns': [{'at': '2026-12-10T18:00:00Z', 'branchId': 'b1', 'result': 'ok'}], 'payments': [{'id': 'p', 'amount': 650, 'method': 'cash', 'at': '2026-12-01T10:00:00Z'}]},
    '/api/v1/gyms/g1/reports/overview' => {
        'today': '2026-12-14',
        'members': {'active': 12, 'frozen': 1, 'expiringIn7Days': 2, 'expiredLast30Days': 6, 'newThisMonth': 4},
        'checkIns': {'today': 3, 'last7Days': 40},
        'revenue': {'today': 650, 'thisMonth': 9100, 'byMonth': [{'month': '2026-12', 'amount': 9100}]},
        'peakHours': [{'hour': 7, 'visits': 5}, {'hour': 19, 'visits': 20}],
        'atRisk': [{'memberId': 'gm1', 'fullName': 'Hany Ramzy', 'phone': null, 'endsOn': '2026-12-20', 'daysSinceVisit': 15, 'score': 70, 'reasons': ['no_visit_14_days', 'ends_soon_not_renewed']}],
      },
    _ => null,
  };
}

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

Widget app() {
  final client = MockClient((req) async {
    final body = route(req.method, req.url.path);
    if (body == null) return http.Response(jsonEncode({'error': {'code': 'not_found', 'message': 'nope ${req.url.path}'}}), 404);
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  });
  return ProviderScope(
    overrides: [
      ...platformOverrides,
      sessionProvider.overrideWith(_SignedIn.new),
      apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      liveEventsProvider.overrideWith((ref) => null),
    ],
    child: const PlatformApp(),
  );
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('home, every tab, and a workout render from API data', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    expect(find.textContaining('Abo Salah'), findsOneWidget);
    expect(find.text('بلوك قوة'), findsWidgets);
    expect(find.text('من الكوتش'), findsOneWidget);

    // Unread badge on the coach tab.
    expect(find.text('2'), findsWidgets);

    for (final tab in ['أكل', 'كوتش', 'تقدّمي', 'حسابي']) {
      await t.tap(find.text(tab).last);
      await t.pumpAndSettle();
    }
    expect(find.text('لوحة الكوتش'), findsOneWidget);

    await t.tap(find.text('كوتش').last);
    await t.pumpAndSettle();
    expect(find.text('Karim Samir'), findsWidgets);
    expect(find.text('متابعة الأسبوع'), findsOneWidget);

    await t.tap(find.text('تقدّمي').last);
    await t.pumpAndSettle();
    expect(find.text('9'), findsOneWidget);
    expect(find.text('سكوات'), findsOneWidget);

    await t.tap(find.text('تمرين').last);
    await t.pumpAndSettle();
    await t.tap(find.text('رجل'));
    await t.pumpAndSettle();
    expect(find.byType(WorkoutScreen), findsOneWidget);
    expect(find.text('بالكاميرا'), findsOneWidget);
  });

  testWidgets('coach dashboard shows requests and clients', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    await t.tap(find.text('حسابي').last);
    await t.pumpAndSettle();
    await t.tap(find.text('لوحة الكوتش'));
    await t.pumpAndSettle();
    expect(find.byType(CoachDashboard), findsOneWidget);
    expect(find.text('طلبات جديدة'), findsOneWidget);
    expect(find.text('Mona'), findsOneWidget);
    expect(find.text('Omar'), findsOneWidget);
    await t.tap(find.text('الرسايل'));
    await t.pumpAndSettle();
    expect(find.text('Karim Samir'), findsOneWidget);
    await t.tap(find.text('البروفايل'));
    await t.pumpAndSettle();
    expect(find.text('ظاهر في البحث'), findsOneWidget);
  });

  testWidgets('gym: member strip, my gym, and the gym dashboard', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    expect(find.text('Power Zone'), findsOneWidget); // gym strip on the Train tab
    expect(find.text('1'), findsWidgets); // unread notification
    await t.tap(find.text('حسابي').last);
    await t.pumpAndSettle();
    await t.tap(find.text('الجيم بتاعي'));
    await t.pumpAndSettle();
    expect(find.text('فاضل 17 يوم'), findsOneWidget);
    expect(find.text('كود الدخول'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.text('لوحة الجيم'));
    await t.pumpAndSettle();
    expect(find.text('أعضاء سارين'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Hany Ramzy'), 200,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('Hany Ramzy'), findsOneWidget); // at risk
    await t.tap(find.text('الأعضاء').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Hany Ramzy'));
    await t.pumpAndSettle();
    expect(find.text('ABCD2345'), findsOneWidget);
    expect(find.text('تجميد'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.text('الباقات').last);
    await t.pumpAndSettle();
    expect(find.text('شهري'), findsOneWidget);
  });
}
