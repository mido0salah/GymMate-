import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/payments/payments.dart';
import 'package:gymmate/platform/shop/shop.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};
final product = {
  'id': 'p1', 'sellerId': 's1', 'sellerName': 'Hossam Nutrition', 'sellerCity': 'Cairo', 'titleEn': 'Whey protein 2lb', 'titleAr': 'واي بروتين ٢ باوند',
  'description': 'Unflavoured', 'category': 'protein', 'brand': 'Optimum', 'price': 1500, 'stock': 10, 'inStock': true, 'status': 'active', 'shippingFee': 60,
  'createdAt': '2026-12-14T01:00:00Z',
};
Map<String, dynamic> shopOrder(String status, String pay) => {
      'id': 'so1', 'orderId': 'o1', 'status': status, 'sellerId': 's1', 'sellerName': 'Hossam Nutrition', 'itemsTotal': 3000, 'shippingFee': 60, 'total': 3060,
      'ship': {'name': 'Abo Salah', 'phone': '+201000000000', 'city': 'Cairo', 'address': '1 Tahrir St'}, 'tracking': null,
      'items': [{'productId': 'p1', 'title': 'Whey protein 2lb', 'unitPrice': 1500, 'quantity': 2}],
      'payment': {'status': pay, 'checkoutUrl': pay == 'pending' ? 'http://test/pay/o1' : null}, 'createdAt': '2026-12-14T01:00:00Z', 'shippedAt': null, 'deliveredAt': null,
    };
Map<String, dynamic> order(String status) => {
      'id': 'o1', 'kind': 'shop', 'title': 'Hossam Nutrition', 'amount': 3060, 'currency': 'EGP', 'status': status, 'provider': 'test', 'checkoutUrl': null,
      'failureReason': null, 'paidAt': null, 'refundedAt': null, 'createdAt': '2026-12-14T01:00:00Z', 'itemId': null, 'payeeType': 'seller', 'payeeId': 's1', 'delivered': status == 'paid',
    };

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('shop: add to cart, checkout, pay, see the order', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final opened = <Uri>[];
    Map<String, dynamic>? checkoutBody;
    var polls = 0;
    final client = MockClient((req) async {
      Object? body = switch ((req.method, req.url.path)) {
        ('GET', '/api/v1/me') => me,
        ('GET', '/api/v1/shop/products') => {'items': [product], 'nextCursor': null},
        ('POST', '/api/v1/shop/checkout') => shopOrder('awaiting_payment', 'pending'),
        ('GET', '/api/v1/me/orders/o1') => order(++polls >= 2 ? 'paid' : 'pending'),
        ('GET', '/api/v1/shop/orders') => {'items': [shopOrder('paid', 'paid')], 'nextCursor': null},
        _ => {'items': []},
      };
      if (req.method == 'POST') checkoutBody = jsonDecode(req.body) as Map<String, dynamic>;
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
      child: const MaterialApp(home: ShopScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.text('واي بروتين ٢ باوند'), findsOneWidget);
    await t.tap(find.text('واي بروتين ٢ باوند'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.add));
    await t.tap(find.text('ضيف للسلة'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.shopping_cart_outlined));
    await t.pumpAndSettle();
    expect(find.text('3060 ج.م'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'المدينة'), 'Cairo');
    await t.enterText(find.widgetWithText(TextField, 'العنوان بالتفصيل'), '1 Tahrir St');
    await t.tap(find.text('ادفع 3060 ج.م'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
    expect(checkoutBody!['items'], [{'productId': 'p1', 'quantity': 2}]);
    expect((checkoutBody!['ship'] as Map)['city'], 'Cairo');
    expect(opened.single.toString(), 'http://test/pay/o1');
    await t.pump(const Duration(seconds: 3));
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(find.text('تم الدفع'), findsOneWidget);
    await t.tap(find.text('تمام'));
    await t.pumpAndSettle();
    expect(find.byType(ShopOrdersScreen), findsOneWidget);
    expect(find.textContaining('Hossam Nutrition'), findsWidgets);
  });
}
