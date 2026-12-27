import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/api/models.dart';
import 'package:gymmate/platform/coach/coach_partners.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Comparing coaches side by side, and the gym recommending coaches to its members.

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid,
  'email': 'me@test.app',
  'phone': null,
  'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [
    {'role': 'gym_owner', 'gymId': 'g1', 'branchId': null},
  ],
};
Map<String, dynamic> coach(String id, String name, {num rating = 0, int count = 0, int years = 3}) => {
  'userId': id,
  'displayName': name,
  'headline': '',
  'bio': '',
  'specialties': ['fat_loss'],
  'languages': ['ar'],
  'modes': ['online'],
  'yearsExperience': years,
  'city': 'Cairo',
  'status': 'published',
  'verified': false,
  'ratingAvg': rating,
  'ratingCount': count,
  'maxClients': 10,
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

  testWidgets('compare: price per month, rating and the gym pick side by side', (t) async {
    String? asked;
    final client = MockClient((req) async {
      if (req.url.path == '/api/v1/coaches/compare') asked = req.url.queryParameters['ids'];
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/coaches/compare' => {
          'items': [
            {
              ...coach('c1', 'Coach Karim', rating: 4.8, count: 12, years: 8),
              'certifications': ['NASM'],
              'packages': [],
              'fromPrice': 1000,
              'monthlyFrom': 800,
              'activeClients': 6,
              'spotsLeft': 4,
              'transformations': 3,
              'recommendedBy': 'Iron Gym',
            },
            {
              ...coach('c2', 'Coach Salma'),
              'certifications': [],
              'packages': [],
              'fromPrice': 1500,
              'monthlyFrom': 1500,
              'activeClients': 0,
              'spotsLeft': 10,
              'transformations': 0,
              'recommendedBy': null,
            },
          ],
        },
        _ => {'items': []},
      });
    });
    await _pump(t, client, const CoachCompareScreen(ids: ['c1', 'c2']));
    expect(asked, 'c1,c2');
    expect(find.text('Coach Karim'), findsOneWidget);
    expect(find.text('800 ج.م'), findsOneWidget);
    expect(find.text('1500 ج.م'), findsNWidgets(2));
    expect(find.text('4.8 ★ (12)'), findsOneWidget);
    expect(find.text('جيمك بيرشّحه'), findsOneWidget);
  });

  testWidgets('gym: recommend a coach and see what members bought', (t) async {
    Map<String, dynamic>? put;
    String? putPath;
    final client = MockClient((req) async {
      if (req.method == 'PUT') {
        putPath = req.url.path;
        put = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response('', 204);
      }
      return _json(switch (req.url.path) {
        '/api/v1/me' => me,
        '/api/v1/gyms/g1/coach-partners' => {
          'sharePercent': 5,
          'verified': true,
          'items': [
            {'coach': coach('c1', 'Coach Karim'), 'note': '', 'since': '2026-12-01T00:00:00Z', 'fromPrice': 1000, 'membersReferred': 2, 'earned': 100},
          ],
        },
        '/api/v1/coaches' => {
          'items': [coach('c1', 'Coach Karim'), coach('c2', 'Coach Salma')],
        },
        _ => {'items': []},
      });
    });
    await _pump(t, client, GymCoachPartnersScreen(gym: GymInfo({'id': 'g1', 'name': 'Iron Gym'})));
    expect(find.textContaining('5%'), findsOneWidget);
    expect(find.textContaining('2 عضو اشترك'), findsOneWidget);
    expect(find.textContaining('نصيب الجيم 100 ج.م'), findsOneWidget);

    await t.tap(find.text('رشّح كوتش'));
    await t.pumpAndSettle();
    await t.tap(find.text('Coach Salma'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Great for beginners');
    await t.tap(find.text('رشّح'));
    await t.pumpAndSettle();
    expect(putPath, '/api/v1/gyms/g1/coach-partners/c2');
    expect(put, {'note': 'Great for beginners'});
  });
}
