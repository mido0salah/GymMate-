import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/recovery.dart';
import '../state.dart';
import '../ui.dart';

/// Progress report for a period: training, records, weight and food. The
/// member's own, or (with [clientId]) a coach's client's, ready to send on WhatsApp.
final reportProvider = FutureProvider.family<Map<String, dynamic>, (String?, int)>((ref, k) async {
  final (clientId, days) = k;
  final base = clientId == null ? '/me' : '/coach/clients/$clientId';
  return await ref.watch(apiProvider).get('$base/report', query: {'days': '$days'}) as Map<String, dynamic>;
});

String reportText(Map<String, dynamic> r, String lang, {String? name}) {
  final w = r['weight'] as Map<String, dynamic>;
  final f = r['food'] as Map<String, dynamic>;
  final change = (w['change'] as num?)?.toDouble();
  final lines = <String>[
    tr(lang, '📊 تقرير التقدم${name == null ? '' : ' · $name'} (آخر ${r['days']} يوم)', '📊 Progress report${name == null ? '' : ' · $name'} (last ${r['days']} days)'),
    tr(lang, '🏋️ ${r['workouts']} تمرين (${r['workoutsPerWeek']} في الأسبوع) · ${r['minutes']} دقيقة', '🏋️ ${r['workouts']} workouts (${r['workoutsPerWeek']} a week) · ${r['minutes']} min'),
    tr(lang, '💪 إجمالي الأوزان ${r['volumeKg']} كجم', '💪 Total volume ${r['volumeKg']} kg'),
    if (change != null) tr(lang, '⚖️ الوزن ${w['start']} ← ${w['end']} كجم (${change > 0 ? '+' : ''}$change)', '⚖️ Weight ${w['start']} → ${w['end']} kg (${change > 0 ? '+' : ''}$change)'),
    if ((f['loggedDays'] as int) > 0)
      tr(lang, '🍽️ متوسط ${f['avgCalories']} سعر و${f['avgProteinG']} ج بروتين (${f['loggedDays']} يوم متسجل)',
          '🍽️ Avg ${f['avgCalories']} kcal and ${f['avgProteinG']} g protein (${f['loggedDays']} days logged)'),
    for (final p in (r['records'] as List).take(3))
      '🏆 ${lang == 'ar' ? (p as Map)['nameAr'] : (p as Map)['nameEn']}: ${fmtKg((p['value'] as num).toDouble())} ${tr(lang, 'كجم', 'kg')}',
    tr(lang, 'من GymMate', 'via GymMate'),
  ];
  return lines.join('\n');
}

