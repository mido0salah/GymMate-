import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/screens/privacy_screen.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};

class _SignedIn extends SessionNotifier {
  var signedOut = false;
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
  @override
  Future<void> signOut() async => signedOut = true;
}

Widget _app(http.Client client, _SignedIn Function() session) => ProviderScope(
      overrides: [
        sessionProvider.overrideWith(session),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: PrivacyScreen()),
    );

http.Response json(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('delete my account: type the word, then signed out', (t) async {
    final calls = <String>[];
    final versions = <String?>{};
    late _SignedIn s;
    final client = MockClient((req) async {
      calls.add('${req.method} ${req.url.path} ${req.body}');
      versions.add(req.headers['x-app-version']);
      return switch (req.url.path) {
        '/api/v1/me' => json(me),
        '/api/v1/me/deletion-check' => json({'canDelete': true, 'blockers': []}),
        '/api/v1/me/delete' => http.Response('', 204),
        _ => json({}),
      };
    });
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(_app(client, () => s = _SignedIn()));
    await t.pumpAndSettle();
    await t.tap(find.text('امسح حسابي'));
    await t.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'امسح نهائياً');
    expect(t.widget<FilledButton>(confirm).onPressed, isNull);
    await t.enterText(find.byType(TextField), 'امسح');
    await t.pump();
    expect(t.widget<FilledButton>(confirm).onPressed, isNotNull);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(calls.last, 'POST /api/v1/me/delete {"confirm":"DELETE"}');
    expect(s.signedOut, isTrue);
    expect(versions, {appVersion});
  });

  testWidgets('deletion blocked: shows why', (t) async {
    final client = MockClient((req) async => req.url.path == '/api/v1/me' ? json(me) : json({
          'canDelete': false,
          'blockers': [{'code': 'owns_gym', 'en': 'You own Iron House.', 'ar': 'إنت صاحب Iron House.'}],
        }));
    await t.pumpWidget(_app(client, _SignedIn.new));
    await t.pumpAndSettle();
    await t.tap(find.text('امسح حسابي'));
    await t.pumpAndSettle();
    expect(find.text('لسه مينفعش'), findsOneWidget);
    expect(find.text('• إنت صاحب Iron House.'), findsOneWidget);
  });

  testWidgets('download my data', (t) async {
    final client = MockClient((req) async => req.url.path == '/api/v1/me' ? json(me) : json({'exportedAt': 'x', 'profile': {'display_name': 'Mona'}, 'posts': [{'body': 'Leg day'}, {'body': 'Push day'}]}));
    await t.pumpWidget(_app(client, _SignedIn.new));
    await t.pumpAndSettle();
    await t.tap(find.text('نزّل بياناتي'));
    await t.pumpAndSettle();
    expect(find.byType(MyDataScreen), findsOneWidget);
    expect(find.text('posts'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  test('a 426 flips the update-required switch', () async {
    ApiClient.updateRequired.value = false;
    final c = ApiClient(baseUrl: 'http://test', client: MockClient((_) async => json({'error': {'code': 'update_required', 'message': 'Please update'}}, 426)));
    await expectLater(c.get('/me'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'update_required')));
    expect(ApiClient.updateRequired.value, isTrue);
    ApiClient.updateRequired.value = false;
  });
}
