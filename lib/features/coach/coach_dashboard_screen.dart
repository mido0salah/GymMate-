import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/coach.dart';
import '../../core/models/workout_session.dart';
import 'chat_screen.dart';
import 'coach_profile_screen.dart';

/// Coach side: clients, packages, reports and profile editing.
class CoachDashboardScreen extends ConsumerStatefulWidget {
  const CoachDashboardScreen({super.key});
  @override
  ConsumerState<CoachDashboardScreen> createState() => _CoachDashboardScreenState();
}

class _CoachDashboardScreenState extends ConsumerState<CoachDashboardScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final uid = ref.watch(authRepoProvider).currentUser!.uid;
    final coachAsync = ref.watch(coachProvider(uid));
    if (coachAsync.isLoading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final coach = coachAsync.value;
    // New coaches start on the profile tab.
    final tab = coach == null ? 3 : _tab;
    return Scaffold(
      appBar: AppBar(title: Text(s.coachDashboard)),
      body: IndexedStack(index: tab, children: [
        const _ClientsTab(),
        _PackagesTab(coachId: uid),
        const _ReportsTab(),
        _ProfileTab(uid: uid, existing: coach),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.people), label: s.tabClients),
          NavigationDestination(icon: const Icon(Icons.sell), label: s.packages),
          NavigationDestination(icon: const Icon(Icons.bar_chart), label: s.tabReports),
          NavigationDestination(icon: const Icon(Icons.badge), label: s.tabMyProfile),
        ],
      ),
    );
  }
}

class _ClientsTab extends ConsumerWidget {
  const _ClientsTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final now = DateTime.now();
    final subs = (ref.watch(coachSubscriptionsProvider).value ?? const [])
        .where((x) => x.status == SubscriptionStatus.active && (x.endDate?.isAfter(now) ?? false))
        .toList()
      ..sort((a, b) => a.endDate!.compareTo(b.endDate!));
    if (subs.isEmpty) return Center(child: Text(s.noClients));
    final fmt = DateFormat.yMMMd(s.lang);
    return ListView(children: [
      for (final sub in subs)
        ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person)),
          title: Text(sub.clientName),
          subtitle: Text('${sub.packageName} · ${s.endsOn(fmt.format(sub.endDate!))}'),
          trailing: IconButton(
            icon: const Icon(Icons.chat),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => ChatScreen(chatId: sub.chatId, title: sub.clientName),
            )),
          ),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => _ClientDetail(sub: sub))),
        ),
    ]);
  }
}

class _ClientDetail extends ConsumerWidget {
  const _ClientDetail({required this.sub});
  final CoachSubscription sub;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final fmt = DateFormat.MMMd(s.lang);
    return Scaffold(
      appBar: AppBar(title: Text(sub.clientName), actions: [
        IconButton(
          icon: const Icon(Icons.chat),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ChatScreen(chatId: sub.chatId, title: sub.clientName),
          )),
        ),
      ]),
      body: StreamBuilder<List<WorkoutSession>>(
        stream: ref.watch(coachRepoProvider).watchClientSessions(sub.clientUid),
        builder: (context, snap) {
          final sessions = snap.data ?? const <WorkoutSession>[];
          if (sessions.isEmpty) return Center(child: Text(s.noSessions));
          final weekAgo = DateTime.now().subtract(const Duration(days: 7));
          final thisWeek = sessions.where((x) => x.date.isAfter(weekAgo)).toList();
          final formScores = sessions.expand((x) => x.sets).map((x) => x.formScore).whereType<int>().toList();
          final avgForm = formScores.isEmpty ? null : formScores.reduce((a, b) => a + b) / formScores.length;
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(s.clientProgress, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Chip(label: Text('${s.totalWorkouts}: ${sessions.length}')),
              Chip(label: Text('7d: ${thisWeek.length} · ${thisWeek.fold<int>(0, (a, x) => a + x.totalReps)} ${s.reps}')),
              if (avgForm != null) Chip(label: Text('${s.formScore}: ${avgForm.round()}%')),
            ]),
            const SizedBox(height: 12),
            for (final x in sessions.take(30))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(x.dayName),
                subtitle: Text('${fmt.format(x.date)} · ${s.minutes((x.durationSec / 60).round())}'),
                trailing: Text('${x.totalReps} ${s.reps} · ${x.totalVolume.round()} kg'),
              ),
          ]);
        },
      ),
    );
  }
}

class _PackagesTab extends ConsumerWidget {
  const _PackagesTab({required this.coachId});
  final String coachId;

