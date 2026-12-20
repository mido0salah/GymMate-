import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../payments/payments.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// The digital PT client file (instead of the paper file at the desk), and the
// coach's desk: active clients, what each needs, and this month's pay.

typedef PtFileKey = ({String gymId, String memberId});

final ptFileProvider = FutureProvider.family<Map<String, dynamic>, PtFileKey>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/members/${k.memberId}/pt-file') as Map<String, dynamic>;
});
final coachDeskProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/pt/my-desk') as Map<String, dynamic>;
});

String _n(num v) => v % 1 == 0 ? v.toInt().toString() : v.toStringAsFixed(1);
String _signed(num v) => v > 0 ? '+${_n(v)}' : _n(v);

class PtFileScreen extends ConsumerWidget {
  const PtFileScreen({super.key, required this.gym, required this.memberId});
  final GymInfo gym;
  final String memberId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final key = (gymId: gym.id, memberId: memberId);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'ملف التدريب', 'Training file'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final added = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => AssessmentScreen(gym: gym, memberId: memberId)));
          if (added == true) ref.invalidate(ptFileProvider(key));
        },
        icon: const Icon(Icons.straighten),
        label: Text(tr(lang, 'قياس جديد', 'New assessment')),
      ),
      body: AsyncView(
        ref.watch(ptFileProvider(key)),
        onRetry: () => ref.invalidate(ptFileProvider(key)),
        builder: (f) => RefreshIndicator(
          onRefresh: () => ref.refresh(ptFileProvider(key).future),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: _body(context, lang, f)),
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, String lang, Map<String, dynamic> f) {
    final m = f['member'] as Map<String, dynamic>;
    final df = DateFormat.yMMMd(lang);
    final renewal = f['renewal'] as Map<String, dynamic>?;
    final change = f['change'] as Map<String, dynamic>?;
    final latest = f['latest'] as Map<String, dynamic>?;
    final assessments = (f['assessments'] as List).cast<Map<String, dynamic>>();
    final packages = (f['packages'] as List).cast<Map<String, dynamic>>();
    final payments = (f['payments'] as List?)?.cast<Map<String, dynamic>>();
    return [
      Text(m['name'] as String, style: Theme.of(context).textTheme.headlineSmall),
      Text(
        [
          if (m['phone'] != null) m['phone'] as String,
          tr(lang, 'عضو من ${df.format(DateTime.parse(m['memberSince'] as String).toLocal())}', 'Member since ${df.format(DateTime.parse(m['memberSince'] as String).toLocal())}'),
          if (m['usesApp'] == true)
            tr(lang, '${m['appWorkouts30d']} تمرين في الأبلكيشن آخر 30 يوم', '${m['appWorkouts30d']} app workouts in 30 days')
          else
            tr(lang, 'مش على الأبلكيشن', 'Not on the app'),
        ].join(' · '),
        style: const TextStyle(color: GM.muted),
      ),
      if (renewal != null && renewal['due'] == true) ...[
        const SizedBox(height: 12),
        Panel(
          color: GM.warnBg,
          child: Text(
            tr(lang, 'وقت التجديد: فاضل ${renewal['sessionsLeft']} جلسة والباقة بتخلص ${renewal['endsOn']}', 'Time to renew: ${renewal['sessionsLeft']} sessions left, ends ${renewal['endsOn']}'),
            style: const TextStyle(color: GM.warn, fontWeight: FontWeight.w700),
          ),
        ),
      ],
      SectionTitle(tr(lang, 'الهدف والإصابات', 'Goals and injuries')),
      Text((f['goals'] as String).isEmpty ? tr(lang, 'لسه مفيش هدف مكتوب. سجّل أول قياس.', 'No goal written yet. Record the first assessment.') : f['goals'] as String),
      if ((f['injuries'] as String).isNotEmpty) Text(tr(lang, 'إصابات: ${f['injuries']}', 'Injuries: ${f['injuries']}'), style: const TextStyle(color: GM.warn)),
      if (latest != null) ...[
        SectionTitle(tr(lang, 'آخر قياس (${latest['takenOn']})', 'Latest (${latest['takenOn']})')),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (k, ar, en, unit) in const [
            ('weightKg', 'الوزن', 'Weight', 'kg'), ('bodyFatPct', 'الدهون', 'Body fat', '%'), ('muscleKg', 'العضل', 'Muscle', 'kg'), ('waistCm', 'الوسط', 'Waist', 'cm'),
          ])
            if (latest[k] != null)
              _Stat(
                label: tr(lang, ar, en),
                value: '${_n(latest[k] as num)} $unit',
                delta: change?[k] == null ? null : '${_signed(change![k] as num)} ${tr(lang, 'من البداية', 'since start')}',
              ),
        ]),
      ],
      if (assessments.isNotEmpty) ...[
        SectionTitle(tr(lang, 'القياسات', 'Assessments')),
        for (final a in assessments)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(a['kind'] == 'initial' ? Icons.flag_outlined : Icons.straighten),
            title: Text('${a['takenOn']}${a['kind'] == 'initial' ? ' · ${tr(lang, 'القياس الأول', 'First assessment')}' : ''}'),
            subtitle: Text([
              if (a['weightKg'] != null) '${_n(a['weightKg'] as num)} kg',
              if (a['bodyFatPct'] != null) '${_n(a['bodyFatPct'] as num)}% ${tr(lang, 'دهون', 'fat')}',
              if (a['muscleKg'] != null) '${_n(a['muscleKg'] as num)} kg ${tr(lang, 'عضل', 'muscle')}',
              if (a['waistCm'] != null) '${tr(lang, 'وسط', 'waist')} ${_n(a['waistCm'] as num)}',
              if ((a['notes'] as String).isNotEmpty) a['notes'] as String,
            ].join(' · ')),
          ),
      ],
      SectionTitle(tr(lang, 'الباقات والجلسات', 'Packages and sessions')),
      if (packages.isEmpty) Text(tr(lang, 'مفيش باقات تدريب شخصي.', 'No PT packages.')),
      for (final p in packages)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Panel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text((lang == 'ar' ? p['nameAr'] : p['nameEn']) as String, style: const TextStyle(fontWeight: FontWeight.w800))),
                Pill(tr(lang, '${p['sessionsUsed']}/${p['sessionsTotal']}', '${p['sessionsUsed']}/${p['sessionsTotal']}')),
              ]),
              Text(
                [
                  '${p['startsOn']} → ${p['endsOn']}',
                  if (p['coachName'] != null) p['coachName'] as String,
                  if (p['balance'] != null && (p['balance'] as num) > 0) tr(lang, 'باقي ${egp(p['balance'] as num, lang)}', '${egp(p['balance'] as num, lang)} due'),
                  if (p['coachEarned'] != null) tr(lang, 'نصيب الكوتش ${egp(p['coachEarned'] as num, lang)}', 'Coach earned ${egp(p['coachEarned'] as num, lang)}'),
                ].join(' · '),
                style: const TextStyle(color: GM.muted),
              ),
              for (final s in (p['sessions'] as List).cast<Map<String, dynamic>>().take(12))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${df.format(DateTime.parse(s['scheduledAt'] as String).toLocal())} · ${_sessionStatus(s['status'] as String, lang)}${(s['note'] as String).isEmpty ? '' : ' · ${s['note']}'}',
                  ),
                ),
            ]),
          ),
        ),
      if (payments != null && payments.isNotEmpty) ...[
        SectionTitle(tr(lang, 'المدفوعات', 'Payments')),
        for (final p in payments)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(egp(p['amount'] as num, lang)),
            subtitle: Text('#${p['receiptNo']} · ${df.format(DateTime.parse(p['createdAt'] as String).toLocal())}'),
          ),
      ],
    ];
  }
}

