import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../ui.dart';

// Challenges with a leaderboard: a coach runs one for their clients, a gym for
// its members. Scores come from workouts and visits already logged.

class Challenge {
  Challenge(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get ownerName => json['ownerName'] as String;
  String get ownerKind => json['ownerKind'] as String;
  String get title => json['title'] as String;
  String get description => json['description'] as String;
  String get metric => json['metric'] as String;
  double? get goal => (json['goal'] as num?)?.toDouble();
  String get prize => json['prize'] as String;
  String get startsOn => json['startsOn'] as String;
  String get endsOn => json['endsOn'] as String;
  String get phase => json['phase'] as String;
  int get participants => json['participants'] as int;
  bool get joined => json['joined'] as bool;
  double? get myScore => (json['myScore'] as num?)?.toDouble();
  int? get myRank => json['myRank'] as int?;
  List<Map<String, dynamic>> get top => [for (final r in json['top'] as List) r as Map<String, dynamic>];
}

String metricName(String m, String lang) => switch (m) {
      'workouts' => tr(lang, 'عدد التمارين', 'Workouts'),
      'volume_kg' => tr(lang, 'إجمالي الأوزان (كجم)', 'Total volume (kg)'),
      'minutes' => tr(lang, 'دقايق التمرين', 'Training minutes'),
      'pass_visits' => tr(lang, 'زيارات GymMate Pass', 'GymMate Pass visits'),
      _ => tr(lang, 'زيارات الجيم', 'Gym visits'),
    };

String _score(double v) => v == v.roundToDouble() ? NumberFormat.decimalPattern().format(v.round()) : v.toStringAsFixed(1);
String _medal(int rank) => switch (rank) { 1 => '🥇', 2 => '🥈', 3 => '🥉', _ => '$rank' };

final myChallengesProvider = FutureProvider<List<Challenge>>((ref) async {
  final res = await ref.watch(apiProvider).get('/me/challenges') as Map<String, dynamic>;
  return [for (final c in res['items'] as List) Challenge(c as Map<String, dynamic>)];
});

final challengeProvider = FutureProvider.family<Challenge, String>((ref, id) async {
  return Challenge(await ref.watch(apiProvider).get('/challenges/$id') as Map<String, dynamic>);
});

final ownedChallengesProvider = FutureProvider.family<List<Challenge>, String>((ref, basePath) async {
  final res = await ref.watch(apiProvider).get(basePath) as Map<String, dynamic>;
  return [for (final c in res['items'] as List) Challenge(c as Map<String, dynamic>)];
});

/// The member's live challenges, on the Train tab. Nothing when there are none.
class ChallengesStrip extends ConsumerWidget {
  const ChallengesStrip({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final list = ref.watch(myChallengesProvider).value ?? const [];
    final shown = list.where((c) => c.phase != 'cancelled').take(3).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'التحديات 🏆', 'Challenges 🏆')),
      for (final c in shown)
        Card(
          child: ListTile(
            leading: const Icon(Icons.emoji_events_outlined, size: 30),
            title: Text(c.title),
            subtitle: Text(c.joined
                ? tr(lang, '${c.ownerName} · مركزك ${c.myRank ?? '-'} من ${c.participants} · ${_score(c.myScore ?? 0)}', '${c.ownerName} · you are #${c.myRank ?? '-'} of ${c.participants} · ${_score(c.myScore ?? 0)}')
                : tr(lang, '${c.ownerName} · ${metricName(c.metric, lang)} · ${c.participants} مشترك', '${c.ownerName} · ${metricName(c.metric, lang)} · ${c.participants} joined')),
            trailing: c.joined ? const Icon(Icons.chevron_right) : Chip(label: Text(tr(lang, 'اشترك', 'Join'))),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChallengeScreen(id: c.id))),
          ),
        ),
    ]);
  }
}

class ChallengeScreen extends ConsumerStatefulWidget {
  const ChallengeScreen({super.key, required this.id});
  final String id;
  @override
  ConsumerState<ChallengeScreen> createState() => _ChallengeScreenState();
}

class _ChallengeScreenState extends ConsumerState<ChallengeScreen> {
  bool _busy = false;