  Future<void> _edit(BuildContext context, WidgetRef ref, [CoachPackage? existing]) async {
    final s = ref.read(stringsProvider);
    final name = TextEditingController(text: existing?.name);
    final price = TextEditingController(text: existing?.price.toStringAsFixed(0));
    final desc = TextEditingController(text: existing?.description);
    var type = existing?.type ?? PackageType.monthly;
    var active = existing?.active ?? true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(s.packages),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: InputDecoration(labelText: s.planName)),
              const SizedBox(height: 12),
              DropdownButtonFormField<PackageType>(
                initialValue: type,
                decoration: InputDecoration(labelText: s.packageType),
                items: [for (final t in PackageType.values) DropdownMenuItem(value: t, child: Text(packageTypeLabel(s, t)))],
                onChanged: (t) => setLocal(() => type = t ?? type),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: price,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: '${s.price} (EGP)'),
              ),
              const SizedBox(height: 12),
              TextField(controller: desc, maxLines: 3, decoration: InputDecoration(labelText: s.description)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.activePackage),
                value: active,
                onChanged: (v) => setLocal(() => active = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.save)),
          ],
        ),
      ),
    );
    final p = double.tryParse(price.text.replaceAll(',', '.'));
    if (ok == true && name.text.trim().isNotEmpty && p != null && p >= 10) {
      await ref.read(coachRepoProvider).savePackage(
            coachId,
            CoachPackage(id: existing?.id ?? '', name: name.text.trim(), type: type, price: p, description: desc.text.trim(), active: active),
          );
    }
    name.dispose();
    price.dispose();
    desc.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton(heroTag: 'pkg', onPressed: () => _edit(context, ref), child: const Icon(Icons.add)),
      body: StreamBuilder<List<CoachPackage>>(
        stream: ref.watch(coachRepoProvider).watchPackages(coachId),
        builder: (context, snap) => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
          Text(s.commissionNote(platformCommissionPct), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          for (final p in snap.data ?? const <CoachPackage>[])
            Card(
              child: ListTile(
                title: Text(p.name),
                subtitle: Text(packageTypeLabel(s, p.type)),
                trailing: Text('${p.price.toStringAsFixed(0)} EGP',
                    style: TextStyle(decoration: p.active ? null : TextDecoration.lineThrough)),
                onTap: () => _edit(context, ref, p),
              ),
            ),
        ]),
      ),
    );
  }
}

class _ReportsTab extends ConsumerWidget {
  const _ReportsTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final uid = ref.watch(authRepoProvider).currentUser!.uid;
    final coach = ref.watch(coachProvider(uid)).value;
    final r = CoachReport(ref.watch(coachSubscriptionsProvider).value ?? const [], DateTime.now());
    final money = NumberFormat.compact(locale: s.lang);
    final monthly = r.monthlyEarnings();
    final maxY = monthly.map((e) => e.$2).fold<double>(0, (a, b) => b > a ? b : a);
    final scheme = Theme.of(context).colorScheme;

    Widget stat(String label, String value) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(value, style: Theme.of(context).textTheme.headlineSmall),
                Text(label, style: Theme.of(context).textTheme.bodySmall),
              ]),
            ),
          ),
        );

    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        stat(s.earningsMonth, '${money.format(r.earningsThisMonth)} EGP'),
        const SizedBox(width: 8),
        stat(s.totalEarnings, '${money.format(r.totalEarnings)} EGP'),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        stat(s.activeMembers, '${r.activeClients}'),
        const SizedBox(width: 8),
        stat(s.rating, coach == null || coach.ratingCount == 0 ? '-' : '${coach.ratingAvg.toStringAsFixed(1)} ★ (${coach.ratingCount})'),
      ]),
      const SizedBox(height: 20),
      Text(s.monthlyEarnings, style: Theme.of(context).textTheme.titleMedium),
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
          barGroups: [
            for (var i = 0; i < monthly.length; i++)
              BarChartGroupData(x: i, barRods: [
                BarChartRodData(toY: monthly[i].$2, color: scheme.primary, width: 22, borderRadius: BorderRadius.circular(4)),
              ]),
          ],
        )),
      ),
      const SizedBox(height: 20),
      Text(s.bestSelling, style: Theme.of(context).textTheme.titleMedium),
      for (final (name, amount) in r.byPackage())
        ListTile(contentPadding: EdgeInsets.zero, title: Text(name), trailing: Text('${money.format(amount)} EGP')),
    ]);
  }
}

class _ProfileTab extends ConsumerStatefulWidget {
  const _ProfileTab({required this.uid, required this.existing});
  final String uid;
  final CoachProfile? existing;
  @override
  ConsumerState<_ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends ConsumerState<_ProfileTab> {
  late final _name = TextEditingController(text: widget.existing?.displayName ?? ref.read(profileProvider).value?.name);
  late final _bio = TextEditingController(text: widget.existing?.bio);
  late final _spec = TextEditingController(text: widget.existing?.specialties.join(', '));
  late final _years = TextEditingController(text: widget.existing?.yearsExperience.toString());
  late final _city = TextEditingController(text: widget.existing?.city);
  late bool _published = widget.existing?.published ?? false;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _bio, _spec, _years, _city]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    await ref.read(coachRepoProvider).saveCoachProfile(CoachProfile(
          uid: widget.uid,
          displayName: _name.text.trim(),
          bio: _bio.text.trim(),
          specialties: _spec.text.split(RegExp(r'[,،]')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(8).toList(),
          yearsExperience: int.tryParse(_years.text) ?? 0,
          city: _city.text.trim(),
          published: _published,
        ));
    if (mounted) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ref.read(stringsProvider).save)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(s.coachDashboardSub, style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 12),
      TextField(controller: _name, decoration: InputDecoration(labelText: s.displayName)),
      const SizedBox(height: 12),
      TextField(controller: _bio, maxLines: 4, maxLength: 1000, decoration: InputDecoration(labelText: s.bio)),
      const SizedBox(height: 12),
      TextField(controller: _spec, decoration: InputDecoration(labelText: s.specialties)),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: TextField(controller: _years, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: s.experienceYears))),
        const SizedBox(width: 12),
        Expanded(child: TextField(controller: _city, decoration: InputDecoration(labelText: s.city))),
      ]),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(s.publishProfile),
        value: _published,
        onChanged: (v) => setState(() => _published = v),
      ),
      const SizedBox(height: 12),
      FilledButton(onPressed: _busy ? null : _save, child: Text(s.save)),
    ]);
  }
}
