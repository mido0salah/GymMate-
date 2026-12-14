import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/providers.dart' as legacy;
import 'theme.dart';
import '../core/models/user_profile.dart';
import 'api/api_client.dart';
import 'api/models.dart';
import 'roles/persona.dart';
import 'roles/role_home.dart';
import 'roles/role_picker.dart';
import 'screens/profile_setup_screen.dart';
import 'screens/sign_in_screen.dart';
import 'state.dart';
import 'ui.dart';

/// Maps the API profile to the model the nutrition engine and camera coach use.
UserProfile? toUserProfile(Me? me) {
  if (me == null || !me.profileComplete) return null;
  final p = me.profile;
  final birth = DateTime.tryParse(p['birthDate'] as String);
  final now = DateTime.now();
  final age = birth == null ? 25 : now.year - birth.year - ((now.month < birth.month || (now.month == birth.month && now.day < birth.day)) ? 1 : 0);
  return UserProfile(
    uid: me.id,
    name: me.displayName,
    sex: p['sex'] == 'female' ? Sex.female : Sex.male,
    age: age,
    heightCm: (p['heightCm'] as num).toDouble(),
    weightKg: (p['weightKg'] as num).toDouble(),
    goal: switch (p['goal']) { 'lose_fat' => Goal.cut, 'build_muscle' => Goal.bulk, _ => Goal.tone },
    level: switch (p['experience']) { 'advanced' => Level.advanced, 'intermediate' => Level.intermediate, _ => Level.beginner },
    activity: switch (p['activityLevel']) {
      'sedentary' => ActivityLevel.sedentary,
      'light' => ActivityLevel.light,
      'active' => ActivityLevel.active,
      'very_active' => ActivityLevel.veryActive,
      _ => ActivityLevel.moderate,
    },
    languageCode: me.language,
  );
}

/// The screens shared with the Firebase build (nutrition, camera coach) read
/// these providers; point them at the API data instead of Firebase.
final platformOverrides = [
  legacy.profileProvider.overrideWith((ref) => Stream.value(toUserProfile(ref.watch(meProvider).value))),
  legacy.mealPlanProvider.overrideWith((ref) => Stream.value(null)),
  legacy.localeProvider.overrideWith(_LocaleFromApi.new),
];

class _LocaleFromApi extends legacy.LocaleNotifier {
  @override
  String build() => ref.watch(langProvider);
}

class PlatformApp extends ConsumerWidget {
  const PlatformApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return MaterialApp(
      title: 'GymMate',
      debugShowCheckedModeBanner: false,
      theme: GM.theme(),
      locale: Locale(lang),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: ValueListenableBuilder<bool>(
        valueListenable: ApiClient.updateRequired,
        builder: (_, mustUpdate, _) => mustUpdate ? const _UpdateRequired() : const _Gate(),
      ),
    );
  }
}

class _UpdateRequired extends ConsumerWidget {
  const _UpdateRequired();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.system_update, size: 64),
            const SizedBox(height: 16),
            Text(tr(lang, 'فيه نسخة جديدة من GymMate', 'A new version of GymMate is out'), style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(tr(lang, 'حدّث التطبيق من Google Play أو App Store عشان تكمل.', 'Update the app from Google Play or the App Store to keep going.'), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: () => ApiClient.updateRequired.value = false, child: Text(tr(lang, 'حاول تاني', 'Try again'))),
          ]),
        ),
      ),
    );
  }
}

class _Gate extends ConsumerWidget {
  const _Gate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    if (session.isLoading && !session.hasValue) return const _Splash();
    if (!(session.value?.signedIn ?? false)) return const SignInGate();
    final me = ref.watch(meProvider);
    return me.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      loading: () => const _Splash(),
      error: (e, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(errorText(e, 'ar'), textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => ref.invalidate(meProvider), child: const Text('حاول تاني · Retry')),
              TextButton(onPressed: () => ref.read(sessionProvider.notifier).signOut(), child: const Text('تغيير السيرفر · Change server')),
            ]),
          ),
        ),
      ),
      data: (m) {
        if (m == null) return const SignInGate();
        final persona = ref.watch(personaProvider);
        if (persona.isLoading && !persona.hasValue) return const _Splash();
        final p = persona.value;
        if (p == null) return const RolePickerScreen();
        if (p == Persona.member && !m.profileComplete) return const ProfileSetupScreen();
        if (p != Persona.member && m.displayName.isEmpty) return const NameSetupScreen();
        // Keep the live connection open while signed in.
        ref.watch(liveEventsProvider);
        return RoleHome(persona: p);
      },
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator()));
}
