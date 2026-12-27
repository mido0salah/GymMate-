import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/gym/reward_flags.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

Future<List<String>> _pump(WidgetTester t, Widget home, Map<String, Object?> Function(String path) get) async {
  final writes = <String>[];
  final client = MockClient((req) async {
    if (req.method != 'GET') writes.add('${req.method} ${req.url.path} ${req.body}');
    final body = req.url.path == '/api/v1/me'
        ? {
            'id': uid,
            'email': 'm@test.app',
            'phone': null,
            'country': 'EG',
            'profile': {'displayName': 'Mona', 'language': 'ar'},
            'roles': [],
          }
        : get(req.url.path);
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: MaterialApp(home: home),
    ),
  );
  await t.pumpAndSettle();
  return writes;
}

const gymId = '66666666-6666-4666-8666-666666666666';

Map<String, Object?> _flag(String key, String kind, String severity, List<String> names, {Map<String, Object?>? staff, int? count, int? points, Map<String, Object?>? review}) => {
  'key': key,
  'gymId': gymId,
  'gymName': 'Iron Temple',
  'kind': kind,
  'severity': severity,
  'at': '2026-12-27T10:00:00Z',
  'members': [
    for (final n in names) {'id': n, 'name': n},
  ],
  'staff': staff,
  'count': count,
  'points': points,
  'review': review,
};

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('a gym manager sees alerts in plain words and marks one as fraud', (t) async {
    final writes = await _pump(
      t,
      const Scaffold(
        body: SingleChildScrollView(child: RewardFlagsSection(gymId: gymId)),
      ),
      (path) => {
        'items': [
          _flag('same_contact:1', 'same_contact', 'high', ['Ali', 'Ali Again']),
          _flag('burst:2', 'burst', 'medium', ['Hossam'], count: 5),
          _flag('self_adjust:3', 'self_adjust', 'high', ['Khaled'], staff: {'id': 'u', 'name': 'Cashier Khaled'}, points: 200, review: {'outcome': 'ok', 'note': '', 'at': '2026-12-27T11:00:00Z'}),
        ],
      },
    );
    expect(find.text('تنبيهات (2)'), findsOneWidget);
    expect(find.text('Ali جاب Ali Again وليهم نفس رقم التليفون أو الرقم القومي'), findsOneWidget);
    expect(find.text('Hossam جاب 5 أصحاب في أسبوع واحد'), findsOneWidget);
    expect(find.text('اتراجع: تمام'), findsOneWidget);
    await t.tap(find.text('احتيال').first);
    await t.pumpAndSettle();
    expect(writes, ['POST /api/v1/gyms/$gymId/rewards/flags/review {"key":"same_contact:1","outcome":"fraud"}']);
  });

  testWidgets('GymMate staff see open alerts from every gym', (t) async {
    final writes = await _pump(
      t,
      const Scaffold(body: AdminRewardFlags()),
      (path) => {
        'items': [
          _flag('staff_adjust:4', 'staff_adjust', 'medium', ['A', 'B'], staff: {'id': 'u', 'name': 'Cashier Khaled'}, count: 2, points: 1100),
        ],
      },
    );
    expect(find.text('Iron Temple'), findsOneWidget);
    expect(find.text('Cashier Khaled ضاف 1100 نقطة بإيده في شهر (2 مرة)'), findsOneWidget);
    await t.tap(find.text('تمام'));
    await t.pumpAndSettle();
    expect(writes, ['POST /api/v1/admin/rewards/flags/review {"gymId":"$gymId","key":"staff_adjust:4","outcome":"ok"}']);
  });
}
