import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/gym/finance.dart';
import 'package:gymmate/platform/gym/rewards.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Points: the member sees their balance and code; the desk takes points off a renewal.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid,
  'email': 'me@test.app',
  'phone': null,
  'country': 'EG',
  'profile': {'displayName': 'Hany', 'language': 'ar'},
  'roles': [
    {'role': 'gym_owner', 'gymId': 'g1', 'branchId': null},
  ],
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

Future<void> _pump(WidgetTester t, MockClient client, Widget home) async {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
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
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('member: balance, what it is worth, and the code to share', (t) async {
    final client = MockClient(
      (req) async => _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/me/gyms/m1/rewards' => {
          'enabled': true,
          'gymName': 'Iron Gym',
          'balance': 310,
          'worth': 155,
          'code': 'K7PX2M',
          'rules': {'pointsPerVisit': 10, 'referrerPoints': 300, 'friendPoints': 100, 'pointValue': 0.5, 'maxRedeemPct': 20, 'minRedeem': 50},
          'friends': {'joined': 1, 'waiting': 2},
          'history': [
            {'id': 'p1', 'kind': 'referral', 'points': 300, 'note': '', 'createdAt': '2026-12-20T10:00:00Z'},
          ],
        },
        _ => {'items': []},
      }),
    );
    await _pump(t, client, MyRewardsScreen(gym: MyGym({'memberId': 'm1', 'gymId': 'g1', 'gymName': 'Iron Gym'})));
    expect(find.text('310'), findsOneWidget);
    expect(find.textContaining('155 ج.م'), findsOneWidget);
    expect(find.text('K7PX2M'), findsOneWidget);
    expect(find.textContaining('1 اشتركوا'), findsOneWidget);
    expect(find.text('+300'), findsOneWidget);
  });

  testWidgets('desk: points come off the renewal and are sent with the sale', (t) async {
    Map<String, dynamic>? sold;
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        sold = jsonDecode(req.body) as Map<String, dynamic>;
        return _json({'id': 'ms1', 'paymentId': null}, 201);
      }
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/gyms/g1/members/m1/points' => {'enabled': true, 'balance': 310, 'worth': 155, 'minRedeem': 50, 'maxRedeemPct': 20, 'pointValue': 0.5, 'referredBy': null, 'history': []},
        '/api/v1/gyms/g1/plans' => {
          'items': [
            {'id': 'pl1', 'nameAr': 'شهري', 'nameEn': 'Monthly', 'durationDays': 30, 'price': 600, 'maxFreezeDays': 0, 'visitLimit': null, 'status': 'active'},
          ],
        },
        _ => {'items': []},
      });
    });
    await _pump(t, client, SaleScreen(gym: GymInfo({'id': 'g1', 'name': 'Iron Gym', 'currency': 'EGP'}), memberId: 'm1', memberName: 'Hany'));
    await t.tap(find.text('شهري'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('استخدم نقاط العضو'));
    await t.pumpAndSettle();
    // 20% of 600 = 120 = 240 points.
    expect(find.text('بالنقاط (240 نقطة)'), findsOneWidget);
    expect(find.text('480 ج.م'), findsWidgets);
    await t.scrollUntilVisible(find.byType(FilledButton).last, 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byType(FilledButton).last);
    await t.pumpAndSettle();
    expect(sold?['redeemPoints'], 240);
    expect(sold?['amountPaid'], 480);
  });
}
