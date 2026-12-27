import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../health/health_sync.dart' show HealthConnectCard;
import '../state.dart';
import 'report_screen.dart';
import '../ui.dart';

/// Progress from real logged data: the member's own, or (with [clientId]) a
/// coach's client's, read-only.
class ProgressScreen extends ConsumerWidget {
  const ProgressScreen({super.key, this.clientId});
  final String? clientId;

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(summaryProvider(clientId));
    ref.invalidate(musclesProvider(clientId));
    ref.invalidate(recordsProvider(clientId));
    ref.invalidate(workoutsProvider(clientId));
    ref.invalidate(measurementsProvider(clientId));
    await ref.read(summaryProvider(clientId).future);
  }

  Future<void> _addWeight(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final w = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'وزن النهارده', "Today's weight")),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(suffixText: 'kg'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text.replaceAll(',', '.'))), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    ctl.dispose();
    if (w == null) return;
    final d = DateTime.now();
    final date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    try {
      await ref.read(apiProvider).put('/me/measurements/$date', {'weightKg': w});
      ref.invalidate(measurementsProvider(null));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final scheme = Theme.of(context).colorScheme;
    final dateFmt = DateFormat.MMMd(lang);
    return RefreshIndicator(
      onRefresh: () => _refresh(ref),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.assessment_outlined),
              label: Text(tr(lang, 'تقرير التقدم', 'Progress report')),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReportScreen(clientId: clientId))),
            ),
          ),
          AsyncView(
            ref.watch(summaryProvider(clientId)),
            onRetry: () => _refresh(ref),
            builder: (s) {
              final maxY = s.weeks.fold<double>(0, (a, w) => w.volumeKg > a ? w.volumeKg : a);
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  StatTile(tr(lang, 'تمارين', 'Workouts'), '${s.workouts}'),
                  const SizedBox(width: 8),
                  StatTile(tr(lang, 'أسابيع ورا بعض', 'Week streak'), '${s.streakWeeks}'),
                  const SizedBox(width: 8),
                  StatTile(tr(lang, 'إجمالي الحجم (طن)', 'Total volume (t)'), (s.volumeKg / 1000).toStringAsFixed(1)),
                ]),
                SectionTitle(tr(lang, 'حجم التمرين كل أسبوع (كجم)', 'Weekly volume (kg)')),
                SizedBox(
                  height: 200,
                  child: BarChart(BarChartData(
                    maxY: maxY == 0 ? 1 : maxY * 1.15,
                    gridData: const FlGridData(show: false),
                    borderData: FlBorderData(show: false),
                    titlesData: FlTitlesData(
                      leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          getTitlesWidget: (v, _) => Text(dateFmt.format(DateTime.parse(s.weeks[v.toInt()].weekStart)), style: const TextStyle(fontSize: 10)),
                        ),
                      ),
                    ),
                    barGroups: [
                      for (var i = 0; i < s.weeks.length; i++)
                        BarChartGroupData(x: i, barRods: [
                          BarChartRodData(toY: s.weeks[i].volumeKg, color: scheme.primary, width: 16, borderRadius: BorderRadius.circular(4)),
                        ]),
                    ],
                  )),
                ),
              ]);
            },
          ),
          SectionTitle(tr(lang, 'أرقامك القياسية', 'Personal records')),
          AsyncView(
            ref.watch(recordsProvider(clientId)),
            builder: (items) {
              final shown = items.where((r) => r.kind != 'max_volume').toList();
              if (shown.isEmpty) return Text(tr(lang, 'سجّل تمارين والأرقام هتظهر هنا.', 'Log workouts and your records show up here.'));
              return Column(children: [
                for (final r in shown.take(15))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.emoji_events_outlined),
                    title: Text(r.name(lang)),
                    subtitle: Text('${recordKindName(r.kind, lang)} · ${dateFmt.format(r.achievedAt)}'),
                    trailing: Text(r.kind == 'max_reps' ? '${r.value.round()}' : '${fmtKg(r.value)} kg'),
                  ),
              ]);
            },
          ),
          MuscleMapCard(clientId: clientId),
          if (clientId == null) const HealthConnectCard(),
          SectionTitle(
            tr(lang, 'الوزن', 'Body weight'),
            trailing: clientId == null ? TextButton.icon(onPressed: () => _addWeight(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'سجّل', 'Add'))) : null,
          ),
          AsyncView(
            ref.watch(measurementsProvider(clientId)),
            builder: (items) {
              final pts = items.where((m) => m.weightKg != null).toList().reversed.toList();
              if (pts.isEmpty) return Text(tr(lang, 'مفيش قياسات لسه.', 'No measurements yet.'));
              if (pts.length == 1) return Text('${fmtKg(pts.first.weightKg!)} kg · ${pts.first.date}');
              return SizedBox(
                height: 160,
                child: LineChart(LineChartData(
                  gridData: const FlGridData(show: false),
                  borderData: FlBorderData(show: false),
                  titlesData: const FlTitlesData(
                    rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    bottomTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  lineBarsData: [
                    LineChartBarData(
                      spots: [for (var i = 0; i < pts.length; i++) FlSpot(i.toDouble(), pts[i].weightKg!)],
                      color: scheme.primary,
                      isCurved: true,
                      dotData: const FlDotData(show: true),
                    ),
                  ],
                )),
              );
            },
          ),
          SectionTitle(tr(lang, 'آخر التمارين', 'Recent workouts')),
          AsyncView(
            ref.watch(workoutsProvider(clientId)),
            builder: (items) => items.isEmpty
                ? Text(tr(lang, 'لسه مفيش تمارين.', 'No workouts yet.'))
                : Column(children: [
                    for (final w in items)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(DateFormat.yMMMEd(lang).format(w.startedAt)),
                        subtitle: Text(tr(lang, '${w.setCount} سِت · ${w.minutes} دقيقة', '${w.setCount} sets · ${w.minutes} min')),
                        trailing: Text('${w.volumeKg.round()} kg'),
                      ),
                  ]),
          ),
        ],
      ),
    );
  }
}
