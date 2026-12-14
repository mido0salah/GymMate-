import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/ai/ai_screens.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
final me = {
  'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
  'profile': {
    'displayName': 'Abo Salah', 'birthDate': '1998-01-01', 'sex': 'male', 'heightCm': 178, 'weightKg': 80, 'goal': 'build_muscle',
    'activityLevel': 'moderate', 'experience': 'beginner', 'language': 'ar',
  },
  'roles': [{'role': 'member', 'gymId': null, 'branchId': null}],
};
final mealPlan = {
  'id': 'mp1', 'createdAt': '2026-12-14T01:00:00Z',
  'request': {'calories': 2600, 'proteinG': 160, 'carbsG': 300, 'fatG': 80, 'days': 1, 'mealsPerDay': 3, 'budget': 'medium', 'avoid': ''},
  'plan': {
    'days': [{'day': 1, 'meals': [
      {'time': 'breakfast', 'name_ar': 'فول وبيض', 'name_en': 'Ful and eggs', 'items': [{'name_ar': 'فول', 'name_en': 'Ful', 'grams': 200}], 'calories': 650, 'protein_g': 35, 'carbs_g': 70, 'fat_g': 20},
      {'time': 'lunch', 'name_ar': 'فراخ ورز', 'name_en': 'Chicken and rice', 'items': [{'name_ar': 'فراخ', 'name_en': 'Chicken', 'grams': 200}], 'calories': 900, 'protein_g': 60, 'carbs_g': 100, 'fat_g': 25},
    ]}],
    'tips_ar': ['اشرب مية كتير'], 'tips_en': ['Drink water'],
  },
  'dayTotals': [{'day': 1, 'calories': 1550, 'proteinG': 95, 'carbsG': 170, 'fatG': 45}],
};

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

Widget wrap(Widget home, Future<http.Response> Function(http.Request) handler) => ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: MockClient(handler))),
      ],
      child: MaterialApp(home: home),
    );
http.Response ok(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('AI meal plan: sends my targets and shows the plan', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Map<String, dynamic>? sent;
    var made = false;
    await t.pumpWidget(wrap(const AiMealPlanScreen(), (req) async {
      if (req.url.path == '/api/v1/me') return ok(me);
      if (req.url.path == '/api/v1/me/ai/meal-plans/latest') return ok({'plan': made ? mealPlan : null});
      if (req.url.path == '/api/v1/me/ai/meal-plan') {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        made = true;
        return ok(mealPlan, 201);
      }
      return ok({}, 404);
    }));
    await t.pumpAndSettle();
    expect(find.textContaining('هدفك اليومي'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'سمك');
    await t.tap(find.text('اعمل الخطة'));
    await t.pumpAndSettle();
    expect(sent!['avoid'], 'سمك');
    expect(sent!['calories'], greaterThan(1200));
    expect(sent!['days'], 3);
    expect(find.text('فول وبيض'), findsOneWidget);
    expect(find.textContaining('1550'), findsOneWidget);
    expect(find.text('• اشرب مية كتير'), findsOneWidget);
  });

  testWidgets('AI explains when it is not set up', (t) async {
    await t.pumpWidget(wrap(const AiMealPlanScreen(), (req) async {
      if (req.url.path == '/api/v1/me') return ok(me);
      if (req.url.path == '/api/v1/me/ai/meal-plans/latest') return ok({'plan': null});
      return ok({'error': {'code': 'ai_unavailable', 'message': 'x'}}, 503);
    }));
    await t.pumpAndSettle();
    await t.tap(find.text('اعمل الخطة'));
    await t.pumpAndSettle();
    expect(find.textContaining('مش متفعّل'), findsOneWidget);
  });

  testWidgets('Ask GymMate shows the answer and the see-a-doctor note', (t) async {
    await t.pumpWidget(wrap(const AiAskScreen(), (req) async {
      if (req.url.path == '/api/v1/me') return ok(me);
      if (req.url.path == '/api/v1/me/ai/ask') return ok({'answer': 'وقّف التمرين ده واستشير دكتور.', 'seeProfessional': true});
      return ok({}, 404);
    }));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'ركبتي بتوجعني في السكوات');
    await t.tap(find.byIcon(Icons.send));
    await t.pumpAndSettle();
    expect(find.text('وقّف التمرين ده واستشير دكتور.'), findsOneWidget);
    expect(find.text('يُفضّل تستشير دكتور أو أخصائي.'), findsOneWidget);
  });
}