  Future<void> _toggle(Challenge c) async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/me/challenges/${c.id}/${c.joined ? 'leave' : 'join'}');
      ref.invalidate(challengeProvider(c.id));
      ref.invalidate(myChallengesProvider);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'التحدي', 'Challenge'))),
      body: AsyncView(
        ref.watch(challengeProvider(widget.id)),
        onRetry: () => ref.invalidate(challengeProvider(widget.id)),
        builder: (c) => RefreshIndicator(
          onRefresh: () async => ref.invalidate(challengeProvider(widget.id)),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text(c.title, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text('${c.ownerName} · ${c.startsOn} → ${c.endsOn}'),
            if (c.description.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(c.description)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, children: [
              Chip(avatar: const Icon(Icons.leaderboard_outlined, size: 18), label: Text(metricName(c.metric, lang))),
              if (c.goal != null) Chip(avatar: const Icon(Icons.flag_outlined, size: 18), label: Text(tr(lang, 'الهدف ${_score(c.goal!)}', 'Goal ${_score(c.goal!)}'))),
              if (c.prize.isNotEmpty) Chip(avatar: const Text('🎁'), label: Text(c.prize)),
              Chip(label: Text(switch (c.phase) {
                'live' => tr(lang, 'شغال دلوقتي', 'Live'),
                'upcoming' => tr(lang, 'لسه مبدأش', 'Starts soon'),
                'ended' => tr(lang, 'خلص', 'Ended'),
                _ => tr(lang, 'اتلغى', 'Cancelled'),
              })),
            ]),
            if (c.ownerKind == 'gym' || c.phase == 'live' || c.phase == 'upcoming' || c.joined)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: c.joined
                    ? OutlinedButton(onPressed: _busy ? null : () => _toggle(c), child: Text(tr(lang, 'انسحب من التحدي', 'Leave the challenge')))
                    : FilledButton.icon(
                        onPressed: _busy || c.phase == 'ended' || c.phase == 'cancelled' ? null : () => _toggle(c),
                        icon: const Icon(Icons.emoji_events),
                        label: Text(tr(lang, 'اشترك في التحدي', 'Join the challenge')),
                      ),
              ),
            if (c.ownerKind == 'corporate' && !c.joined)
              Text(tr(lang, 'لو اشتركت، اسمك ونتيجتك هيظهروا للزمايل اللي اشتركوا ولمسؤولين الشركة. الاشتراك اختياري.',
                  'If you join, your name and score show to colleagues who joined and to your company\'s managers. Joining is optional.'), style: theme.textTheme.bodySmall),
            SectionTitle(tr(lang, 'الترتيب (${c.participants})', 'Leaderboard (${c.participants})')),
            if (c.top.isEmpty) Text(tr(lang, 'لسه محدش اشترك. كن الأول!', 'Nobody joined yet. Be the first!')),
            for (final r in c.top)
              Card(
                color: r['me'] == true ? theme.colorScheme.primaryContainer : null,
                child: ListTile(
                  leading: CircleAvatar(child: Text(_medal(r['rank'] as int))),
                  title: Text(r['me'] == true ? tr(lang, '${r['name']} (إنت)', '${r['name']} (you)') : r['name'] as String),
                  subtitle: c.goal == null ? null : LinearProgressIndicator(value: ((r['score'] as num) / c.goal!).clamp(0, 1).toDouble()),
                  trailing: Text('${_score((r['score'] as num).toDouble())}${r['done'] == true ? ' ✅' : ''}', style: theme.textTheme.titleMedium),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// The coach's, the gym's or the company's challenges. [basePath] is `/coach/challenges`, `/gyms/<id>/challenges` or `/corporate/<id>/challenges`.
class OwnerChallengesScreen extends ConsumerWidget {
  const OwnerChallengesScreen({super.key, required this.basePath, required this.forGym, this.forCompany = false});
  final String basePath;
  final bool forGym, forCompany;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'التحديات', 'Challenges'))),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: Text(tr(lang, 'تحدي جديد', 'New challenge')),
        onPressed: () async {
          final made = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => NewChallengeScreen(basePath: basePath, forGym: forGym, forCompany: forCompany)));
          if (made == true) ref.invalidate(ownedChallengesProvider(basePath));
        },
      ),
      body: AsyncView(
        ref.watch(ownedChallengesProvider(basePath)),
        onRetry: () => ref.invalidate(ownedChallengesProvider(basePath)),
        builder: (list) => list.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(forCompany
                    ? tr(lang, 'اعمل تحدي للموظفين (مثلاً أكتر زيارات بالباس في الشهر) وهيوصلهم إشعار. الاشتراك اختياري، واللوحة بتوري اللي اشتركوا بس.',
                        'Start a challenge for employees (e.g. most pass visits this month); they get a notification. Joining is their choice, and the board shows only those who joined.')
                    : forGym
                    ? tr(lang, 'اعمل تحدي للأعضاء (مثلاً أكتر زيارات في الشهر) وهيوصلهم إشعار. التحديات بتخلي الناس تيجي أكتر وتجدد.',
                        'Start a challenge for members (e.g. most visits this month); they get a notification. Challenges bring people in more often and help renewals.')
                    : tr(lang, 'اعمل تحدي لعملائك (مثلاً أكتر تمارين في الشهر) وهيوصلهم إشعار.', 'Start a challenge for your clients (e.g. most workouts this month); they get a notification.')),
              )
            : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), children: [
                for (final c in list)
                  Card(
                    child: ListTile(
                      title: Text(c.title),
                      subtitle: Text('${metricName(c.metric, lang)} · ${c.startsOn} → ${c.endsOn} · ${tr(lang, '${c.participants} مشترك', '${c.participants} joined')}'
                          '${c.top.isEmpty ? '' : '\n${tr(lang, 'الأول', 'Leader')}: ${c.top.first['name']} (${_score((c.top.first['score'] as num).toDouble())})'}'),
                      isThreeLine: c.top.isNotEmpty,
                      trailing: c.phase == 'cancelled'
                          ? Text(tr(lang, 'اتلغى', 'Cancelled'))
                          : PopupMenuButton<String>(
                              onSelected: (_) async {
                                try {
                                  await ref.read(apiProvider).post('$basePath/${c.id}/cancel');
                                  ref.invalidate(ownedChallengesProvider(basePath));
                                } catch (e) {
                                  if (context.mounted) showError(context, ref, e);
                                }
                              },
                              itemBuilder: (_) => [PopupMenuItem(value: 'cancel', child: Text(tr(lang, 'الغي التحدي', 'Cancel challenge')))],
                            ),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChallengeScreen(id: c.id))),
                    ),
                  ),
              ]),
      ),
    );
  }
}

