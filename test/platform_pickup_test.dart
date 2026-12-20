import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/gym/pickup.dart';
import 'package:gymmate/platform/payments/payments.dart';
import 'package:gymmate/platform/shop/shop.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Gym pickup: the member picks a gym at checkout and sees the code; the desk
// receives the parcel and hands it over against the code.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};
final product = {
  'id': 'p1', 'sellerId': 's1', 'sellerName': 'Hossam Nutrition', 'sellerCity': 'Cairo', 'titleEn': 'Whey protein 2lb', 'titleAr': 'واي بروتين ٢ باوند',
  'description': '', 'category': 'protein', 'brand': '', 'price': 1500, 'stock': 10, 'inStock': true, 'status': 'active', 'shippingFee': 60, 'pickupFee': 0,
  'createdAt': '2026-12-14T01:00:00Z',
};
final pickup = {
  'gymId': 'g1', 'gymName': 'Iron Gym', 'branchId': 'b1', 'branchName': 'Zamalek', 'address': '26 July St', 'note': 'At reception', 'code': '482913', 'arrivedAt': null,
};
Map<String, dynamic> shopOrder(String status) => {
      'id': 'so1', 'orderId': 'o1', 'status': status, 'sellerId': 's1', 'sellerName': 'Hossam Nutrition', 'itemsTotal': 1500, 'shippingFee': 0, 'total': 1500,
      'fulfilment': 'gym_pickup', 'ship': {'name': 'Abo Salah', 'phone': '+201000000000', 'city': null, 'address': null}, 'tracking': null, 'pickup': pickup,
      'items': [{'productId': 'p1', 'title': 'Whey protein 2lb', 'unitPrice': 1500, 'quantity': 1}],
      'payment': {'status': status == 'awaiting_payment' ? 'pending' : 'paid', 'checkoutUrl': status == 'awaiting_payment' ? 'http://test/pay/o1' : null},
      'createdAt': '2026-12-14T01:00:00Z', 'shippedAt': null, 'deliveredAt': null,
    };
