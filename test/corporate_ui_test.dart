import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/challenges/challenges.dart';
import 'package:gymmate/platform/corporate/corporate.dart';
import 'package:gymmate/platform/pass/pass.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const companyId = '33333333-3333-4333-8333-333333333333';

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

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('an employee accepts the company invitation on the pass screen', (t) async {
    var accepted = false;
    final writes = await _pump(
      t,
      const PassScreen(),
      (path) => switch (path) {
        '/api/v1/me/corporate' => {
          'invitations': accepted
              ? []
              : [
                  {'id': 'i1', 'companyName': 'Nile Bank', 'creditsPerPeriod': 8, 'periodDays': 30},
                ],
          'memberships': [],
          'manages': [],
        },
        _ => {
          'plans': [],
          'gyms': [],
          'creditsLeft': accepted ? 8 : 0,
          'passes': [
            if (accepted) {'id': 's1', 'nameEn': 'Corporate', 'nameAr': 'شركات', 'creditsTotal': 8, 'creditsUsed': 0, 'startsOn': '2026-12-27', 'endsOn': '2027-01-25', 'companyName': 'Nile Bank'},
          ],
          'visits': [],
        },
      },
    );
    expect(find.text('Nile Bank دعتك على GymMate Pass'), findsOneWidget);
    expect(find.text('8 كريدت كل 30 يوم على حساب الشركة'), findsOneWidget);
    accepted = true;
    await t.tap(find.text('قبول'));
    await t.pumpAndSettle();
    expect(writes.single, 'POST /api/v1/me/corporate/invitations/i1 {"accept":true}');
    expect(find.text('Nile Bank دعتك على GymMate Pass'), findsNothing);
    expect(find.text('شركات: 8 من 8 لحد 2027-01-25 · على حساب Nile Bank'), findsOneWidget);
  });

  testWidgets('a manager sees seats, hidden usage and invites an employee', (t) async {
    final writes = await _pump(
      t,
      const CorporateScreen(id: companyId),
      (path) => {
        'account': {'id': companyId, 'name': 'Nile Bank', 'contactName': '', 'contactPhone': null, 'contactEmail': null, 'status': 'active', 'createdAt': '2026-12-27T10:00:00Z'},
        'managers': [],
        'contracts': [
          {
            'id': 'c1',
            'planId': 'p1',
            'planNameEn': 'Corporate',
            'planNameAr': 'شركات',
            'creditsPerPeriod': 8,
            'periodDays': 30,
            'seats': 10,
            'pricePerSeat': 300,
            'startsOn': '2026-12-27',
            'endsOn': '2027-12-26',
            'status': 'active',
            'note': '',
            'current': true,
          },
        ],
        'seats': {'total': 10, 'taken': 2},
        'employees': {
          'invited': 1,
          'active': 1,
          'items': [
            {'id': 'e1', 'fullName': 'Ali', 'email': 'ali@nile.example', 'phone': null, 'status': 'active', 'joinedAt': '2026-12-27T11:00:00Z', 'createdAt': '2026-12-27T10:00:00Z'},
            {'id': 'e2', 'fullName': 'Hoda', 'email': null, 'phone': '+201000000002', 'status': 'invited', 'joinedAt': null, 'createdAt': '2026-12-27T10:00:00Z'},
          ],
        },
        'usage': {
          'periodStart': '2026-12-27',
          'periodEnd': '2027-01-25',
          'hidden': true,
          'visits': null,
          'creditsGiven': null,
          'creditsUsed': null,
          'employeesVisited': null,
          'allTimeVisits': null,
          'byGym': [],
        },
        'invoices': [],
        'added': 1,
        'skipped': [],
      },
    );
    expect(find.text('2 / 10'), findsOneWidget);
    expect(find.text('الأرقام بتظهر لما يبقى فيه 5 موظفين مفعّلين أو أكتر'), findsOneWidget);
    expect(find.text('+201000000002 · مستني يقبل'), findsOneWidget);
    await t.tap(find.text('دعوة موظف'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).at(0), 'Omar');
    await t.enterText(find.byType(TextField).at(1), 'omar@nile.example');
    await t.tap(find.text('دعوة'));
    await t.pumpAndSettle();
    expect(writes.single, 'POST /api/v1/corporate/$companyId/employees {"employees":[{"fullName":"Omar","email":"omar@nile.example"}]}');
  });

  testWidgets('admins see companies with seats and what they owe', (t) async {
    await _pump(
      t,
      const Scaffold(body: AdminCompanies()),
      (path) => {
        'items': [
          {
            'id': companyId,
            'name': 'Nile Bank',
            'contactName': '',
            'contactPhone': null,
            'contactEmail': null,
            'status': 'active',
            'createdAt': '2026-12-27T10:00:00Z',
            'seats': 10,
            'activeEmployees': 6,
            'invited': 1,
            'unpaid': 3000,
            'overdue': true,
            'contractEndsOn': '2027-12-26',
          },
        ],
      },
    );
    expect(find.text('Nile Bank'), findsOneWidget);
    expect(find.text('6 مفعّل من 10 مقعد · عليها 3000 ج.م'), findsOneWidget);
    expect(find.text('متأخرة'), findsOneWidget);
  });
  testWidgets('a manager starts a company challenge scored by pass visits', (t) async {
    t.view.physicalSize = const Size(1080, 4000);
    addTearDown(t.view.resetPhysicalSize);
    final writes = await _pump(
      t,
      const NewChallengeScreen(basePath: '/corporate/$companyId/challenges', forGym: false, forCompany: true),
      (path) => {
        'id': 'ch1',
        'ownerKind': 'corporate',
        'ownerName': 'Nile Bank',
        'coachUserId': null,
        'gymId': null,
        'corporateId': companyId,
        'title': 'Move',
        'description': '',
        'metric': 'pass_visits',
        'goal': null,
        'prize': '',
        'startsOn': '2026-12-27',
        'endsOn': '2027-01-26',
        'status': 'active',
        'phase': 'live',
        'participants': 0,
        'joined': false,
        'myScore': null,
        'myRank': null,
        'top': [],
        'reached': 4,
      },
    );
    expect(find.text('زيارات GymMate Pass'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, 'Move more');
    await t.tap(find.byIcon(Icons.emoji_events));
    await t.pumpAndSettle();
    expect(writes.single, contains('POST /api/v1/corporate/$companyId/challenges'));
    expect(writes.single, contains('"metric":"pass_visits"'));
  });
}
