import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme.dart';
import '../ui.dart';

const _seenKey = 'app.onboarded';

/// Whether the welcome slides were already shown on this phone.
Future<bool> onboardingSeen() async => (await SharedPreferences.getInstance()).getBool(_seenKey) ?? false;

Future<void> markOnboardingSeen() async => (await SharedPreferences.getInstance()).setBool(_seenKey, true);

/// Three full-screen welcome slides shown once, before the first sign-in.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, required this.onDone});
  final VoidCallback onDone;
  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _pages = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    await markOnboardingSeen();
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final slides = [
      ('assets/images/onboarding_1.jpg', tr(lang, 'مفيش أعذار', 'NO MORE EXCUSES'), tr(lang, 'ابدأ دلوقتي', 'DO IT NOW'),
          tr(lang, 'تمارين، كوتشات، وأدوات للجيم، معمولة عشان تفضل ماشي.', 'Workouts, coaches and gym tools designed around momentum.')),
      ('assets/images/onboarding_2.jpg', tr(lang, 'اتمرن بهدف', 'TRAIN WITH INTENT'), tr(lang, 'كل عدّة بتفرق', 'EVERY REP COUNTS'),
          tr(lang, 'برامج جاهزة، متابعة لتقدمك، وتصحيح أداء بالكاميرا.', 'Ready plans, progress cards and guided form checks.')),
      ('assets/images/onboarding_3.jpg', tr(lang, 'مكان واحد', 'ONE PLACE'), tr(lang, 'للمتدرب والكوتش والجيم', 'EVERY ROLE'),
          tr(lang, 'المتدرب والكوتش وصاحب الجيم والريسبشن، كل واحد بأدواته.', 'Members, coaches, gym owners and front desk, each with their own tools.')),
    ];
    final last = _page == slides.length - 1;
    return Scaffold(
      body: Stack(children: [
        PageView(
          controller: _pages,
          onPageChanged: (i) => setState(() => _page = i),
          children: [for (final s in slides) _Slide(image: s.$1, title: s.$2, tag: s.$3, body: s.$4)],
        ),
        SafeArea(
          child: Align(
            alignment: AlignmentDirectional.topEnd,
            child: TextButton(onPressed: _finish, child: Text(tr(lang, 'تخطي المقدمة', 'Skip'), style: const TextStyle(fontWeight: FontWeight.w700))),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (var i = 0; i < slides.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _page ? 22 : 6,
                      height: 6,
                      decoration: BoxDecoration(color: i == _page ? GM.accent : GM.faint, borderRadius: BorderRadius.circular(3)),
                    ),
                ]),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: last ? _finish : () => _pages.nextPage(duration: const Duration(milliseconds: 300), curve: Curves.easeOut),
                  child: Text(last ? tr(lang, 'يلا نبدأ', 'Get started') : tr(lang, 'التالي', 'Next')),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Slide extends StatelessWidget {
  const _Slide({required this.image, required this.title, required this.tag, required this.body});
  final String image;
  final String title, tag, body;

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        Image.asset(image, fit: BoxFit.cover),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x66000000), Color(0x33000000), Color(0xDD131313), GM.bg],
              stops: [0, 0.35, 0.7, 1],
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 140),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, height: 1.1, color: GM.text)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                color: GM.accent,
                child: Text(tag, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: GM.onAccent)),
              ),
              const SizedBox(height: 12),
              Text(body, style: const TextStyle(fontSize: 15, color: GM.muted, height: 1.5)),
            ]),
          ),
        ),
      ]);
}

/// The dark header of the sign-in screens: a big "Welcome back" over a gym-toned backdrop.
class AuthHero extends StatelessWidget {
  const AuthHero({super.key, required this.title, required this.subtitle});
  final String title, subtitle;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 260,
        child: Stack(fit: StackFit.expand, children: [
          Image.asset('assets/images/sign_in.jpg', fit: BoxFit.cover),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x55000000), Color(0xCC131313), GM.bg]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Column(mainAxisAlignment: MainAxisAlignment.end, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: GM.text)),
              const SizedBox(height: 4),
              Text(subtitle, style: const TextStyle(fontSize: 14, color: GM.muted)),
            ]),
          ),
        ]),
      );
}
