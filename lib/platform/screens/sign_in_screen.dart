import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../ui.dart';
import 'onboarding_screen.dart';

/// Production builds (API_URL + Supabase project) sign in with a one-time code.
/// The welcome slides come first, once per phone.
class SignInGate extends ConsumerStatefulWidget {
  const SignInGate({super.key});
  @override
  ConsumerState<SignInGate> createState() => _SignInGateState();
}

class _SignInGateState extends ConsumerState<SignInGate> {
  bool? _seen;

  @override
  void initState() {
    super.initState();
    onboardingSeen().then((v) {
      if (mounted) setState(() => _seen = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_seen == null) return const Scaffold();
    if (!_seen!) return OnboardingScreen(onDone: () => setState(() => _seen = true));
    return ref.watch(supabaseAuthProvider).configured && defaultApiUrl.isNotEmpty ? const CodeSignInScreen() : const SignInScreen();
  }
}

class CodeSignInScreen extends ConsumerStatefulWidget {
  const CodeSignInScreen({super.key});
  @override
  ConsumerState<CodeSignInScreen> createState() => _CodeSignInScreenState();
}

class _CodeSignInScreenState extends ConsumerState<CodeSignInScreen> {
  final _target = TextEditingController();
  final _code = TextEditingController();
  bool _phone = true, _busy = false;
  String? _sentTo, _error;

  @override
  void dispose() {
    _target.dispose();
    _code.dispose();
    super.dispose();
  }

  String? _normalized() {
    final v = _target.text.trim().replaceAll(' ', '');
    if (!_phone) return RegExp(r'^\S+@\S+\.\S+$').hasMatch(v) ? v.toLowerCase() : null;
    // Egyptian numbers typed as 010..., 2010... or +2010...
    final digits = v.replaceAll(RegExp(r'[^0-9+]'), '');
    final full = digits.startsWith('+') ? digits : digits.startsWith('0') ? '+2$digits' : digits.startsWith('20') ? '+$digits' : '+$digits';
    return RegExp(r'^\+\d{10,15}$').hasMatch(full) ? full : null;
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e, ref.read(langProvider)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final lang = ref.read(langProvider);
    final t = _normalized();
    if (t == null) {
      setState(() => _error = _phone ? tr(lang, 'اكتب رقم موبايل صحيح', 'Enter a valid mobile number') : tr(lang, 'اكتب إيميل صحيح', 'Enter a valid email'));
      return;
    }
    await _run(() async {
      await ref.read(sessionProvider.notifier).sendCode(t);
      if (mounted) setState(() => _sentTo = t);
    });
  }

  Future<void> _verify() async {
    final code = _code.text.trim();
    if (!RegExp(r'^\d{6,8}$').hasMatch(code)) {
      setState(() => _error = tr(ref.read(langProvider), 'الكود من 6 لـ 8 أرقام', 'The code is 6 to 8 digits'));
      return;
    }
    await _run(() => ref.read(sessionProvider.notifier).verifyCode(_sentTo!, code));
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      body: ListView(padding: EdgeInsets.zero, children: [
        AuthHero(
          title: tr(lang, 'أهلاً بيك', 'Welcome back'),
          subtitle: tr(lang, 'تمرينك، أكلك، الكوتش والجيم في مكان واحد', 'Training, food, your coach and your gym in one place'),
        ),
        Padding(padding: const EdgeInsets.all(24), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_sentTo == null) ...[
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(value: true, icon: const Icon(Icons.phone_android), label: Text(tr(lang, 'موبايل', 'Phone'))),
                ButtonSegment(value: false, icon: const Icon(Icons.email_outlined), label: Text(tr(lang, 'إيميل', 'Email'))),
              ],
              selected: {_phone},
              onSelectionChanged: (v) => setState(() {
                _phone = v.first;
                _target.clear();
                _error = null;
              }),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _target,
              keyboardType: _phone ? TextInputType.phone : TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: _phone ? tr(lang, 'رقم الموبايل', 'Mobile number') : tr(lang, 'الإيميل', 'Email'),
                hintText: _phone ? '010xxxxxxxx' : 'name@example.com',
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _send(),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _send, child: Text(tr(lang, 'ابعتلي كود', 'Send me a code'))),
          ] else ...[
            Text(tr(lang, 'بعتنا كود دخول لـ', 'We sent a sign-in code to'), textAlign: TextAlign.center),
            Text(_sentTo!, textAlign: TextAlign.center, textDirection: TextDirection.ltr, style: theme.textTheme.titleMedium),
            const SizedBox(height: 16),
            TextField(
              controller: _code,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 8,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 8),
              decoration: InputDecoration(labelText: tr(lang, 'الكود', 'Code'), border: const OutlineInputBorder(), counterText: ''),
              onChanged: (v) {
                // Email codes are 8 digits, SMS codes 6.
                if ((v.length == 8 || (_phone && v.length == 6)) && !_busy) _verify();
              },
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _verify, child: Text(tr(lang, 'دخول', 'Sign in'))),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _sentTo = null;
                        _code.clear();
                        _error = null;
                      }),
              child: Text(tr(lang, 'غيّر الرقم أو الإيميل', 'Use a different number or email')),
            ),
            TextButton(onPressed: _busy ? null : _send, child: Text(tr(lang, 'ابعت الكود تاني', 'Send the code again'))),
          ],
          if (_busy) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: theme.colorScheme.error))),
          const SizedBox(height: 32),
          Text(
            tr(lang, 'بالدخول إنت موافق على شروط الاستخدام وسياسة الخصوصية.', 'By signing in you agree to the Terms of Use and Privacy Policy.'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ])),
      ]),
    );
  }
}