String _sessionStatus(String s, String lang) => switch (s) {
      'done' => tr(lang, 'اتعملت', 'Done'),
      'no_show' => tr(lang, 'مجاش', 'No-show'),
      'cancelled' => tr(lang, 'اتلغت', 'Cancelled'),
      _ => tr(lang, 'محجوزة', 'Booked'),
    };

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, this.delta});
  final String label, value;
  final String? delta;
  @override
  Widget build(BuildContext context) => Container(
        width: 150,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: GM.surface, borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(color: GM.muted, fontSize: 12)),
          Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          if (delta != null) Text(delta!, style: const TextStyle(fontSize: 12, color: GM.good)),
        ]),
      );
}

/// Record an assessment: measurements and InBody numbers, goals, injuries, notes.
class AssessmentScreen extends ConsumerStatefulWidget {
  const AssessmentScreen({super.key, required this.gym, required this.memberId});
  final GymInfo gym;
  final String memberId;
  @override
  ConsumerState<AssessmentScreen> createState() => _AssessmentScreenState();
}

class _AssessmentScreenState extends ConsumerState<AssessmentScreen> {
  static const _fields = [
    ('weightKg', 'الوزن (كجم)', 'Weight (kg)'), ('bodyFatPct', 'نسبة الدهون (%)', 'Body fat (%)'), ('muscleKg', 'كتلة العضل (كجم)', 'Muscle mass (kg)'),
    ('waistCm', 'الوسط (سم)', 'Waist (cm)'), ('chestCm', 'الصدر (سم)', 'Chest (cm)'), ('hipsCm', 'الأرداف (سم)', 'Hips (cm)'),
    ('armCm', 'الدراع (سم)', 'Arm (cm)'), ('thighCm', 'الفخد (سم)', 'Thigh (cm)'), ('restingHr', 'النبض وقت الراحة', 'Resting heart rate'),
  ];
  final _c = {for (final f in _fields) f.$1: TextEditingController()};
  final _goals = TextEditingController(), _injuries = TextEditingController(), _notes = TextEditingController();
  bool _initial = false, _busy = false;

