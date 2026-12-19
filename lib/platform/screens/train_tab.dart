import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import '../community/community.dart';
import 'workout_screen.dart';
import '../gym/my_gym_screen.dart';
import '../ai/ai_screens.dart';
import '../challenges/challenges.dart';

class TrainTab extends ConsumerWidget {
  const TrainTab({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(myChallengesProvider);
    ref.invalidate(programsProvider);
    ref.invalidate(programProvider);
    await ref.read(activeProgramProvider.future);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final active = ref.watch(activeProgramProvider);
    final me = ref.watch(meProvider).value;
    return RefreshIndicator(
      onRefresh: () => _refresh(ref),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            Expanded(child: Text(tr(lang, 'أهلاً ${me?.displayName ?? ''} 👋', 'Hi ${me?.displayName ?? ''} 👋'), style: Theme.of(context).textTheme.headlineSmall)),
            const CommunityButton(),
            Builder(builder: (context) {
              final unread = ref.watch(notificationsProvider).value?.$2 ?? 0;
              return IconButton(
                icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.notifications_outlined)),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
              );
            }),
          ]),
          const _GymStrip(),
          const AiShortcuts(),
          const ChallengesStrip(),
          const _PendingSync(),
          AsyncView(
            active,
            onRetry: () => _refresh(ref),
            builder: (p) => p == null ? _NoProgram(lang: lang) : _ActiveProgram(program: p),
          ),
          SectionTitle(tr(lang, 'برامج جاهزة', 'Ready-made programs')),
          AsyncView(
            ref.watch(templatesProvider),
            onRetry: () => ref.invalidate(templatesProvider),
            builder: (list) => Column(children: [for (final t in list) _TemplateCard(template: t)]),
          ),
        ],
      ),
    );
  }
}

class _PendingSync extends StatefulWidget {
  const _PendingSync();
  @override
  State<_PendingSync> createState() => _PendingSyncState();
}

class _PendingSyncState extends State<_PendingSync> {
  int _n = 0;
  @override
  void initState() {
    super.initState();
    Outbox.pending().then((l) => mounted ? setState(() => _n = l.length) : null);
  }

  @override
  Widget build(BuildContext context) => _n == 0
      ? const SizedBox(height: 8)
      : Card(
          child: ListTile(
            leading: const Icon(Icons.cloud_upload_outlined),
            title: Text('$_n'),
            subtitle: const Text('تمارين مستنية النت عشان تترفع · Workouts waiting to upload'),
          ),
        );
}

class _NoProgram extends StatelessWidget {
  const _NoProgram({required this.lang});
  final String lang;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(tr(lang, 'لسه مختارتش برنامج. اختار واحد من تحت أو اطلب كوتش يعملك برنامج.', "You don't have a program yet. Pick one below or ask a coach for one.")),
        ),
      );
}

class _ActiveProgram extends ConsumerWidget {
  const _ActiveProgram({required this.program});
  final Program program;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(program.title(lang), style: theme.textTheme.titleLarge)),
            if (program.source == 'coach') Chip(label: Text(tr(lang, 'من الكوتش', 'From your coach'))),
          ]),
          Text(tr(lang, 'برنامجك الحالي · نسخة ${program.version}', 'Your current program · v${program.version}')),
          const SizedBox(height: 12),
          for (final d in program.days)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(child: Text('${d.index + 1}')),
              title: Text(d.title(lang)),
              subtitle: Text(d.exercises.map((e) => e.name(lang)).take(4).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.play_arrow),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WorkoutScreen(program: program, day: d))),
            ),
        ]),
      ),
    );
  }
}

class _TemplateCard extends ConsumerStatefulWidget {
  const _TemplateCard({required this.template});
  final Program template;
  @override
  ConsumerState<_TemplateCard> createState() => _TemplateCardState();
}

class _TemplateCardState extends ConsumerState<_TemplateCard> {
  bool _busy = false;

  Future<void> _start() async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/program-templates/${widget.template.id}/copy');
      ref.invalidate(programsProvider);
      if (mounted) toast(context, ref.read(langProvider) == 'ar' ? 'بقى برنامجك الحالي' : 'Now your current program');
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final t = widget.template;
    return Card(
      child: ExpansionTile(
        title: Text(t.title(lang)),
        subtitle: Text(tr(lang, '${t.days.length} أيام في الأسبوع', '${t.days.length} days a week')),
        children: [
          for (final d in t.days)
            ListTile(
              dense: true,
              title: Text(d.title(lang)),
              subtitle: Text(d.exercises.map((e) => '${e.name(lang)} ${e.sets}×${e.repsLabel}').join('\n')),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.tonal(onPressed: _busy ? null : _start, child: Text(tr(lang, 'ابدأ البرنامج ده', 'Start this program'))),
          ),
        ],
      ),
    );
  }
}

/// Shortcut to the gym entry QR when the member has an active membership.
class _GymStrip extends ConsumerWidget {
  const _GymStrip();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final gyms = ref.watch(myGymsProvider).value ?? const [];
    final g = gyms.where((x) => x.current != null).firstOrNull;
    if (g == null) return const SizedBox.shrink();
    final m = g.current!;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.qr_code_2, size: 32),
        title: Text(g.gymName),
        subtitle: Text('${m.planName(lang)} · ${membershipStatusName(m.status, lang)}${m.status == 'active' ? ' · ${tr(lang, 'فاضل ${m.daysLeft} يوم', '${m.daysLeft}d left')}' : ''}'),
        trailing: IconButton.filledTonal(
          tooltip: tr(lang, 'كود الدخول', 'Entry QR'),
          icon: const Icon(Icons.login),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberQrScreen(gym: g))),
        ),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberQrScreen(gym: g))),
      ),
    );
  }
}