Map<String, dynamic> parcel(String status) => {
      'id': 'so1', 'status': status, 'branchId': 'b1', 'branchName': 'Zamalek', 'memberName': 'Abo Salah', 'memberPhoneEnd': '000', 'sellerName': 'Hossam Nutrition',
      'sellerPhone': '+201112223334', 'items': [{'title': 'Whey protein 2lb', 'quantity': 1}], 'tracking': null, 'gymShare': 60, 'locked': false,
      'createdAt': '2026-12-14T01:00:00Z', 'shippedAt': null, 'arrivedAt': status == 'shipped' ? null : '2026-12-15T10:00:00Z', 'collectedAt': null,
    };

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('member: collect at a gym instead of delivery, then see the code', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Map<String, dynamic>? checkoutBody;
    final client = MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/v1/shop/checkout') checkoutBody = jsonDecode(req.body) as Map<String, dynamic>;
      return _json(switch ((req.method, req.url.path)) {
        ('GET', '/api/v1/me') => me,
        ('GET', '/api/v1/shop/products') => {'items': [product], 'nextCursor': null},
        ('GET', '/api/v1/shop/pickup-points') => {
            'items': [
              {'branchId': 'b1', 'branchName': 'Zamalek', 'gymId': 'g1', 'gymName': 'Iron Gym', 'city': 'Cairo', 'address': '26 July St', 'note': 'At reception', 'mine': true, 'full': false},
            ],
          },
        ('POST', '/api/v1/shop/checkout') => shopOrder('awaiting_payment'),
        ('GET', '/api/v1/me/orders/o1') => {
            'id': 'o1', 'kind': 'shop', 'title': 'Hossam Nutrition', 'amount': 1500, 'currency': 'EGP', 'status': 'pending', 'provider': 'test', 'checkoutUrl': null,
            'failureReason': null, 'paidAt': null, 'refundedAt': null, 'createdAt': '2026-12-14T01:00:00Z', 'itemId': null, 'payeeType': 'seller', 'payeeId': 's1', 'delivered': false,
          },
        _ => {'items': []},
      });
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
        urlOpenerProvider.overrideWith((ref) => (uri) async => true),
      ],
      child: const MaterialApp(home: ShopScreen()),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('واي بروتين ٢ باوند'));
    await t.pumpAndSettle();
    expect(find.text('أو استلمه من الجيم ببلاش'), findsOneWidget);
    await t.tap(find.text('ضيف للسلة'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.shopping_cart_outlined));
    await t.pumpAndSettle();
    expect(find.text('1560 ج.م'), findsOneWidget);
    await t.tap(find.text('استلام من الجيم'));
    await t.pumpAndSettle();
    expect(find.text('ببلاش'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'المدينة'), findsNothing);
    // Pay stays off until a gym is picked.
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'ادفع 1500 ج.م')).onPressed, isNull);
    await t.tap(find.text('Iron Gym · Zamalek'));
    await t.pumpAndSettle();
    expect(find.textContaining('الجيم بتاعك'), findsOneWidget);
    await t.tap(find.text('ادفع 1500 ج.م'));
    await t.pump(const Duration(milliseconds: 300));
    expect(checkoutBody!['pickupBranchId'], 'b1');
    expect((checkoutBody!['ship'] as Map).containsKey('address'), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('member: the order shows where to collect and the code', (t) async {
    final client = MockClient((req) async => _json(switch ((req.method, req.url.path)) {
          ('GET', '/api/v1/me') => me,
          ('GET', '/api/v1/shop/orders') => {'items': [shopOrder('at_gym')], 'nextCursor': null},
          _ => {'items': []},
        }));
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: ShopOrdersScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.text('مستنيك في الجيم'), findsOneWidget);
    expect(find.text('استلام من Iron Gym · Zamalek'), findsOneWidget);
    expect(find.text('482913'), findsOneWidget);
    expect(find.text('طلبك وصل. وري الكود ده للريسبشن.'), findsOneWidget);
    expect(find.text('استلمت الطلب'), findsNothing);
  });

  testWidgets('desk: receive a parcel, then hand it over with the code', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    var status = 'shipped';
    final posts = <String, Object?>{};
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        posts[req.url.path] = req.body.isEmpty ? null : jsonDecode(req.body);
        if (req.url.path.endsWith('/arrived')) status = 'at_gym';
        if (req.url.path.endsWith('/collect')) status = 'delivered';
        return _json(parcel(status));
      }
      final view = req.url.queryParameters['view'];
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/gyms/g1/pickup' => {
            'verified': true, 'sharePercent': 4, 'waiting': status == 'at_gym' ? 1 : 0, 'incoming': status == 'shipped' ? 1 : 0, 'earned30d': 60, 'earnedTotal': 60,
            'points': [{'branchId': 'b1', 'branchName': 'Zamalek', 'enabled': true, 'capacity': 30, 'note': '', 'open': 1}],
          },
        '/api/v1/gyms/g1/pickup/parcels' => {
            'items': [
              if ((view == 'incoming' && status == 'shipped') || (view == 'waiting' && status == 'at_gym') || (view == 'done' && status == 'delivered')) parcel(status),
            ],
          },
        _ => {'items': []},
      });
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: MaterialApp(home: PickupScreen(gym: GymInfo({'id': 'g1', 'name': 'Iron Gym'}))),
    ));
    await t.pumpAndSettle();
    expect(find.text('مفيش طلبات مستنية أصحابها.'), findsOneWidget);
    await t.tap(find.text('جاي (1)'));
    await t.pumpAndSettle();
    expect(find.text('في الطريق للجيم'), findsOneWidget);
    await t.tap(find.text('وصل الجيم'));
    await t.pumpAndSettle();
    expect(posts.keys, contains('/api/v1/gyms/g1/pickup/parcels/so1/arrived'));
    await t.tap(find.text('مستني الاستلام (1)'));
    await t.pumpAndSettle();
    expect(find.textContaining('نصيب الجيم 60 ج.م'), findsOneWidget);
    await t.tap(find.text('سلّم للعضو'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '482913');
    await t.tap(find.widgetWithText(FilledButton, 'سلّم'));
    await t.pumpAndSettle();
    expect(posts['/api/v1/gyms/g1/pickup/parcels/so1/collect'], {'code': '482913'});
  });
}
