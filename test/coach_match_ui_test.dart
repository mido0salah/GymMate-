import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/coach/coach_match.dart';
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

const fady = '22222222-2222-4222-8222-222222222222';
const mido = '44444444-4444-4444-8444-444444444444';

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('a member sees matches with their reasons, and ads labelled apart', (t) async {
    await _pump(
      t,
      const Scaffold(body: SingleChildScrollView(child: CoachMatchSection())),
      (path) => {
        'basedOn': {'goal': 'lose_fat', 'experience': null, 'language': 'ar', 'city': null},
        'missing': ['experience'],
        'items': [
          {
            'coach': {
              'userId': fady,
              'displayName': 'Fat Loss Fady',
              'headline': 'Online coaching',
              'bio': '',
              'specialties': ['fat_loss'],
              'languages': ['ar'],
              'modes': ['online'],
              'yearsExperience': 5,
              'city': 'Cairo',
              'status': 'published',
              'verified': true,
              'ratingAvg': 4.5,
              'ratingCount': 4,
              'maxClients': 10,
            },
            'score': 63,
            'fromPrice': 800,
            'reasons': [
              {'code': 'goal', 'specialty': 'fat_loss'},
              {'code': 'language', 'language': 'ar'},
              {'code': 'verified'},
            ],
          },
        ],
        'sponsored': [
          {
            'coach': {
              'userId': mido,
              'displayName': 'Muscle Mido',
              'headline': 'Online coaching',
              'bio': '',
              'specialties': ['fat_loss'],
              'languages': ['ar'],
              'modes': ['online'],
              'yearsExperience': 5,
              'city': 'Cairo',
              'status': 'published',
              'verified': false,
              'ratingAvg': 4.5,
              'ratingCount': 4,
              'maxClients': 10,
            },
            'fromPrice': 1200,
          },
        ],
      },
    );
    expect(find.text('كوتشات مناسبين ليك'), findsOneWidget);
    expect(find.text('63'), findsOneWidget);
    expect(find.textContaining('بيتكلم لغتك'), findsOneWidget);
    expect(find.textContaining('موثّق من GymMate'), findsOneWidget);
    expect(find.textContaining('كمّل هدفك ومستواك'), findsOneWidget);
    expect(find.text('Muscle Mido'), findsOneWidget);
    expect(find.text('إعلان'), findsOneWidget);
  });

  testWidgets('an admin ends a sponsored listing', (t) async {
    final writes = await _pump(
      t,
      const Scaffold(body: AdminFeaturedCoaches()),
      (path) => {
        'items': [
          {
            'id': '55555555-5555-4555-8555-555555555555',
            'coachUserId': mido,
            'coachName': 'Muscle Mido',
            'startsOn': '2026-12-27',
            'endsOn': '2027-01-25',
            'amount': 1500,
            'note': 'January promo',
            'status': 'active',
            'live': true,
            'createdAt': '2026-12-27T10:00:00Z',
          },
        ],
      },
    );
    expect(find.text('Muscle Mido'), findsOneWidget);
    expect(find.text('شغال'), findsOneWidget);
    await t.tap(find.text('إيقاف'));
    await t.pumpAndSettle();
    expect(writes, ['POST /api/v1/admin/featured-coaches/55555555-5555-4555-8555-555555555555/end ']);
  });
}
