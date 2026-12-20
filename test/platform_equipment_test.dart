import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/gym/equipment.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Gym equipment: the desk sees what's broken and reports a fault.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid,
  'email': 'desk@test.app',
  'phone': null,
  'country': 'EG',
  'profile': {'displayName': 'Desk', 'language': 'ar'},
  'roles': [
    {'role': 'receptionist', 'gymId': 'g1', 'branchId': 'b1'},
  ],
};
Map<String, dynamic> item(String id, String name, String status, {bool due = false}) => {
  'id': id,
  'branchId': 'b1',
  'branchName': 'Maadi',
  'name': name,
  'kind': 'machine',
  'quantity': 1,
  'status': status,
  'issue': status == 'out_of_order' ? 'Cable snapped' : '',
  'reportedAt': null,
  'reportedByName': null,
  'serviceEveryDays': due ? 30 : null,
  'lastServicedOn': null,
  'nextServiceOn': due ? '2026-12-22' : null,
  'serviceDue': due,
  'note': '',
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'gym'}));

  testWidgets('the desk sees broken equipment and reports a fault', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    String? reported;
    Map<String, dynamic>? body;
    final client = MockClient((req) async {
      if (req.method == 'POST') {
        reported = req.url.path;
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return _json(item('e2', 'Leg press', 'out_of_order'));
      }
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/gyms/g1/equipment' => {
          'items': [item('e1', 'Cable cross', 'out_of_order'), item('e2', 'Leg press', 'working', due: true)],
          'outOfOrder': 1,
          'serviceDue': 1,
          'canManage': false,
        },
        _ => {'items': []},
      });
    });
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_SignedIn.new),
          apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
        ],
        child: MaterialApp(home: EquipmentScreen(gym: GymInfo({'id': 'g1', 'name': 'Iron Gym'}))),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('1 عطلان'), findsOneWidget);
    expect(find.text('1 محتاج صيانة'), findsOneWidget);
    expect(find.textContaining('عطلان: Cable snapped'), findsOneWidget);
    expect(find.text('جهاز جديد'), findsNothing);

    await t.tap(find.byType(PopupMenuButton<String>).last);
    await t.pumpAndSettle();
    expect(find.text('تعديل'), findsNothing);
    await t.tap(find.text('بلّغ عن عطل'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Seat is loose');
    await t.tap(find.text('بلّغ'));
    await t.pumpAndSettle();
    expect(reported, '/api/v1/gyms/g1/equipment/e2/report');
    expect(body, {'issue': 'Seat is loose'});
  });
}