class NewChallengeScreen extends ConsumerStatefulWidget {
  const NewChallengeScreen({super.key, required this.basePath, required this.forGym, this.forCompany = false});
  final String basePath;
  final bool forGym, forCompany;
  @override
  ConsumerState<NewChallengeScreen> createState() => _NewChallengeScreenState();
}

class _NewChallengeScreenState extends ConsumerState<NewChallengeScreen> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _goal = TextEditingController();
  final _prize = TextEditingController();
  late String _metric = widget.forCompany ? 'pass_visits' : widget.forGym ? 'check_ins' : 'workouts';
  DateTime _start = DateTime.now();
  int _days = 30;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_title, _desc, _goal, _prize]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    if (_title.text.trim().length < 2) {
      toast(context, tr(lang, 'اكتب اسم التحدي', 'Give the challenge a name'));
      return;
    }
    setState(() => _busy = true);
    try {
      final fmt = DateFormat('yyyy-MM-dd');
      final goal = double.tryParse(_goal.text.replaceAll(',', '.'));
      final res = await ref.read(apiProvider).post(widget.basePath, {
        'title': _title.text.trim(), 'description': _desc.text.trim(), 'metric': _metric, 'goal': goal != null && goal > 0 ? goal : null, 'prize': _prize.text.trim(),
        'startsOn': fmt.format(_start), 'endsOn': fmt.format(_start.add(Duration(days: _days - 1))),
      }) as Map<String, dynamic>;
      if (!mounted) return;
      toast(context, tr(lang, 'التحدي بدأ ووصل لـ ${res['reached']}', 'Challenge started; ${res['reached']} people notified'));
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final metrics = ['workouts', 'minutes', 'volume_kg', if (widget.forGym) 'check_ins', if (widget.forCompany) 'pass_visits'];
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تحدي جديد', 'New challenge'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _title, maxLength: 80, decoration: InputDecoration(labelText: tr(lang, 'اسم التحدي', 'Name'), hintText: tr(lang, 'تحدي يناير 💪', 'January challenge 💪'))),
        TextField(controller: _desc, maxLength: 500, maxLines: 2, decoration: InputDecoration(labelText: tr(lang, 'وصف (اختياري)', 'Description (optional)'))),
        const SizedBox(height: 8),
        Text(tr(lang, 'بيتحسب بـ', 'Scored by'), style: Theme.of(context).textTheme.titleSmall),
        Wrap(spacing: 6, children: [
          for (final m in metrics) ChoiceChip(label: Text(metricName(m, lang)), selected: _metric == m, onSelected: (_) => setState(() => _metric = m)),
        ]),
        const SizedBox(height: 8),
        TextField(controller: _goal, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'الهدف (اختياري)، مثلاً 20', 'Goal (optional), e.g. 20'))),
        TextField(controller: _prize, maxLength: 120, decoration: InputDecoration(labelText: tr(lang, 'الجايزة (اختياري)', 'Prize (optional)'), hintText: tr(lang, 'شهر مجاني', 'A free month'))),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr(lang, 'يبدأ', 'Starts')),
          trailing: Text(DateFormat.yMMMd(lang).format(_start)),
          onTap: () async {
            final d = await showDatePicker(context: context, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 60)), initialDate: _start);
            if (d != null) setState(() => _start = d);
          },
        ),
        Text(tr(lang, 'المدة: $_days يوم', 'Length: $_days days')),
        Slider(value: _days.toDouble(), min: 7, max: 90, divisions: 83, label: '$_days', onChanged: (v) => setState(() => _days = v.round())),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: _busy ? null : _save, icon: const Icon(Icons.emoji_events), label: Text(tr(lang, 'ابدأ وابعت إشعار', 'Start and notify'))),
      ]),
    );
  }
}
