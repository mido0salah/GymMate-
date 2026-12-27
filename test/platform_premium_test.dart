import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/payments/payments.dart';
import 'package:gymmate/platform/premium/premium.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// GymMate Premium: the offer, and checkout without an item.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid,
  'email': 'me@test.app',
  'phone': null,
  'country': 'EG',
  'profile': {'displayName': 'Mona', 'language': 'ar'},
  'roles': [
    {'role': 'member', 'gymId': null, 'branchId': null},
  ],
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('shows the limits and buys Premium with no item id', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Map<String, dynamic>? checkout;
    final client = MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/v1/checkout') {
        checkout = jsonDecode(req.body) as Map<String, dynamic>;
        return _json({
          'id': 'o1',
          'kind': 'premium',
          'title': 'GymMate Premium · 30 days',
          'amount': 99,
          'currency': 'EGP',
          'status': 'pending',
          'provider': 'test',
          'checkoutUrl': 'http://test/pay/o1',
          'failureReason': null,
          'paidAt': null,
          'refundedAt': null,
          'createdAt': '2026-12-27T10:00:00Z',
          'itemId': null,
          'payeeType': 'platform',
          'payeeId': '00000000-0000-0000-0000-000000000000',
          'delivered': false,
        }, 201);
      }
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/me/premium' => {'available': true, 'price': 99, 'days': 30, 'activeUntil': null, 'aiDailyLimit': 40, 'freeAiDailyLimit': 10},
        _ => {'items': []},
      });
    });
    Uri? opened;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_SignedIn.new),
          apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
          urlOpenerProvider.overrideWith(
            (ref) => (uri) async {
              opened = uri;
              return true;
            },
          ),
        ],
        child: const MaterialApp(home: PremiumScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('مجاناً: 10 مرة'), findsOneWidget);
    expect(find.textContaining('Premium: 40 مرة'), findsOneWidget);
    await t.tap(find.text('اشترك 30 يوم بـ 99 ج.م'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(checkout?['kind'], 'premium');
    expect(checkout?.containsKey('itemId'), isFalse);
    expect(opened.toString(), 'http://test/pay/o1');
    await t.pumpWidget(const SizedBox());
  });
}
