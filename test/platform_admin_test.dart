import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/admin/admin_console.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid, 'email': 'rana@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Rana', 'language': 'ar'},
  'roles': [{'role': 'super_admin', 'gymId': null, 'branchId': null}],
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('admins verify new gyms', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final posts = <String>[];
    var pending = true;
    final client = MockClient((req) async {
      if (req.method != 'GET') {
        posts.add('${req.method} ${req.url.path} ${req.body}');
        pending = false;
      }
      final body = switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/admin/finance/summary' => {'today': '2026-12-14', 'salesMonth': 0, 'commissionMonth': 0, 'refundsMonth': 0, 'owedToPayees': 0, 'openPayouts': 0},
        '/api/v1/admin/gyms' => {
            'items': [
              if (pending)
                {'id': 'g1', 'name': 'Iron House', 'city': 'Alexandria', 'ownerName': 'Hany', 'ownerContact': '+201000000000', 'branches': 2, 'createdAt': '2026-12-16T10:00:00Z', 'verificationStatus': 'pending'},
            ],
          },
        _ => {'items': []},
      };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: AdminConsole()),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('الجيمات').last);
    await t.pumpAndSettle();
    expect(find.text('Iron House · Alexandria'), findsOneWidget);
    await t.tap(find.byTooltip('وثّق'));
    await t.pumpAndSettle();
    expect(posts.single, 'POST /api/v1/admin/gyms/g1/verification {"status":"verified"}');
    expect(find.text('مفيش جيمات مستنية توثيق'), findsOneWidget);
  });

  testWidgets('admin console on a wide screen: overview, reports, flags', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final posts = <String>[];
    var reportOpen = true;
    var communityOn = false;
    final client = MockClient((req) async {
      if (req.method != 'GET') posts.add('${req.method} ${req.url.path} ${req.body}');
      if (req.url.path.endsWith('/resolve')) reportOpen = false;
      if (req.url.path == '/api/v1/admin/feature-flags/community') communityOn = (jsonDecode(req.body) as Map)['enabled'] as bool;
      final body = switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/admin/metrics' => {
            'users': {'total': 1200, 'new7d': 85, 'new30d': 300, 'active7d': 410, 'active30d': 700},
            'activity30d': {'workouts': 5200, 'checkIns': 3100, 'foodLogs': 9000, 'aiRequests': 400},
            'gyms': {'active': 12, 'verified': 9, 'pendingVerification': 3, 'linkedMembers': 640},
            'coaches': {'published': 40, 'activeClients': 260},
            'money30d': {'gmv': 98000, 'commission': 14700, 'coachSales': 60000, 'gymSales': 38000, 'shopSales': 12000},
            'signupsByDay': [for (var i = 0; i < 14; i++) {'date': '2026-12-${(i + 1).toString().padLeft(2, '0')}', 'users': i}],
          },
        '/api/v1/admin/finance/summary' => {'today': '2026-12-14', 'salesMonth': 12500, 'commissionMonth': 1800, 'refundsMonth': 0, 'owedToPayees': 9000, 'openPayouts': 1},
        '/api/v1/admin/reports' => {
            'items': [
              if (reportOpen)
                {'id': 'r1', 'targetType': 'post', 'targetId': 'p1', 'reason': 'dangerous_advice', 'note': '', 'status': 'open', 'reports': 3, 'reporterName': 'Omar', 'preview': 'DM me for cheap steroids', 'targetStatus': 'hidden', 'authorId': 'u2', 'createdAt': '2026-12-14T01:00:00Z'},
            ],
          },
        '/api/v1/admin/feature-flags' => {
            'items': [{'key': 'community', 'description': 'Community feed', 'enabled': communityOn, 'rules': []}],
          },
        _ => {'items': []},
      };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: AdminConsole()),
    ));
    await t.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('12500 ج.م'), findsOneWidget);
    await t.scrollUntilVisible(find.text('1200'), 200, scrollable: find.byType(Scrollable).at(1));
    expect(find.text('أرقام المنصة (آخر 30 يوم)'), findsOneWidget);
    expect(find.text('5200'), findsOneWidget);

    await t.tap(find.text('البلاغات').last);
    await t.pumpAndSettle();
    expect(find.text('DM me for cheap steroids'), findsOneWidget);
    expect(find.text('مستخبي تلقائياً'), findsOneWidget);
    await t.tap(find.text('شيله'));
    await t.pumpAndSettle();
    expect(posts.single, 'POST /api/v1/admin/reports/r1/resolve {"action":"remove"}');
    expect(find.text('مفيش بلاغات مفتوحة 🎉'), findsOneWidget);

    await t.pump(const Duration(seconds: 5)); // let the toast go
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('المميزات').last);
    await t.pumpAndSettle();
    await t.tap(find.text('المميزات').last);
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(posts.last, 'PUT /api/v1/admin/feature-flags/community {"description":"Community feed","enabled":true,"rules":[]}');
    expect(t.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('phone layout uses a drawer', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final client = MockClient((req) async => http.Response(jsonEncode(req.url.path == '/api/v1/me' ? me : {'items': []}), 200, headers: {'content-type': 'application/json'}));
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: AdminConsole()),
    ));
    await t.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    await t.tap(find.byTooltip('Open navigation menu'));
    await t.pumpAndSettle();
    await t.tap(find.text('التحويلات'));
    await t.pumpAndSettle();
    expect(find.text('مفيش طلبات سحب'), findsOneWidget);
  });
}
