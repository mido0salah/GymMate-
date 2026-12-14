import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/payments/payments.dart';
import 'package:gymmate/platform/screens/coaching_tab.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const coachId = '22222222-2222-4222-8222-222222222222';
final coach = {
  'userId': coachId, 'displayName': 'Karim Samir', 'headline': 'Strength coach', 'bio': 'x' * 60, 'specialties': ['strength'], 'languages': ['ar'],
  'modes': ['online'], 'yearsExperience': 10, 'city': 'Cairo', 'status': 'published', 'verified': true, 'ratingAvg': 0, 'ratingCount': 0, 'maxClients': 50,
};
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};
Map<String, dynamic> order(String status) => {
      'id': 'o1', 'kind': 'coach_package', 'title': 'Monthly strength coaching · Karim Samir', 'amount': 1200, 'currency': 'EGP', 'status': status, 'provider': 'test',
      'checkoutUrl': status == 'pending' ? 'http://test/pay/o1' : null, 'failureReason': null, 'paidAt': null, 'refundedAt': null, 'createdAt': '2026-12-14T01:00:00Z',
      'itemId': 'pk1', 'payeeType': 'coach', 'payeeId': coachId, 'delivered': status == 'paid',
    };

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('buying a coach package: checkout, payment page, confirmed', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final opened = <Uri>[];
    Map<String, dynamic>? checkoutBody;
    var polls = 0;
    final client = MockClient((req) async {
      Object? body = switch ((req.method, req.url.path)) {
        ('GET', '/api/v1/me') => me,
        ('GET', '/api/v1/coaches/$coachId/packages') => {
            'paymentsEnabled': true,
            'items': [{'id': 'pk1', 'coachUserId': coachId, 'titleEn': 'Monthly strength coaching', 'titleAr': 'متابعة قوة شهرية', 'description': 'Program + chat', 'mode': 'online', 'durationDays': 30, 'price': 1200, 'status': 'active'}],
          },
        ('POST', '/api/v1/checkout') => order('pending'),
        ('GET', '/api/v1/me/orders/o1') => order(++polls >= 2 ? 'paid' : 'pending'),
        _ => null,
      };
      if (req.method == 'POST' && req.url.path == '/api/v1/checkout') checkoutBody = jsonDecode(req.body) as Map<String, dynamic>;
      if (body == null) return http.Response(jsonEncode({'items': []}), 200, headers: {'content-type': 'application/json'});
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
        urlOpenerProvider.overrideWith((ref) => (uri) async {
              opened.add(uri);
              return true;
            }),
      ],
      child: MaterialApp(home: CoachDetailScreen(coach: CoachProfile(coach))),
    ));
    await t.pumpAndSettle();
    expect(find.text('متابعة قوة شهرية'), findsOneWidget);
    expect(find.text('1200 ج.م'), findsOneWidget);
    await t.tap(find.text('اشترك وادفع'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
    expect(checkoutBody, containsPair('kind', 'coach_package'));
    expect(checkoutBody, containsPair('itemId', 'pk1'));
    expect((checkoutBody!['idempotencyKey'] as String).length, greaterThanOrEqualTo(8));
    expect(opened.single.toString(), 'http://test/pay/o1');
    expect(find.text('مستنيين الدفع'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(find.text('تم الدفع'), findsOneWidget);
    expect(find.text('اشتراكك اتفعّل.'), findsOneWidget);
    await t.tap(find.text('تمام'));
    await t.pumpAndSettle();
    expect(find.byType(CoachDetailScreen), findsNothing);
  });

  testWidgets('wallet shows balances and the withdraw rule', (t) async {
    final client = MockClient((req) async {
      final body = switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/coach/wallet' => {
            'available': 850, 'pending': 1020, 'lifetimeSales': 1870, 'holdDays': 7, 'openPayout': null,
            'entries': [{'id': '1', 'kind': 'sale', 'amount': 1020, 'title': 'Monthly strength coaching · Mona', 'availableAt': '2099-01-01T00:00:00Z', 'createdAt': '2026-12-14T01:00:00Z'}],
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
      child: const MaterialApp(home: WalletScreen(account: 'coach')),
    ));
    await t.pumpAndSettle();
    expect(find.text('850 ج.م'), findsOneWidget);
    expect(find.text('1020 ج.م'), findsWidgets);
    expect(find.text('اسحب الأرباح'), findsOneWidget);
    await t.tap(find.text('اسحب الأرباح'));
    await t.pumpAndSettle();
    expect(find.text('InstaPay'), findsOneWidget);
  });

  test('order model', () {
    final o = Order(order('failed'));
    expect(o.isFinal, isTrue);
    expect(o.checkoutUrl, isNull);
    expect(Order(order('pending')).isFinal, isFalse);
  });
}
