import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../ui.dart';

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
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 24),
            Icon(Icons.fitness_center, size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: 12),
            Text('GymMate', textAlign: TextAlign.center, style: theme.textTheme.headlineMedium),
            Text(tr(lang, 'نسخة التجربة على السيرفر الجديد', 'Test build on the new server'), textAlign: TextAlign.center),
            const SizedBox(height: 28),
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
        ),
      ),
    );
  }
}
