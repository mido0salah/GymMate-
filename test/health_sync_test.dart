import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/health/health_sync.dart';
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

Future<List<String>> _pump(WidgetTester t, Widget home, Map<String, Object?> Function(String path) get, {required HealthSource source}) async {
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
        healthSourceProvider.overrideWithValue(source),
      ],
      child: MaterialApp(home: home),
    ),
  );
  await t.pumpAndSettle();
  return writes;
}

class _Fake implements HealthSource {
  _Fake(this._status, {this.allow = true});
  final HealthStatus _status;
  final bool allow;
  int asked = 0;
  @override
  Future<HealthStatus> status() async => _status;
  @override
  Future<void> install() async {}
  @override
  Future<bool> authorize() async {
    asked++;
    return allow;
  }

  @override
  Future<List<HealthReading>> readings(DateTime from, DateTime to) async => const [HealthReading('2026-12-26', weightKg: 79.6, bodyFatPct: 23.5)];
  @override
  Future<int> stepsToday() async => 6420;
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  test('keeps the latest reading of each day and drops impossible values', () {
    final r = latestPerDay([
      (at: DateTime(2026, 12, 25, 8), weightKg: 80.0, bodyFatPct: null),
      (at: DateTime(2026, 12, 25, 20), weightKg: 79.4, bodyFatPct: null),
      (at: DateTime(2026, 12, 25, 9), weightKg: null, bodyFatPct: 24.0),
      (at: DateTime(2026, 12, 26, 9), weightKg: 900.0, bodyFatPct: null),
    ]);
    expect(r.map((x) => x.toJson()), [
      {'date': '2026-12-25', 'weightKg': 79.4, 'bodyFatPct': 24.0},
    ]);
  });

  testWidgets('a member connects Health Connect, and weight is sent without steps', (t) async {
    final src = _Fake(HealthStatus.ready);
    final writes = await _pump(
      t,
      const Scaffold(body: SingleChildScrollView(child: HealthConnectCard())),
      (path) => {'added': 1, 'filled': 0, 'skipped': 0},
      source: src,
    );
    expect(find.textContaining('هيقرا وزنك'), findsOneWidget);
    await t.tap(find.text('اربط'));
    await t.pumpAndSettle();
    expect(src.asked, 1);
    expect(writes, ['POST /api/v1/me/measurements/import {"source":"health_connect","items":[{"date":"2026-12-26","weightKg":79.6,"bodyFatPct":23.5}]}']);
    expect(find.text('خطوات النهارده: 6420'), findsOneWidget);
    expect(find.textContaining('1 يوم جديد'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('health.connected'), true);
  });

  testWidgets('nothing is sent when the member says no', (t) async {
    final writes = await _pump(t, const Scaffold(body: HealthConnectCard()), (path) => {}, source: _Fake(HealthStatus.ready, allow: false));
    await t.tap(find.text('اربط'));
    await t.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.textContaining('مفيش إذن'), findsOneWidget);
  });

  testWidgets('asks to install Health Connect when it is missing', (t) async {
    await _pump(t, const Scaffold(body: HealthConnectCard()), (path) => {}, source: _Fake(HealthStatus.notInstalled));
    expect(find.text('نزّل Health Connect'), findsOneWidget);
  });

  testWidgets('is hidden where Health Connect cannot work', (t) async {
    await _pump(t, const Scaffold(body: HealthConnectCard()), (path) => {}, source: _Fake(HealthStatus.unsupported));
    expect(find.text('Health Connect'), findsNothing);
  });
}
