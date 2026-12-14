import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/community/community.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const karim = '22222222-2222-4222-8222-222222222222';
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {'displayName': 'Abo Salah', 'language': 'ar'},
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};
Map<String, dynamic> post({bool liked = false, int likes = 2, int comments = 0}) => {
      'id': 'p1', 'author': {'id': karim, 'name': 'Karim Samir', 'isCoach': true}, 'gymId': null, 'gymName': null, 'kind': 'record', 'body': 'Finally!',
      'attachment': {'title': 'Deadlift', 'exercise': 'Deadlift', 'weightKg': 140, 'reps': 3}, 'likeCount': likes, 'commentCount': comments, 'likedByMe': liked, 'mine': false,
      'status': 'visible', 'createdAt': DateTime.now().toUtc().subtract(const Duration(hours: 2)).toIso8601String(),
    };

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('community: feed, like, comment, new post', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final calls = <String>[];
    final comments = <Map<String, dynamic>>[];
    Map<String, dynamic>? newPost;
    final client = MockClient((req) async {
      calls.add('${req.method} ${req.url.path}');
      Object? body = switch ((req.method, req.url.path)) {
        ('GET', '/api/v1/me') => me,
        ('GET', '/api/v1/community/status') => {'open': true, 'gyms': [{'id': 'g1', 'name': 'Power Zone'}]},
        ('GET', '/api/v1/community/feed') => {'items': [post()], 'nextCursor': null},
        ('POST', '/api/v1/community/posts/p1/like') => post(liked: true, likes: 3),
        ('GET', '/api/v1/community/posts/p1') => post(liked: true, likes: 3, comments: comments.length),
        ('GET', '/api/v1/community/posts/p1/comments') => {'items': comments},
        ('POST', '/api/v1/community/posts/p1/comments') => () {
            final c = {'id': 'c1', 'postId': 'p1', 'author': {'id': uid, 'name': 'Abo Salah', 'isCoach': false}, 'body': (jsonDecode(req.body) as Map)['body'], 'mine': true, 'createdAt': DateTime.now().toUtc().toIso8601String()};
            comments.add(c);
            return c;
          }(),
        ('POST', '/api/v1/community/posts') => () {
            newPost = jsonDecode(req.body) as Map<String, dynamic>;
            return post();
          }(),
        _ => {'items': []},
      };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: CommunityScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.text('Karim Samir'), findsOneWidget);
    expect(find.byIcon(Icons.verified), findsOneWidget);
    expect(find.text('Deadlift'), findsOneWidget);
    expect(find.textContaining('140 كجم × 3'), findsOneWidget);
    expect(find.text('Power Zone'), findsOneWidget); // gym tab

    await t.tap(find.byIcon(Icons.favorite_border));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await t.tap(find.byIcon(Icons.mode_comment_outlined));
    await t.pumpAndSettle();
    expect(find.text('مفيش تعليقات لسه'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Beast 💪');
    await t.tap(find.byIcon(Icons.send));
    await t.pumpAndSettle();
    expect(find.text('Beast 💪'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();

    await t.tap(find.text('بوست جديد'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Leg day at 7?');
    await t.tap(find.text('الكل').last);
    await t.pumpAndSettle();
    await t.tap(find.text('أعضاء Power Zone بس').last);
    await t.pumpAndSettle();
    await t.tap(find.text('انشر'));
    await t.pumpAndSettle();
    expect(newPost, {'kind': 'text', 'body': 'Leg day at 7?', 'gymId': 'g1'});
    expect(find.byType(ComposePostScreen), findsNothing);
    expect(calls.where((c) => c == 'POST /api/v1/community/posts/p1/like'), hasLength(1));
  });

  testWidgets('closed community says so', (t) async {
    final client = MockClient((req) async => http.Response(jsonEncode(req.url.path.endsWith('/me') ? me : {'open': false, 'gyms': []}), 200, headers: {'content-type': 'application/json'}));
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      ],
      child: const MaterialApp(home: CommunityScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.text('المجتمع لسه مفتحش. قريب!'), findsOneWidget);
  });
}