  @override
  void dispose() {
    for (final c in [..._c.values, _goals, _injuries, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/gyms/${widget.gym.id}/members/${widget.memberId}/pt-file/assessments', {
        'kind': _initial ? 'initial' : 'check',
        for (final e in _c.entries)
          if (num.tryParse(e.value.text.trim()) != null) e.key: e.key == 'restingHr' ? int.parse(e.value.text.trim()) : num.parse(e.value.text.trim()),
        'goals': _goals.text.trim(), 'injuries': _injuries.text.trim(), 'notes': _notes.text.trim(),
      });
      if (!mounted) return;
      toast(context, tr(lang, 'اتسجّل', 'Saved'));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'قياس جديد', 'New assessment'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _initial,
          onChanged: (v) => setState(() => _initial = v),
          title: Text(tr(lang, 'ده القياس الأول (بداية الاشتراك)', 'This is the first assessment (start of training)')),
        ),
        for (final f in _fields)
          TextField(controller: _c[f.$1], keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, f.$2, f.$3))),
        TextField(controller: _goals, maxLength: 500, decoration: InputDecoration(labelText: tr(lang, 'الهدف', 'Goal'))),
        TextField(controller: _injuries, maxLength: 500, decoration: InputDecoration(labelText: tr(lang, 'إصابات أو حاجات لازم ناخد بالنا منها', 'Injuries or things to watch'))),
        TextField(controller: _notes, maxLength: 1000, maxLines: 3, decoration: InputDecoration(labelText: tr(lang, 'ملاحظات الكوتش', 'Coach notes'))),
        const SizedBox(height: 12),
        FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
      ]),
    );
  }
}

/// A coach's day: clients and what each needs, and this month's pay.
class CoachDeskScreen extends ConsumerWidget {
  const CoachDeskScreen({super.key, required this.gym});
  final GymInfo gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'ملفات عملائي', 'My clients'))),
      body: AsyncView(
        ref.watch(coachDeskProvider(gym.id)),
        onRetry: () => ref.invalidate(coachDeskProvider(gym.id)),
        builder: (d) {
          final clients = (d['clients'] as List).cast<Map<String, dynamic>>();
          return RefreshIndicator(
            onRefresh: () => ref.refresh(coachDeskProvider(gym.id).future),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                _Stat(label: tr(lang, 'عملاء نشطين', 'Active clients'), value: '${d['activeClients']}'),
                _Stat(label: tr(lang, 'جلسات الأسبوع ده', 'Sessions this week'), value: '${d['sessionsThisWeek']}'),
                _Stat(label: tr(lang, 'جلسات الشهر', 'Done this month'), value: '${d['doneThisMonth']}'),
                _Stat(label: tr(lang, 'أرباحي الشهر ده', 'My pay this month'), value: egp(d['earnedThisMonth'] as num, lang)),
              ]),
              SectionTitle(tr(lang, 'العملاء', 'Clients')),
              if (clients.isEmpty) Text(tr(lang, 'مفيش عملاء تدريب شخصي دلوقتي.', 'No PT clients right now.')),
              for (final c in clients)
                Card(
                  child: ListTile(
                    title: Text(c['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(lang, 'فاضل ${c['sessionsLeft']} جلسة · لحد ${c['endsOn']}', '${c['sessionsLeft']} sessions left · until ${c['endsOn']}')),
                      if ((c['needs'] as List).isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(spacing: 6, runSpacing: 4, children: [
                            for (final n in (c['needs'] as List).cast<String>())
                              Pill(
                                switch (n) {
                                  'assessment' => tr(lang, 'محتاج قياس', 'Needs an assessment'),
                                  'renewal' => tr(lang, 'قرب يجدد', 'Renewal due'),
                                  _ => tr(lang, 'مفيش جلسة محجوزة', 'Nothing booked'),
                                },
                                fg: GM.warn,
                                bg: GM.warnBg,
                              ),
                          ]),
                        ),
                    ]),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtFileScreen(gym: gym, memberId: c['memberId'] as String))),
                  ),
                ),
            ]),
          );
        },
      ),
    );
  }
}
