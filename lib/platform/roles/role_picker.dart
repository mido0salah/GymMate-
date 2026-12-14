import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'persona.dart';

/// First screen after sign-in: member, coach, gym owner or gym sales.
class RolePickerScreen extends ConsumerStatefulWidget {
  const RolePickerScreen({super.key});
  @override
  ConsumerState<RolePickerScreen> createState() => _RolePickerScreenState();
}

class _RolePickerScreenState extends ConsumerState<RolePickerScreen> {
  Persona _picked = Persona.member;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final options = [
      (Persona.member, Icons.directions_run, GM.accent, const Color(0xFF232A1A), tr(lang, 'متدرب', 'Member'),
          tr(lang, 'تمارين، أكل، تصحيح أداء، وأقرب جيم ليك', 'Workouts, meals, form checks and gyms near you')),
      (Persona.coach, Icons.emoji_events_outlined, GM.blue, const Color(0xFF1A2333), tr(lang, 'كوتش', 'Coach'),
          tr(lang, 'عملائك، البرامج، الدايت، والمتابعة', 'Clients, programs, diets and check-ins')),
      (Persona.owner, Icons.store_mall_directory_outlined, GM.warn, const Color(0xFF2E2216), tr(lang, 'صاحب جيم', 'Gym owner'),
          tr(lang, 'الأعضاء، الإيرادات، التجديد، والزحمة', 'Members, revenue, renewals and crowd')),
      (Persona.sales, Icons.point_of_sale_outlined, GM.pink, const Color(0xFF2A1B2E), tr(lang, 'سيلز الجيم', 'Gym sales'),
          tr(lang, 'اشتراكات جديدة، تجديد، ودخول بالـ QR', 'New memberships, renewals and QR entry')),
    ];
    final label = options.firstWhere((o) => o.$1 == _picked).$5;
    return Scaffold(
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 24), children: [
          Row(children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: GM.accent, borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.fitness_center, color: GM.onAccent, size: 22),
            ),
            const SizedBox(width: 10),
            const Text('GymMate', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          ]),
          const SizedBox(height: 24),
          Text(tr(lang, 'أهلاً بيك', 'Welcome'), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(tr(lang, 'اختار انت داخل بصفتك إيه، وهنفتحلك الأدوات بتاعتك.', "Choose who you are and we'll open your tools."),
              style: const TextStyle(fontSize: 16, color: GM.muted, height: 1.5)),
          const SizedBox(height: 22),
          for (final o in options) ...[
            Panel(
              key: ValueKey('persona-${o.$1.name}'),
              border: _picked == o.$1 ? GM.accent : GM.border,
              onTap: () => setState(() => _picked = o.$1),
              child: Row(children: [
                Container(width: 52, height: 52, decoration: BoxDecoration(color: o.$4, borderRadius: BorderRadius.circular(14)), child: Icon(o.$2, color: o.$3, size: 26)),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(o.$5, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    Text(o.$6, style: const TextStyle(fontSize: 13, color: GM.muted)),
                  ]),
                ),
                Icon(_picked == o.$1 ? Icons.check_circle : Icons.circle_outlined, color: _picked == o.$1 ? GM.accent : GM.faint),
              ]),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => ref.read(personaProvider.notifier).choose(_picked),
            child: Text(tr(lang, 'كمّل ك$label', 'Continue as $label')),
          ),
          const SizedBox(height: 10),
          Text(tr(lang, 'تقدر تغيّر دورك في أي وقت من "حسابي"', 'You can change this any time from "Me"'),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: GM.faint)),
        ]),
      ),
    );
  }
}

/// Coaches, owners and sales staff only need a name to start.
class NameSetupScreen extends ConsumerStatefulWidget {
  const NameSetupScreen({super.key});
  @override
  ConsumerState<NameSetupScreen> createState() => _NameSetupScreenState();
}

class _NameSetupScreenState extends ConsumerState<NameSetupScreen> {
  final _name = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => ref.read(personaProvider.notifier).choose(null))),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text(tr(lang, 'اسمك إيه؟', "What's your name?"), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(tr(lang, 'هيظهر لعملائك وللفريق.', 'Clients and your team will see it.'), style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 20),
        TextField(controller: _name, textCapitalization: TextCapitalization.words, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'))),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  final name = _name.text.trim();
                  if (name.length < 2) return;
                  setState(() => _busy = true);
                  try {
                    await ref.read(apiProvider).patch('/me/profile', {'displayName': name});
                    ref.invalidate(meProvider);
                  } catch (e) {
                    if (context.mounted) showError(context, ref, e);
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          child: Text(tr(lang, 'يلا بينا', "Let's go")),
        ),
      ]),
    );
  }
}
