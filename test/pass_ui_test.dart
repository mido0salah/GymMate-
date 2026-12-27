import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/pass/pass.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const gymId = '22222222-2222-4222-8222-222222222222';

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

Future<List<String>> _pump(WidgetTester t, Widget home, Map<String, Object?> Function(String path) get) async {
  final writes = <String>[];
  final client = MockClient((req) async {
    if (req.method != 'GET') writes.add('${req.method} ${req.url.path} ${req.body}');
    final body = req.url.path == '/api/v1/me'
        ? {'id': uid, 'email': 'm@test.app', 'phone': null, 'country': 'EG', 'profile': {'displayName': 'Mona', 'language': 'ar'}, 'roles': []}
        : get(req.url.path);
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  });
  await t.pumpWidget(ProviderScope(
    overrides: [
      sessionProvider.overrideWith(_SignedIn.new),
      apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
    ],
    child: MaterialApp(home: home),
  ));
  await t.pumpAndSettle();
  return writes;
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('member sees credits, plans and partner gyms', (t) async {
    await _pump(t, const PassScreen(), (path) => {
          'plans': [{'id': 'p1', 'nameEn': 'Starter', 'nameAr': 'بداية', 'credits': 8, 'durationDays': 30, 'price': 499, 'status': 'active'}],
          'gyms': [{'gymId': gymId, 'name': 'Iron Temple', 'city': 'Cairo', 'creditsPerVisit': 3, 'branches': 2, 'photoUrl': null}],
          'creditsLeft': 5,
          'passes': [{'id': 's1', 'nameEn': 'Starter', 'nameAr': 'بداية', 'creditsTotal': 8, 'creditsUsed': 3, 'startsOn': '2026-12-01', 'endsOn': '2026-12-30'}],
          'visits': [{'id': 'v1', 'gymId': gymId, 'gymName': 'Iron Temple', 'branchName': 'Maadi', 'credits': 3, 'payout': 0, 'at': '2026-12-18T17:00:00Z', 'memberName': null}],
        });
    expect(find.text('5'), findsOneWidget);
    expect(find.text('بداية: 5 من 8 لحد 2026-12-30'), findsOneWidget);
    expect(find.text('499 ج.م'), findsOneWidget);
    expect(find.text('امسح كود الجيم وادخل'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Iron Temple · Maadi'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('3 كريدت'), findsOneWidget);
    expect(find.text('−3'), findsOneWidget);
  });

  testWidgets('a gym asks to join and then can pause', (t) async {
    var partner = <String, Object?>{};
    final writes = await _pump(t, const GymPassScreen(gymId: gymId), (path) => {
          'partner': partner.isEmpty ? null : partner,
          'verified': true,
          'stats': {'visits30d': 4, 'earned30d': 220, 'visitsToday': 1},
          'visits': [{'id': 'v1', 'gymId': gymId, 'gymName': 'Iron Temple', 'branchName': 'Maadi', 'credits': 3, 'payout': 55, 'at': '2026-12-18T17:00:00Z', 'memberName': 'Mona'}],
        });
    expect(find.text('مش مشترك'), findsOneWidget);
    expect(find.text('220 ج.م'), findsOneWidget);
    expect(find.text('Mona · Maadi'), findsOneWidget);
    await t.tap(find.text('اطلب الانضمام'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '60');
    partner = {'gymId': gymId, 'status': 'active', 'requestedPayout': 60, 'note': '', 'creditsPerVisit': 3, 'payoutPerVisit': 55, 'reviewNote': null};
    await t.tap(find.text('ابعت الطلب'));
    await t.pumpAndSettle();
    expect(writes.single, 'PUT /api/v1/gyms/$gymId/pass {"requestedPayout":60.0,"note":""}');
    expect(find.text('شريك شغال'), findsOneWidget);
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(writes.last, 'PUT /api/v1/gyms/$gymId/pass {"paused":true}');
  });

  testWidgets('a partner gym sets hours, a daily cap and closed days', (t) async {
    t.view.physicalSize = const Size(1080, 6000);
    addTearDown(t.view.resetPhysicalSize);
    final writes = await _pump(
      t,
      const GymPassScreen(gymId: gymId),
      (path) => {
        'partner': {
          'gymId': gymId,
          'gymName': 'Iron Temple',
          'city': 'Cairo',
          'status': 'active',
          'requestedPayout': 60,
          'note': '',
          'creditsPerVisit': 3,
          'payoutPerVisit': 55,
          'reviewNote': null,
          'approvedAt': '2026-12-01T10:00:00Z',
          'createdAt': '2026-12-01T10:00:00Z',
          'accessFrom': null,
          'accessTo': null,
          'dailyCapacity': null,
        },
        'verified': true,
        'blackouts': [
          {'date': '2027-01-07', 'reason': 'Christmas'},
        ],
        'stats': {'visits30d': 0, 'earned30d': 0, 'visitsToday': 0},
        'visits': [],
      },
    );
    expect(find.text('2027-01-07 · Christmas'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'من (HH:MM)'), '10:00');
    await t.enterText(find.widgetWithText(TextField, 'لحد (HH:MM)'), '16:00');
    await t.enterText(find.widgetWithText(TextField, 'أقصى عدد في اليوم'), '20');
    await t.tap(find.text('حفظ القواعد'));
    await t.pumpAndSettle();
    expect(writes.single, 'PUT /api/v1/gyms/$gymId/pass {"rules":{"accessFrom":"10:00","accessTo":"16:00","dailyCapacity":20}}');
    await t.tap(find.byTooltip('افتحه'));
    await t.pumpAndSettle();
    expect(writes.last, 'DELETE /api/v1/gyms/$gymId/pass/blackouts/2027-01-07 ');
  });

  testWidgets('members see a gym that is full today', (t) async {
    await _pump(
      t,
      const PassScreen(),
      (path) => {
        'plans': [],
        'gyms': [
          {
            'gymId': gymId,
            'name': 'Iron Temple',
            'city': 'Cairo',
            'creditsPerVisit': 3,
            'branches': 1,
            'photoUrl': null,
            'accessFrom': '10:00',
            'accessTo': '16:00',
            'closedToday': false,
            'spotsLeftToday': 0,
          },
        ],
        'creditsLeft': 5,
        'passes': [],
        'visits': [],
      },
    );
    expect(find.text('Cairo · 1 فرع · من 10:00 لـ 16:00 · الأماكن خلصت النهارده'), findsOneWidget);
  });
}
