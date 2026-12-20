import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/gym/pt_file.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The PT client file: one place for the member's assessments, packages,
// sessions and renewal, and the coach's desk of clients and what they need.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid,
  'email': 'coach@test.app',
  'phone': null,
  'country': 'EG',
  'profile': {'displayName': 'Coach Ali', 'language': 'ar'},
  'roles': [
    {'role': 'gym_coach', 'gymId': 'g1', 'branchId': null},
  ],
};
final file = {
  'member': {'id': 'm1', 'name': 'Abo Salah', 'phone': '+201000000000', 'memberSince': '2026-01-10T00:00:00Z', 'usesApp': true, 'appWorkouts30d': 9},
  'goals': 'Lose 8 kg before summer',
  'injuries': 'Left knee',
  'initial': {'id': 'a1', 'kind': 'initial', 'takenOn': '2026-10-01', 'weightKg': 96, 'bodyFatPct': 28, 'muscleKg': null, 'waistCm': 104, 'notes': ''},
  'latest': {'id': 'a2', 'kind': 'check', 'takenOn': '2026-12-01', 'weightKg': 91.5, 'bodyFatPct': 25, 'muscleKg': null, 'waistCm': 99, 'notes': 'Good progress'},
  'change': {'weightKg': -4.5, 'bodyFatPct': -3, 'muscleKg': null, 'waistCm': -5},
  'assessments': [
    {'id': 'a2', 'kind': 'check', 'takenOn': '2026-12-01', 'weightKg': 91.5, 'bodyFatPct': 25, 'muscleKg': null, 'waistCm': 99, 'notes': 'Good progress'},
    {'id': 'a1', 'kind': 'initial', 'takenOn': '2026-10-01', 'weightKg': 96, 'bodyFatPct': 28, 'muscleKg': null, 'waistCm': 104, 'notes': ''},
  ],
  'packages': [
    {
      'id': 's1',
      'nameAr': '١٢ جلسة',
      'nameEn': '12 sessions',
      'status': 'active',
      'startsOn': '2026-11-20',
      'endsOn': '2026-12-25',
      'sessionsTotal': 12,
      'sessionsUsed': 11,
      'coachName': 'Coach Ali',
      'coachEarned': 330,
      'price': null,
      'paid': null,
      'balance': null,
      'sessions': [
        {'id': 'x1', 'scheduledAt': '2026-12-18T16:00:00Z', 'status': 'done', 'note': ''},
      ],
    },
  ],
  'renewal': {'endsOn': '2026-12-25', 'sessionsLeft': 1, 'due': true},
  'payments': null,
  'canEdit': true,
  'seesMoney': false,
};
final desk = {
  'activeClients': 1,
  'sessionsThisWeek': 3,
  'doneThisMonth': 8,
  'earnedThisMonth': 1200,
  'clients': [
    {
      'memberId': 'm1',
      'name': 'Abo Salah',
      'sessionsLeft': 1,
      'endsOn': '2026-12-25',
      'needs': ['renewal', 'no_upcoming'],
    },
  ],
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'gym'}));

  testWidgets('coach desk shows what each client needs and opens their file; a new assessment is posted', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Map<String, dynamic>? posted;
    final client = MockClient((req) async {
      if (req.method == 'POST') posted = jsonDecode(req.body) as Map<String, dynamic>;
      return _json(switch ((req.method, req.url.path)) {
        ('GET', '/api/v1/me') => me,
        ('GET', '/api/v1/gyms/g1/pt/my-desk') => desk,
        ('GET', '/api/v1/gyms/g1/members/m1/pt-file') => file,
        ('POST', '/api/v1/gyms/g1/members/m1/pt-file/assessments') => {'id': 'a3'},
        _ => {'items': []},
      }, req.method == 'POST' ? 201 : 200);
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_SignedIn.new),
          apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
        ],
        child: MaterialApp(home: CoachDeskScreen(gym: GymInfo({'id': 'g1', 'name': 'Iron Gym'}))),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Abo Salah'), findsOneWidget);
    expect(find.text('قرب يجدد'), findsOneWidget);
    expect(find.text('مفيش جلسة محجوزة'), findsOneWidget);

    await t.tap(find.text('Abo Salah'));
    await t.pumpAndSettle();
    expect(find.textContaining('وقت التجديد'), findsOneWidget);
    expect(find.text('Lose 8 kg before summer'), findsOneWidget);
    expect(find.text('-4.5 من البداية'), findsOneWidget);
    await t.scrollUntilVisible(find.textContaining('نصيب الكوتش'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('نصيب الكوتش'), findsOneWidget);
    expect(find.text('المدفوعات'), findsNothing);

    await t.tap(find.text('قياس جديد'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'الوزن (كجم)'), '90');
    await t.enterText(find.widgetWithText(TextField, 'النبض وقت الراحة'), '62');
    await t.scrollUntilVisible(
      find.widgetWithText(FilledButton, 'حفظ'),
      200,
      scrollable: find.descendant(of: find.byType(AssessmentScreen), matching: find.byType(Scrollable)).first,
    );
    await t.tap(find.widgetWithText(FilledButton, 'حفظ'));
    await t.pumpAndSettle();
    expect(posted?['kind'], 'check');
    expect(posted?['weightKg'], 90);
    expect(posted?['restingHr'], 62);
    expect(posted?.containsKey('waistCm'), isFalse);
  });
}
