import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/admin/simulation.dart';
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

Map<String, Object?> _result(num revenue) => {
  'totalMembers': 3000,
  'activeMembers': 1500,
  'gmv': 170000,
  'revenue': revenue,
  'revenueBySource': {'saas': 10000, 'premium': 15000, 'coaching': 3750, 'marketplace': 6000, 'pass': 20000},
  'gmvBySource': {'saas': 10000, 'premium': 15000, 'coaching': 30000, 'marketplace': 75000, 'pass': 40000},
  'costs': {'paymentFees': 4000, 'ai': 3000, 'support': 2000, 'infrastructure': 5000},
  'partners': {'gymsTotal': 22250, 'perGym': 2225, 'coachReferrals': 750, 'pickups': 1500, 'passVisits': 20000, 'coachesNet': 25500, 'merchantsNet': 67500},
  'grossProfit': 42750,
  'grossMarginPct': 78.1,
  'contribution': 40750,
  'contributionMarginPct': 74.4,
  'revenuePerActiveMember': 36.5,
  'annualRevenue': 657000,
};

const _defaults = {
  'gyms': 10,
  'membersPerGym': 300,
  'activationRate': 0.5,
  'saasPricePerGym': 1000,
  'premiumConversion': 0.1,
  'premiumPrice': 100,
  'coachingConversion': 0.02,
  'avgCoachingValue': 1000,
  'coachCommission': 0.15,
  'coachGymShare': 0.05,
  'coachReferredShare': 0.5,
  'marketplaceBuyerRate': 0.1,
  'avgOrderValue': 500,
  'shopCommission': 0.1,
  'pickupShare': 0.04,
  'pickupRate': 0.5,
  'passSubscribers': 100,
  'passPrice': 400,
  'passVisitsPerSubscriber': 4,
  'passPayoutPerVisit': 50,
  'aiCostPerActiveMember': 2,
  'paymentFeeRate': 0.025,
  'supportCostPerGym': 200,
  'infraCostMonthly': 5000,
};

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('admins change assumptions and recalculate', (t) async {
    t.view.physicalSize = const Size(1080, 20000);
    addTearDown(t.view.resetPhysicalSize);
    final writes = await _pump(
      t,
      const Scaffold(body: SimulationScreen()),
      (path) => path == '/api/v1/admin/simulation'
          ? {
              'defaults': _defaults,
              'result': _result(54750),
              'last30Days': {'activeGyms': 10, 'activeMembers': 3000, 'membersWithApp': 1500, 'premiumMembers': 150, 'passHolders': 100},
              'scenarios': [],
            }
          : _result(99999),
    );
    expect(find.text('54750 ج.م'), findsOneWidget);
    expect(find.text('هامش المساهمة (74.4%)'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'نسبة اللي بيستخدموا التطبيق %'), findsOneWidget);
    expect(find.text('50'), findsWidgets); // 0.5 shows as 50%
    await t.enterText(find.widgetWithText(TextField, 'عدد الجيمات'), '20');
    await t.tap(find.text('احسب'));
    await t.pumpAndSettle();
    expect(writes.single, startsWith('POST /api/v1/admin/simulation/run {"gyms":20,"membersPerGym":300,"activationRate":0.5,'));
    expect(find.text('99999 ج.م'), findsOneWidget);
  });
}
