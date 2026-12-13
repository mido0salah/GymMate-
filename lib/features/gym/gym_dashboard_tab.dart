import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';
import 'gym_reports.dart';
import 'member_detail_screen.dart';

class GymDashboardTab extends ConsumerWidget {
  const GymDashboardTab({super.key, required this.gym});
  final Gym gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final members = ref.watch(membersProvider(gym.id)).value ?? const [];
    final payments = ref.watch(paymentsProvider(gym.id)).value ?? const [];
    final checkIns = ref.watch(recentCheckInsProvider(gym.id)).value ?? const [];
    final r = GymReport(members: members, payments: payments, checkIns: checkIns, now: DateTime.now());
    final money = NumberFormat.compact(locale: s.lang);
    final monthly = r.monthlyRevenue();
    final maxY = monthly.map((e) => e.$2).fold<double>(0, (a, b) => b > a ? b : a);
    final scheme = Theme.of(context).colorScheme;
    final atRisk = r.atRisk();

    Widget stat(String label, String value, {Color? color}) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(value, style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: color)),
                const SizedBox(height: 4),
                Text(label, style: Theme.of(context).textTheme.bodySmall),
              ]),
            ),
          ),
        );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(children: [
          stat(s.activeMembers, '${r.activeMembers}', color: scheme.primary),
          const SizedBox(width: 8),
          stat(s.checkInsToday, '${r.checkInsToday}'),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          stat(s.expiringSoon, '${r.expiringSoon}', color: Colors.amber),
          const SizedBox(width: 8),
          stat(s.expired, '${r.expired}', color: scheme.error),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          stat(s.revenueToday, '${money.format(r.revenueToday)} ${gym.currency}'),
          const SizedBox(width: 8),
          stat(s.revenueMonth, '${money.format(r.revenueThisMonth)} ${gym.currency}'),
        ]),
        const SizedBox(height: 20),
        Text(s.monthlyRevenue, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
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
                  getTitlesWidget: (v, _) =>
                      Text(DateFormat.MMM(s.lang).format(monthly[v.toInt()].$1), style: const TextStyle(fontSize: 11)),
                ),
              ),
            ),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipItem: (g, _, rod, _) => BarTooltipItem(money.format(rod.toY), const TextStyle()),
              ),
            ),
            barGroups: [
              for (var i = 0; i < monthly.length; i++)
                BarChartGroupData(x: i, barRods: [
                  BarChartRodData(toY: monthly[i].$2, color: scheme.primary, width: 22, borderRadius: BorderRadius.circular(4)),
                ]),
            ],
          )),
        ),
        if (atRisk.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(s.atRisk, style: Theme.of(context).textTheme.titleMedium),
          for (final m in atRisk.take(10))
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.warning_amber, color: Colors.amber),
              title: Text(m.name),
              subtitle: Text(m.daysSinceLastVisit(r.now) == null ? s.neverVisited : s.daysAgo(m.daysSinceLastVisit(r.now)!)),
              trailing: Text(m.phone),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => MemberDetailScreen(gym: gym, memberId: m.id)),
              ),
            ),
        ],
      ],
    );
  }
}