class ReportScreen extends ConsumerStatefulWidget {
  const ReportScreen({super.key, this.clientId, this.clientName});
  final String? clientId;
  final String? clientName;
  @override
  ConsumerState<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends ConsumerState<ReportScreen> {
  int _days = 30;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final key = (widget.clientId, _days);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تقرير التقدم', 'Progress report'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SegmentedButton<int>(
          segments: [
            ButtonSegment(value: 7, label: Text(tr(lang, 'أسبوع', 'Week'))),
            ButtonSegment(value: 30, label: Text(tr(lang, 'شهر', 'Month'))),
            ButtonSegment(value: 90, label: Text(tr(lang, '3 شهور', '3 months'))),
          ],
          selected: {_days},
          onSelectionChanged: (s) => setState(() => _days = s.first),
        ),
        const SizedBox(height: 12),
        AsyncView(
          ref.watch(reportProvider(key)),
          onRetry: () => ref.invalidate(reportProvider(key)),
          builder: (r) {
            final w = r['weight'] as Map<String, dynamic>;
            final f = r['food'] as Map<String, dynamic>;
            final change = (w['change'] as num?)?.toDouble();
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                StatTile(tr(lang, 'تمارين', 'Workouts'), '${r['workouts']}'),
                const SizedBox(width: 8),
                StatTile(tr(lang, 'في الأسبوع', 'Per week'), '${r['workoutsPerWeek']}'),
                const SizedBox(width: 8),
                StatTile(tr(lang, 'دقايق', 'Minutes'), '${r['minutes']}'),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                StatTile(tr(lang, 'الأوزان (طن)', 'Volume (t)'), ((r['volumeKg'] as num) / 1000).toStringAsFixed(1)),
                const SizedBox(width: 8),
                StatTile(tr(lang, 'تغيّر الوزن', 'Weight change'), change == null ? '—' : '${change > 0 ? '+' : ''}${fmtKg(change)}'),
                const SizedBox(width: 8),
                StatTile(tr(lang, 'متوسط السعرات', 'Avg kcal'), f['avgCalories'] == null ? '—' : '${f['avgCalories']}'),
              ]),
              SectionTitle(tr(lang, 'أرقام قياسية جديدة', 'New records')),
              if ((r['records'] as List).isEmpty) Text(tr(lang, 'مفيش أرقام جديدة في الفترة دي', 'No new records in this period')),
              for (final p in r['records'] as List)
                ListTile(
                  dense: true,
                  leading: const Text('🏆', style: TextStyle(fontSize: 20)),
                  title: Text(lang == 'ar' ? (p as Map)['nameAr'] as String : (p as Map)['nameEn'] as String),
                  trailing: Text('${fmtKg((p['value'] as num).toDouble())} ${tr(lang, 'كجم', 'kg')}', style: theme.textTheme.titleMedium),
                ),
              if ((f['loggedDays'] as int) > 0) ...[
                SectionTitle(tr(lang, 'الأكل', 'Food')),
                Text(tr(lang, '${f['loggedDays']} يوم متسجل · بروتين ${f['avgProteinG']} ج في اليوم${f['avgWaterMl'] == null ? '' : ' · مية ${f['avgWaterMl']} مل'}',
                    '${f['loggedDays']} days logged · protein ${f['avgProteinG']} g a day${f['avgWaterMl'] == null ? '' : ' · water ${f['avgWaterMl']} ml'}')),
              ],
              const SizedBox(height: 20),
              FilledButton.icon(
                icon: const Icon(Icons.share),
                label: Text(tr(lang, 'ابعته على واتساب', 'Send on WhatsApp')),
                onPressed: () => launchUrl(
                  Uri.parse('https://wa.me/?text=${Uri.encodeComponent(reportText(r, lang, name: widget.clientName))}'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ]);
          },
        ),
      ]),
    );
  }
}

final musclesProvider = FutureProvider.family<List<Map<String, dynamic>>, String?>((ref, clientId) async {
  final base = clientId == null ? '/me' : '/coach/clients/$clientId';
  final r = await ref.watch(apiProvider).get('$base/muscles', query: {'days': '7'}) as Map<String, dynamic>;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

/// Each main muscle coloured by how recovered it is, with this week's sets.
class MuscleMapCard extends ConsumerWidget {
  const MuscleMapCard({super.key, this.clientId});
  final String? clientId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final data = ref.watch(musclesProvider(clientId)).value;
    if (data == null) return const SizedBox.shrink();
    final by = {for (final m in data) m['muscle'] as String: m};
    final now = DateTime.now();
    Color colorFor(int pct) => pct < 50 ? Colors.redAccent : pct < 90 ? Colors.amber : Colors.green;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr(lang, 'خريطة العضلات (آخر 7 أيام)', 'Muscle map (last 7 days)'), style: Theme.of(context).textTheme.titleMedium),
          Text(tr(lang, '🔴 لسه متعبة · 🟡 بتريّح · 🟢 جاهزة', '🔴 tired · 🟡 recovering · 🟢 ready'), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in mainMuscles)
              Builder(builder: (context) {
                final x = by[m];
                final sets = x == null ? 0 : x['sets'] as int;
                final pct = x == null ? 100 : recoveryPct(lastTrained: DateTime.parse(x['lastTrainedAt'] as String), sets: sets, now: now);
                return Chip(
                  backgroundColor: colorFor(pct).withValues(alpha: 0.18),
                  side: BorderSide(color: colorFor(pct)),
                  label: Text(x == null ? muscleName(m, lang) : '${muscleName(m, lang)} · $sets ${tr(lang, 'سِت', 'sets')}'),
                );
              }),
          ]),
        ]),
      ),
    );
  }
}