/// Development sign-in: server address + email. Demo accounts are one tap.
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});
  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _url = TextEditingController();
  final _email = TextEditingController();
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  static const demos = [
    ('karim.samir@demo.gymmate.app', 'كريم سمير · كوتش', 'Karim Samir · coach'),
    ('salma.mostafa@demo.gymmate.app', 'سلمى مصطفى · كوتش', 'Salma Mostafa · coach'),
    ('ahmed.fathy@demo.gymmate.app', 'أحمد فتحي · صاحب جيم', 'Ahmed Fathy · gym owner'),
    ('yasmin.tarek@demo.gymmate.app', 'ياسمين طارق · عضوة في Power Zone', 'Yasmin Tarek · Power Zone member'),
    ('nour.el.din.hassan@demo.gymmate.app', 'نور الدين · ريسبشن', 'Nour El-Din · front desk'),
    ('hossam.ibrahim@demo.gymmate.app', 'حسام إبراهيم · بائع مكملات', 'Hossam Ibrahim · supplement seller'),
    ('rana.magdy@demo.gymmate.app', 'رنا مجدي · إدارة المنصة', 'Rana Magdy · platform admin'),
  ];

  @override
  void initState() {
    super.initState();
    _url.text = ref.read(sessionProvider).value?.baseUrl ?? defaultApiUrl;
    if (_url.text.isEmpty) _url.text = 'http://192.168.1.';
  }

  @override
  void dispose() {
    _url.dispose();
    _email.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _go([String? email]) async {
    final lang = ref.read(langProvider);
    final e = (email ?? _email.text).trim();
    if (!RegExp(r'^\S+@\S+\.\S+$').hasMatch(e)) {
      setState(() => _error = tr(lang, 'اكتب إيميل صحيح', 'Enter a valid email'));
      return;
    }
    if (!RegExp(r'^https?://.+').hasMatch(_url.text.trim())) {
      setState(() => _error = tr(lang, 'اكتب عنوان السيرفر، مثلاً http://192.168.1.20:8080', 'Enter the server address, e.g. http://192.168.1.20:8080'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(sessionProvider.notifier).devSignIn(baseUrl: _url.text, email: e, name: email == null ? _name.text : null);
    } catch (err) {
      setState(() => _error = errorText(err, lang));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      body: ListView(padding: EdgeInsets.zero, children: [
        AuthHero(title: tr(lang, 'أهلاً بيك', 'Welcome back'), subtitle: tr(lang, 'نسخة التجربة على السيرفر الجديد', 'Test build on the new server')),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: tr(lang, 'عنوان السيرفر', 'Server address'),
                helperText: tr(lang, 'عنوان الكمبيوتر اللي شغال عليه السيرفر + :8080', "Your computer's address + :8080"),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(labelText: tr(lang, 'الإيميل', 'Email'), border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              decoration: InputDecoration(labelText: tr(lang, 'اسمك (أول مرة بس)', 'Your name (first time only)'), border: const OutlineInputBorder()),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : () => _go(),
              child: _busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(tr(lang, 'دخول', 'Sign in')),
            ),
            const SizedBox(height: 28),
            Text(tr(lang, 'أو جرّب حساب تجريبي', 'Or try a demo account'), style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final d in demos)
                ActionChip(label: Text(tr(lang, d.$2, d.$3)), onPressed: _busy ? null : () => _go(d.$1)),
            ]),
            const SizedBox(height: 24),
            Text(
              tr(lang, 'الدخول بالإيميل بس شغال في نسخة التطوير. في النسخة النهائية هيبقى بكلمة سر أو كود على الموبايل.',
                  'Email-only sign-in works only on a development server. The real app uses a password or a phone code.'),
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        )),
      ]),
    );
  }
}
