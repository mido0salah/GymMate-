import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/auth/supabase_auth.dart';
import 'package:gymmate/platform/screens/sign_in_screen.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
Map<String, dynamic> tokens(String access) => {'access_token': access, 'refresh_token': 'r-$access', 'expires_in': 3600, 'user': {'id': uid}};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('phone code sign-in, then token refresh', (t) async {
    final calls = <String>[];
    final client = MockClient((req) async {
      calls.add('${req.url.path}${req.url.hasQuery ? '?${req.url.query}' : ''} ${req.body} ${req.headers['apikey']}');
      final body = switch (req.url.path) {
        '/auth/v1/otp' => <String, dynamic>{},
        '/auth/v1/verify' => (jsonDecode(req.body) as Map)['token'] == '123456' ? tokens('a1') : null,
        '/auth/v1/token' => tokens('a2'),
        _ => null,
      };
      if (body == null) return http.Response(jsonEncode({'error_code': 'otp_expired', 'msg': 'Token has expired or is invalid'}), 403);
      return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    });
    final container = ProviderContainer(overrides: [
      supabaseAuthProvider.overrideWithValue(SupabaseAuth(url: 'https://sb.test', anonKey: 'anon-key', client: client)),
    ]);
    addTearDown(container.dispose);
    await t.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: CodeSignInScreen())));
    await t.pumpAndSettle();

    await t.enterText(find.byType(TextField), '010 1234 5678');
    await t.tap(find.text('ابعتلي كود'));
    await t.pumpAndSettle();
    expect(calls.single, '/auth/v1/otp {"phone":"+201012345678","create_user":true} anon-key');
    expect(find.text('+201012345678'), findsOneWidget);

    await t.enterText(find.byType(TextField), '000000');
    await t.pumpAndSettle();
    expect(find.text('Token has expired or is invalid'), findsOneWidget);
    expect(container.read(sessionProvider).value!.signedIn, isFalse);

    await t.enterText(find.byType(TextField), '123456');
    await t.pumpAndSettle();
    final s = container.read(sessionProvider).value!;
    expect(s.signedIn, isTrue);
    expect(s.token, 'a1');
    expect((await SharedPreferences.getInstance()).getString('api.refresh'), 'r-a1');

    expect(await container.read(sessionProvider.notifier).refreshToken(), isTrue);
    expect(container.read(sessionProvider).value!.token, 'a2');
    expect(calls.last, startsWith('/auth/v1/token?grant_type=refresh_token {"refresh_token":"r-a1"}'));

    await container.read(sessionProvider.notifier).signOut();
    expect(container.read(sessionProvider).value!.signedIn, isFalse);
    expect((await SharedPreferences.getInstance()).getString('api.refresh'), isNull);
  });

  testWidgets('email needs a real address', (t) async {
    await t.pumpWidget(const ProviderScope(child: MaterialApp(home: CodeSignInScreen())));
    await t.pumpAndSettle();
    await t.tap(find.text('إيميل'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'not-an-email');
    await t.tap(find.text('ابعتلي كود'));
    await t.pumpAndSettle();
    expect(find.text('اكتب إيميل صحيح'), findsOneWidget);
  });

  test('dev builds without a Supabase project keep the dev sign-in', () {
    expect(SupabaseAuth(url: supabaseUrl, anonKey: supabaseAnonKey).configured, isFalse);
  });
}
