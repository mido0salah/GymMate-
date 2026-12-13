import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/workout_session.dart';

/// Sums training volume per ISO week (Monday start), oldest first.
List<(DateTime, double)> weeklyVolume(List<WorkoutSession> sessions, {int weeks = 8, DateTime? now}) {
  final today = now ?? DateTime.now();
  final thisMonday = DateTime(today.year, today.month, today.day).subtract(Duration(days: today.weekday - 1));
  final buckets = <DateTime, double>{
    for (var i = weeks - 1; i >= 0; i--) thisMonday.subtract(Duration(days: 7 * i)): 0,
  };
  for (final s in sessions) {
    final d = DateTime(s.date.year, s.date.month, s.date.day);
    final monday = d.subtract(Duration(days: d.weekday - 1));
    if (buckets.containsKey(monday)) buckets[monday] = buckets[monday]! + s.totalVolume;
  }
  return buckets.entries.map((e) => (e.key, e.value)).toList();
}

class ProgressScreen extends ConsumerWidget {
  const ProgressScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final sessions = ref.watch(sessionsProvider).value ?? const [];
    if (sessions.isEmpty) return Center(child: Text(s.noSessions));

    final weekly = weeklyVolume(sessions);
    final maxY = weekly.map((e) => e.$2).fold<double>(0, (a, b) => b > a ? b : a);
    final totalReps = sessions.fold<int>(0, (a, x) => a + x.totalReps);
    final scheme = Theme.of(context).colorScheme;
    final dateFmt = DateFormat.MMMd(s.lang);

    Widget stat(String label, String value) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                Text(value, style: Theme.of(context).textTheme.headlineSmall),
                Text(label),
              ]),
            ),
          ),
        );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(children: [
          stat(s.totalWorkouts, '${sessions.length}'),
          const SizedBox(width: 8),
          stat(s.totalReps, '$totalReps'),
        ]),
        const SizedBox(height: 16),
        Text(s.weeklyVolume, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        SizedBox(
          height: 220,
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
                  getTitlesWidget: (v, _) => Text(dateFmt.format(weekly[v.toInt()].$1),
                      style: const TextStyle(fontSize: 10)),
                ),
              ),
            ),
            barGroups: [
              for (var i = 0; i < weekly.length; i++)
                BarChartGroupData(x: i, barRods: [
                  BarChartRodData(toY: weekly[i].$2, color: scheme.primary, width: 18,
                      borderRadius: BorderRadius.circular(4)),
                ]),
            ],
          )),
        ),
        const SizedBox(height: 20),
        Text(s.recentSessions, style: Theme.of(context).textTheme.titleMedium),
        for (final x in sessions.take(20))
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(x.dayName),
            subtitle: Text('${dateFmt.format(x.date)} · ${s.minutes((x.durationSec / 60).round())}'),
            trailing: Text('${x.totalReps} ${s.reps} · ${x.totalVolume.round()} kg'),
          ),
      ],
    );
  }
}
