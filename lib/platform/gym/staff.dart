import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'classes.dart';
import 'finance.dart';
import 'gym_admin.dart';
import 'gym_dashboard.dart';

// The team: clocking in and out, shifts, who's in today, payroll; and the
// owner's deeper reports, Excel exports and the setup checklist.

final _day = DateFormat('yyyy-MM-dd');
String _iso(DateTime d) => _day.format(d);
String _today() => _iso(DateTime.now());
String _monthOf(DateTime d) => DateFormat('yyyy-MM').format(d);

final staffMeProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/staff/me') as Map<String, dynamic>;
});
final shiftsProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String from, int days})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/shifts', query: {'from': k.from, 'days': k.days}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final staffDayProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String date})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/staff/day', query: {'date': k.date}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final payrollProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String month})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/payroll', query: {'month': k.month}) as Map<String, dynamic>;
});
final branchReportProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String month})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/reports/branches', query: {'month': k.month}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final retentionProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/reports/retention', query: {'months': 6}) as Map<String, dynamic>;
});
final heatmapProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/reports/heatmap', query: {'days': 30}) as Map<String, dynamic>;
});
final staffSalesProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String month})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/reports/staff', query: {'month': k.month}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final setupProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/setup') as Map<String, dynamic>;
});

String _hm(BuildContext context, String iso) => TimeOfDay.fromDateTime(DateTime.parse(iso).toLocal()).format(context);
String _hours(int minutes, String lang) {
  final h = minutes ~/ 60, m = minutes % 60;
  return lang == 'ar' ? '$h س${m > 0 ? ' $m د' : ''}' : '${h}h${m > 0 ? ' ${m}m' : ''}';
}

Future<bool> _try(BuildContext context, WidgetRef ref, Future<void> Function() f, {String? done}) async {
  try {
    await f();
    if (done != null && context.mounted) toast(context, done);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

Widget _monthBar(String lang, DateTime month, ValueChanged<DateTime> onChange) => Row(children: [
      IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => onChange(DateTime(month.year, month.month - 1))),
      Expanded(child: Text(DateFormat.yMMMM(lang).format(month), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800))),
      IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => onChange(DateTime(month.year, month.month + 1))),
    ]);

// ============================================================ clock in / out
/// The staff member's own clock: in or out, and the next shift. Hidden for people who aren't on the team.
class MyShiftCard extends ConsumerStatefulWidget {
  const MyShiftCard({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<MyShiftCard> createState() => _MyShiftCardState();
}

class _MyShiftCardState extends ConsumerState<MyShiftCard> {
  bool _busy = false;

  Future<void> _clock(bool inNow) async {
    setState(() => _busy = true);
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/staff/${inNow ? 'clock-in' : 'clock-out'}', inNow ? <String, dynamic>{} : null));
    ref.invalidate(staffMeProvider(widget.gym.id));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(staffMeProvider(widget.gym.id));
    final m = me.value;
    if (m == null) return const SizedBox.shrink();
    final open = m['open'] as Map?;
    final next = (m['shifts'] as List).cast<Map>().firstOrNull;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        border: open != null ? GM.good : null,
        child: Row(children: [
          Icon(open != null ? Icons.timer_outlined : Icons.badge_outlined, color: open != null ? GM.good : GM.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                open != null ? tr(lang, 'شغال من ${_hm(context, open['clockIn'] as String)}', 'On shift since ${_hm(context, open['clockIn'] as String)}') : tr(lang, 'مش مسجل حضور', 'Not clocked in'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              Text(
                [
                  if (open != null && (open['lateMin'] as int) > 0) tr(lang, 'متأخر ${open['lateMin']} دقيقة', '${open['lateMin']} min late'),
                  if (open == null && next != null) tr(lang, 'الشيفت الجاي ${dayLabel(_iso(DateTime.parse(next['startsAt'] as String).toLocal()), lang)} ${_hm(context, next['startsAt'] as String)}', 'Next shift ${dayLabel(_iso(DateTime.parse(next['startsAt'] as String).toLocal()), lang)} ${_hm(context, next['startsAt'] as String)}'),
                  tr(lang, 'الشهر ده ${_hours(m['minutesThisMonth'] as int, lang)}', 'This month ${_hours(m['minutesThisMonth'] as int, lang)}'),
                ].join(' · '),
                style: const TextStyle(color: GM.muted, fontSize: 12),
              ),
            ]),
          ),
          const SizedBox(width: 8),
          open != null
              ? OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: _busy ? null : () => _clock(false), child: Text(tr(lang, 'انصراف', 'Clock out')))
              : FilledButton(style: FilledButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: _busy ? null : () => _clock(true), child: Text(tr(lang, 'حضور', 'Clock in'))),
        ]),
      ),
    );
  }
}

// ==================================================================== team
/// For managers: who's in today, the shift plan, and (owners) the payroll.
class TeamScreen extends ConsumerWidget {
  const TeamScreen({super.key, required this.gym, this.payroll = true});
  final GymInfo gym;
  final bool payroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return DefaultTabController(
      length: payroll ? 3 : 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'الفريق', 'Team')),
          bottom: TabBar(tabs: [
            Tab(text: tr(lang, 'النهارده', 'Today')),
            Tab(text: tr(lang, 'الشيفتات', 'Shifts')),
            if (payroll) Tab(text: tr(lang, 'المرتبات', 'Payroll')),
          ]),
        ),
        body: TabBarView(children: [
          _TeamToday(gym: gym),
          _ShiftPlan(gym: gym),
          if (payroll) _Payroll(gym: gym),
        ]),
      ),
    );
  }
}

String _dayStatusName(String s, String lang) => switch (s) {
      'in' => tr(lang, 'موجود', 'In'),
      'done' => tr(lang, 'خلص شيفته', 'Done'),
      'late' => tr(lang, 'اتأخر', 'Late'),
      'absent' => tr(lang, 'غايب', 'Absent'),
      'upcoming' => tr(lang, 'شيفته لسه', 'Later'),
      _ => tr(lang, 'إجازة', 'Off'),
    };

class _TeamToday extends ConsumerStatefulWidget {
  const _TeamToday({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_TeamToday> createState() => _TeamTodayState();
}

class _TeamTodayState extends ConsumerState<_TeamToday> {
  late String _date = _today();

  Future<void> _addManual(Map p) async {
    final lang = ref.read(langProvider);
    final d = DateTime.parse(_date);
    final tin = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 9, minute: 0), helpText: tr(lang, 'دخل الساعة', 'Clocked in at'));
    if (tin == null || !mounted) return;
    final tout = await showTimePicker(context: context, initialTime: TimeOfDay(hour: (tin.hour + 8) % 24, minute: tin.minute), helpText: tr(lang, 'خرج الساعة (إلغاء لو لسه موجود)', 'Clocked out at (cancel if still in)'));
    if (!mounted) return;
    final cin = DateTime(d.year, d.month, d.day, tin.hour, tin.minute);
    var cout = tout == null ? null : DateTime(d.year, d.month, d.day, tout.hour, tout.minute);
    if (cout != null && !cout.isAfter(cin)) cout = cout.add(const Duration(days: 1));
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/staff/attendance', {
          'userId': p['userId'], 'clockIn': cin.toUtc().toIso8601String(), if (cout != null) 'clockOut': cout.toUtc().toIso8601String(),
        }), done: tr(lang, 'اتسجل', 'Saved'));
    ref.invalidate(staffDayProvider);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = (gymId: widget.gym.id, date: _date);
    final days = [for (var i = -6; i <= 0; i++) _iso(DateTime.now().add(Duration(days: i)))].reversed.toList();
    return Column(children: [
      SizedBox(
        height: 46,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), children: [
          for (final d in days)
            Padding(padding: const EdgeInsetsDirectional.only(end: 6), child: ChoiceChip(label: Text(dayLabel(d, lang)), selected: d == _date, onSelected: (_) => setState(() => _date = d))),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () async => ref.invalidate(staffDayProvider(key)),
          child: AsyncView(
            ref.watch(staffDayProvider(key)),
            onRetry: () => ref.invalidate(staffDayProvider(key)),
            builder: (items) => ListView(padding: const EdgeInsets.all(12), children: [
              if (items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش حد في الفريق لسه', 'No one on the team yet'), textAlign: TextAlign.center)),
              for (final p in items)
                Card(
                  child: ListTile(
                    title: Text((p['name'] as String).isEmpty ? '—' : p['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text([
                      (p['roles'] as List).map((r) => staffRoleName(r as String, lang)).join('، '),
                      for (final s in (p['shifts'] as List).cast<Map>()) tr(lang, 'شيفت ${_hm(context, s['startsAt'] as String)}–${_hm(context, s['endsAt'] as String)}', 'Shift ${_hm(context, s['startsAt'] as String)}–${_hm(context, s['endsAt'] as String)}'),
                      for (final a in (p['attendance'] as List).cast<Map>())
                        '${tr(lang, 'دخل', 'In')} ${_hm(context, a['clockIn'] as String)}${a['clockOut'] == null ? '' : ' ${tr(lang, 'خرج', 'out')} ${_hm(context, a['clockOut'] as String)}'}${(a['lateMin'] as int) > 0 ? tr(lang, ' (متأخر ${a['lateMin']} د)', ' (${a['lateMin']}m late)') : ''}',
                    ].join(' · ')),
                    isThreeLine: (p['shifts'] as List).isNotEmpty || (p['attendance'] as List).isNotEmpty,
                    trailing: Pill(
                      _dayStatusName(p['status'] as String, lang),
                      fg: switch (p['status']) { 'in' || 'done' => GM.good, 'late' || 'absent' => GM.warn, _ => GM.muted },
                      bg: switch (p['status']) { 'in' || 'done' => GM.goodBg, 'late' || 'absent' => GM.warnBg, _ => GM.surfaceHigh },
                    ),
                    onTap: () => _addManual(p),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(tr(lang, 'اضغط على أي حد عشان تسجله حضور بإيدك لو نسي.', 'Tap someone to add a clock-in they forgot.'), style: const TextStyle(color: GM.faint, fontSize: 12), textAlign: TextAlign.center),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }
}

class _ShiftPlan extends ConsumerStatefulWidget {
  const _ShiftPlan({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_ShiftPlan> createState() => _ShiftPlanState();
}

class _ShiftPlanState extends ConsumerState<_ShiftPlan> {
  int _week = 0;

  String get _from => _iso(DateTime.now().add(Duration(days: 7 * _week)));

  Future<void> _add() async {
    final lang = ref.read(langProvider);
    List<Map<String, dynamic>> staff;
    List<Branch> branches;
    try {
      staff = [for (final x in (await ref.read(apiProvider).get('/gyms/${widget.gym.id}/staff') as Map)['items'] as List) x as Map<String, dynamic>];
      branches = await ref.read(branchesProvider(widget.gym.id).future);
    } catch (e) {
      if (mounted) showError(context, ref, e);
      return;
    }
    if (!mounted) return;
    final people = <String, String>{for (final s in staff) s['userId'] as String: (s['displayName'] as String?) ?? (s['email'] as String? ?? '')};
    String? userId = people.keys.firstOrNull;
    String? branchId = branches.length == 1 ? branches.first.id : null;
    var start = const TimeOfDay(hour: 9, minute: 0), end = const TimeOfDay(hour: 17, minute: 0);
    final from = DateTime.parse(_from);
    final dates = <String>{};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr(lang, 'شيفت جديد', 'New shift'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: userId,
              decoration: InputDecoration(labelText: tr(lang, 'مين', 'Who'), border: const OutlineInputBorder()),
              items: [for (final e in people.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => set(() => userId = v),
            ),
            if (branches.length > 1) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String?>(
                initialValue: branchId,
                decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch'), border: const OutlineInputBorder()),
                items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                onChanged: (v) => set(() => branchId = v),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i < 7; i++)
                () {
                  final d = _iso(from.add(Duration(days: i)));
                  return FilterChip(label: Text(dayLabel(d, lang)), selected: dates.contains(d), onSelected: (s) => set(() => s ? dates.add(d) : dates.remove(d)));
                }(),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final t = await showTimePicker(context: ctx, initialTime: start);
                    if (t != null) set(() => start = t);
                  },
                  child: Text(tr(lang, 'من ${start.format(ctx)}', 'From ${start.format(ctx)}')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () async {
                    final t = await showTimePicker(context: ctx, initialTime: end);
                    if (t != null) set(() => end = t);
                  },
                  child: Text(tr(lang, 'لـ ${end.format(ctx)}', 'To ${end.format(ctx)}')),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ]),
        ),
      ),
    );
    if (ok != true || userId == null || dates.isEmpty || !mounted) return;
    String f(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/shifts', {
          'userId': userId, 'branchId': branchId, 'dates': dates.toList()..sort(), 'start': f(start), 'end': f(end),
        }), done: tr(lang, 'اتحفظ', 'Saved'));
    ref.invalidate(shiftsProvider);
  }

  Future<void> _copy() async {
    final lang = ref.read(langProvider);
    final to = _iso(DateTime.parse(_from).add(const Duration(days: 7)));
    Map? r;
    await _try(context, ref, () async => r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/shifts/copy-week', {'from': _from, 'to': to}) as Map);
    if (r != null && mounted) toast(context, tr(lang, 'اتنسخ ${r!['copied']} شيفت للأسبوع الجاي', 'Copied ${r!['copied']} shifts to next week'));
    ref.invalidate(shiftsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = (gymId: widget.gym.id, from: _from, days: 7);
    final from = DateTime.parse(_from);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add), label: Text(tr(lang, 'شيفت', 'Shift'))),
      body: Column(children: [
        Row(children: [
          IconButton(icon: const Icon(Icons.chevron_left), onPressed: _week > -4 ? () => setState(() => _week--) : null),
          Expanded(child: Text(_week == 0 ? tr(lang, 'الأسبوع ده', 'This week') : '${from.day}/${from.month} – ${from.add(const Duration(days: 6)).day}/${from.add(const Duration(days: 6)).month}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800))),
          IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => setState(() => _week++)),
          TextButton.icon(onPressed: _copy, icon: const Icon(Icons.copy_all, size: 18), label: Text(tr(lang, 'انسخه للجاي', 'Copy to next'))),
        ]),
        Expanded(
          child: AsyncView(
            ref.watch(shiftsProvider(key)),
            onRetry: () => ref.invalidate(shiftsProvider(key)),
            builder: (items) => ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 90), children: [
              for (var i = 0; i < 7; i++) ...() {
                final d = _iso(from.add(Duration(days: i)));
                final day = items.where((s) => _iso(DateTime.parse(s['startsAt'] as String).toLocal()) == d).toList();
                return [
                  SectionTitle(dayLabel(d, lang)),
                  if (day.isEmpty) Text(tr(lang, 'مفيش شيفتات', 'No shifts'), style: const TextStyle(color: GM.faint)),
                  for (final s in day)
                    Card(
                      child: ListTile(
                        dense: true,
                        title: Text((s['name'] as String).isEmpty ? '—' : s['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('${_hm(context, s['startsAt'] as String)} – ${_hm(context, s['endsAt'] as String)}'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () async {
                            await _try(context, ref, () => ref.read(apiProvider).delete('/gyms/${widget.gym.id}/shifts/${s['id']}'));
                            ref.invalidate(shiftsProvider);
                          },
                        ),
                      ),
                    ),
                ];
              }(),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Payroll extends ConsumerStatefulWidget {
  const _Payroll({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_Payroll> createState() => _PayrollState();
}

class _PayrollState extends ConsumerState<_Payroll> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cur = widget.gym.currency;
    final key = (gymId: widget.gym.id, month: _monthOf(_month));
    return ListView(padding: const EdgeInsets.all(12), children: [
      _monthBar(lang, _month, (m) => setState(() => _month = m)),
      AsyncView(
        ref.watch(payrollProvider(key)),
        onRetry: () => ref.invalidate(payrollProvider(key)),
        builder: (r) {
          final items = [for (final x in r['items'] as List) x as Map<String, dynamic>];
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              StatTile(tr(lang, 'إجمالي المرتبات', 'Total pay'), money(r['total'] as num, cur)),
              StatTile(tr(lang, 'اتصرف', 'Paid'), money(r['paid'] as num, cur)),
            ]),
            const SizedBox(height: 8),
            for (final p in items)
              Card(
                child: ListTile(
                  title: Text((p['name'] as String).isEmpty ? '—' : p['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text([
                    (p['roles'] as List).map((x) => staffRoleName(x as String, lang)).join('، '),
                    if ((p['minutes'] as int) > 0) _hours(p['minutes'] as int, lang),
                    if ((p['shiftsMissed'] as int) > 0) tr(lang, 'غاب ${p['shiftsMissed']} شيفت', 'missed ${p['shiftsMissed']}'),
                    if ((p['lateMin'] as int) > 0) tr(lang, 'تأخير ${p['lateMin']} د', '${p['lateMin']}m late'),
                  ].join(' · ')),
                  trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(money(p['total'] as num, cur), style: const TextStyle(fontWeight: FontWeight.w800)),
                    if (p['paid'] != null) Text(tr(lang, 'اتصرف ✓', 'Paid ✓'), style: const TextStyle(color: GM.good, fontSize: 12)),
                  ]),
                  onTap: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => PayslipSheet(gym: widget.gym, month: key.month, userId: p['userId'] as String),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(tr(lang, 'اضغط على أي حد عشان تحدد مرتبه وعمولته، تضيف مكافأة أو خصم أو سلفة، وتصرف.', 'Tap someone to set their pay and commission, add a bonus, deduction or advance, and pay.'),
                  style: const TextStyle(color: GM.faint, fontSize: 12), textAlign: TextAlign.center),
            ),
          ]);
        },
      ),
    ]);
  }
}

/// One person's pay for a month: what it's made of, and the actions.
class PayslipSheet extends ConsumerWidget {
  const PayslipSheet({super.key, required this.gym, required this.month, required this.userId});
  final GymInfo gym;
  final String month, userId;

  Widget _row(String k, String v, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(k, style: TextStyle(color: color ?? GM.muted))),
          Text(v, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color)),
        ]),
      );

  Future<void> _setPay(BuildContext context, WidgetRef ref, Map p) async {
    final lang = ref.read(langProvider);
    final ctl = [
      TextEditingController(text: '${p['monthlySalary']}'),
      TextEditingController(text: '${p['hourlyRate']}'),
      TextEditingController(text: '${p['ptCommissionPct']}'),
      TextEditingController(text: '${p['classRate']}'),
    ];
    final labels = [
      tr(lang, 'المرتب الثابت في الشهر', 'Monthly salary'),
      tr(lang, 'أجر الساعة', 'Hourly rate'),
      tr(lang, 'عمولة التدريب الشخصي %', 'PT commission %'),
      tr(lang, 'أجر الحصة', 'Per class'),
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'المرتب والعمولة', 'Pay and commission')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < 4; i++) TextField(controller: ctl[i], keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: labels[i])),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    final v = [for (final c in ctl) double.tryParse(c.text.trim()) ?? 0];
    for (final c in ctl) {
      c.dispose();
    }
    if (ok != true || !context.mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).put('/gyms/${gym.id}/staff/$userId/pay', {'monthlySalary': v[0], 'hourlyRate': v[1], 'ptCommissionPct': v[2], 'classRate': v[3]}));
    ref.invalidate(payrollProvider);
  }

  Future<void> _adjust(BuildContext context, WidgetRef ref, String kind) async {
    final lang = ref.read(langProvider);
    final amount = TextEditingController(), note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(switch (kind) { 'bonus' => tr(lang, 'مكافأة', 'Bonus'), 'deduction' => tr(lang, 'خصم', 'Deduction'), _ => tr(lang, 'سلفة (بتتصرف دلوقتي)', 'Advance (paid now)') }),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: amount, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'المبلغ', 'Amount'))),
          TextField(controller: note, decoration: InputDecoration(labelText: tr(lang, 'السبب', 'Reason'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    final v = double.tryParse(amount.text.trim());
    final n = note.text.trim();
    amount.dispose();
    note.dispose();
    if (ok != true || v == null || v <= 0 || !context.mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/payroll/adjustments', {'userId': userId, 'month': month, 'kind': kind, 'amount': v, 'note': n}));
    ref.invalidate(payrollProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final cur = gym.currency;
    final r = ref.watch(payrollProvider((gymId: gym.id, month: month))).value;
    final p = (r?['items'] as List?)?.cast<Map>().where((x) => x['userId'] == userId).firstOrNull;
    if (r == null || p == null) return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
    final adj = (r['adjustments'] as List).cast<Map>().where((a) => a['userId'] == userId).toList();
    final paid = p['paid'] != null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${(p['name'] as String).isEmpty ? '—' : p['name']} · $month', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
          const SizedBox(height: 8),
          _row(tr(lang, 'المرتب الثابت', 'Salary'), money(p['monthlySalary'] as num, cur)),
          if ((p['hourlyRate'] as num) > 0) _row(tr(lang, 'الساعات (${_hours(p['minutes'] as int, lang)})', 'Hours (${_hours(p['minutes'] as int, lang)})'), money(p['hoursPay'] as num, cur)),
          if ((p['ptSessions'] as int) > 0) _row(tr(lang, 'عمولة ${p['ptSessions']} جلسة PT (${p['ptCommissionPct']}%)', 'PT commission, ${p['ptSessions']} sessions (${p['ptCommissionPct']}%)'), money(p['ptCommission'] as num, cur)),
          if ((p['classesTaught'] as int) > 0) _row(tr(lang, '${p['classesTaught']} حصة', '${p['classesTaught']} classes'), money(p['classPay'] as num, cur)),
          if ((p['bonuses'] as num) > 0) _row(tr(lang, 'مكافآت', 'Bonuses'), '+ ${money(p['bonuses'] as num, cur)}', color: GM.good),
          if ((p['deductions'] as num) > 0) _row(tr(lang, 'خصومات', 'Deductions'), '- ${money(p['deductions'] as num, cur)}', color: GM.warn),
          if ((p['advances'] as num) > 0) _row(tr(lang, 'سلف اتصرفت', 'Advances paid'), '- ${money(p['advances'] as num, cur)}', color: GM.warn),
          const Divider(),
          _row(tr(lang, 'الصافي', 'Net pay'), money(p['total'] as num, cur), bold: true),
          if (paid) Text(tr(lang, 'اتصرف ${methodName(p['paid']['method'] as String, lang)}', 'Paid by ${methodName(p['paid']['method'] as String, lang)}'), style: const TextStyle(color: GM.good)),
          for (final a in adj)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${switch (a['kind']) { 'bonus' => tr(lang, 'مكافأة', 'Bonus'), 'deduction' => tr(lang, 'خصم', 'Deduction'), _ => tr(lang, 'سلفة', 'Advance') }} ${money(a['amount'] as num, cur)}'),
              subtitle: (a['note'] as String).isEmpty ? null : Text(a['note'] as String),
              trailing: paid
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () async {
                        await _try(context, ref, () => ref.read(apiProvider).delete('/gyms/${gym.id}/payroll/adjustments/${a['id']}'));
                        ref.invalidate(payrollProvider);
                      },
                    ),
            ),
          const SizedBox(height: 8),
          if (!paid) ...[
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: () => _setPay(context, ref, p), child: Text(tr(lang, 'المرتب والعمولة', 'Pay settings'))),
              OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: () => _adjust(context, ref, 'bonus'), child: Text(tr(lang, '+ مكافأة', '+ Bonus'))),
              OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: () => _adjust(context, ref, 'deduction'), child: Text(tr(lang, '- خصم', '- Deduction'))),
              OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: () => _adjust(context, ref, 'advance'), child: Text(tr(lang, 'سلفة', 'Advance'))),
            ]),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(tr(lang, 'تصرف ${money(p['total'] as num, cur)} كاش؟', 'Pay ${money(p['total'] as num, cur)} in cash?')),
                    content: Text(tr(lang, 'هيتسجل في المصاريف كمرتبات، والشهر ده يتقفل للشخص ده.', 'It goes into expenses as salaries, and this month is closed for them.')),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'لا', 'No'))),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'اصرف', 'Pay'))),
                    ],
                  ),
                );
                if (ok != true || !context.mounted) return;
                await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/payroll/pay', {'userId': userId, 'month': month, 'method': 'cash'}), done: tr(lang, 'اتصرف', 'Paid'));
                ref.invalidate(payrollProvider);
              },
              icon: const Icon(Icons.payments_outlined),
              label: Text(tr(lang, 'اصرف المرتب', 'Pay salary')),
            ),
          ],
        ]),
      ),
    );
  }
}

// ================================================================ reports
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  Future<void> _export(String kind) async {
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/reports/export', {'kind': kind, 'month': _monthOf(_month)}) as Map;
      await launchUrl(Uri.parse(r['url'] as String), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final gym = widget.gym;
    final cur = gym.currency;
    final m = _monthOf(_month);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'التقارير', 'Reports'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        _monthBar(lang, _month, (v) => setState(() => _month = v)),
        SectionTitle(tr(lang, 'الفروع', 'Branches')),
        AsyncView(
          ref.watch(branchReportProvider((gymId: gym.id, month: m))),
          builder: (items) => Column(children: [
            for (final b in items)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text((b['name'] as String?) ?? tr(lang, 'من غير فرع', 'No branch'), style: const TextStyle(fontWeight: FontWeight.w800))),
                      Text(money(b['profit'] as num, cur), style: TextStyle(fontWeight: FontWeight.w800, color: (b['profit'] as num) >= 0 ? GM.good : GM.warn)),
                    ]),
                    Text(
                      [
                        tr(lang, '${b['activeMembers']} عضو', '${b['activeMembers']} members'),
                        tr(lang, '${b['newMembers']} جديد', '${b['newMembers']} new'),
                        tr(lang, '${b['avgDailyVisits']} زيارة/يوم', '${b['avgDailyVisits']} visits/day'),
                        tr(lang, 'دخل ${money(b['revenue'] as num, cur)}', 'in ${money(b['revenue'] as num, cur)}'),
                        tr(lang, 'مصاريف ${money(b['expenses'] as num, cur)}', 'out ${money(b['expenses'] as num, cur)}'),
                        if (b['renewalRate'] != null) tr(lang, 'جدد ${((b['renewalRate'] as num) * 100).round()}%', '${((b['renewalRate'] as num) * 100).round()}% renewed'),
                      ].join(' · '),
                      style: const TextStyle(color: GM.muted, fontSize: 13),
                    ),
                  ]),
                ),
              ),
          ]),
        ),
        SectionTitle(tr(lang, 'الأعضاء بيكملوا ولا لأ', 'Are members staying')),
        AsyncView(
          ref.watch(retentionProvider(gym.id)),
          builder: (r) {
            final items = [for (final x in r['items'] as List) x as Map];
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (r['avgMonthsStayed'] != null) Text(tr(lang, 'العضو بيفضل في المتوسط ${r['avgMonthsStayed']} شهر', 'Members stay ${r['avgMonthsStayed']} months on average'), style: const TextStyle(fontWeight: FontWeight.w700)),
              for (final x in items)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(DateFormat.yMMM(lang).format(DateTime.parse('${x['month']}-01'))),
                  subtitle: Text(tr(lang, '${x['ended']} خلص · ${x['renewed']} جدد · ${x['lapsed']} مشي · ${x['newMembers']} جديد · ${x['activeAtEnd']} شغال', '${x['ended']} ended · ${x['renewed']} renewed · ${x['lapsed']} left · ${x['newMembers']} new · ${x['activeAtEnd']} active')),
                  trailing: x['renewalRate'] == null ? null : Text('${((x['renewalRate'] as num) * 100).round()}%', style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
            ]);
          },
        ),
        SectionTitle(tr(lang, 'الزحمة (آخر ٣٠ يوم)', 'Busy times (last 30 days)')),
        AsyncView(ref.watch(heatmapProvider(gym.id)), builder: (h) => _Heatmap(data: h, lang: lang)),
        SectionTitle(tr(lang, 'الموظفين', 'Staff')),
        AsyncView(
          ref.watch(staffSalesProvider((gymId: gym.id, month: m))),
          builder: (items) => Column(children: [
            if (items.isEmpty) Text(tr(lang, 'مفيش مبيعات الشهر ده', 'No sales this month'), style: const TextStyle(color: GM.muted)),
            for (final s in items)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text((s['name'] as String?) ?? '—', style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(tr(lang, '${s['memberships']} اشتراك · ${s['newMembers']} عضو جديد · ${s['ptSold']} PT · ${s['leadsWon']} مهتم اشترك', '${s['memberships']} memberships · ${s['newMembers']} new · ${s['ptSold']} PT · ${s['leadsWon']} leads won')),
                trailing: Text(money(s['received'] as num, cur), style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
          ]),
        ),
        SectionTitle(tr(lang, 'تصدير Excel للشهر', 'Export the month to Excel')),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (k, ar, en) in [('payments', 'المدفوعات', 'Payments'), ('expenses', 'المصاريف', 'Expenses'), ('checkins', 'الزيارات', 'Visits'), ('attendance', 'حضور الموظفين', 'Staff attendance'), ('payroll', 'المرتبات', 'Payroll')])
            OutlinedButton.icon(style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), onPressed: () => _export(k), icon: const Icon(Icons.download, size: 18), label: Text(tr(lang, ar, en))),
        ]),
      ]),
    );
  }
}

class _Heatmap extends StatelessWidget {
  const _Heatmap({required this.data, required this.lang});
  final Map<String, dynamic> data;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final cells = {for (final c in (data['cells'] as List).cast<Map>()) '${c['weekday']}:${c['hour']}': c['visits'] as int};
    final max = (data['max'] as int);
    if (max == 0) return Text(tr(lang, 'مفيش زيارات كفاية لسه', 'Not enough visits yet'), style: const TextStyle(color: GM.muted));
    const hours = [6, 8, 10, 12, 14, 16, 18, 20, 22];
    return Column(children: [
      Row(children: [
        const SizedBox(width: 52),
        for (final h in hours) Expanded(child: Text('$h', textAlign: TextAlign.center, style: const TextStyle(fontSize: 10, color: GM.faint))),
      ]),
      for (var d = 0; d < 7; d++)
        Row(children: [
          SizedBox(width: 52, child: Text(weekdayName(d, lang), style: const TextStyle(fontSize: 11))),
          for (final h in hours)
            Expanded(
              child: Container(
                height: 20,
                margin: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: Color.lerp(GM.surfaceHigh, GM.accent, (((cells['$d:$h'] ?? 0) + (cells['$d:${h + 1}'] ?? 0)) / (max * 2)).clamp(0, 1).toDouble()),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
        ]),
    ]);
  }
}

// ============================================================ setup card
/// On the owner's overview until the basics are done.
class SetupCard extends ConsumerWidget {
  const SetupCard({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _starter(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'باقات جاهزة', 'Starter plans')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr(lang, 'اكتب سعر الشهر، وهنعمل شهر و٣ و٦ شهور وسنة بخصم بسيط للأطول. تقدر تعدلهم بعدين.', "Type the monthly price; we'll make 1, 3, 6 and 12 months with a small discount for longer ones. You can edit them later.")),
          TextField(controller: ctl, autofocus: true, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'سعر الشهر', 'Monthly price'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'اعملهم', 'Create'))),
        ],
      ),
    );
    final v = double.tryParse(ctl.text.trim());
    ctl.dispose();
    if (ok != true || v == null || !context.mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/plans/starter', {'monthlyPrice': v}), done: tr(lang, 'الباقات اتعملت', 'Plans created'));
    ref.invalidate(setupProvider(gym.id));
    ref.invalidate(plansProvider(gym.id));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final s = ref.watch(setupProvider(gym.id)).value;
    if (s == null || s['done'] == s['total']) return const SizedBox.shrink();
    final steps = (s['steps'] as List).cast<Map>().where((x) => x['optional'] != true).toList();
    String name(String k) => switch (k) {
          'location' => tr(lang, 'حدد مكان الفرع على الخريطة', 'Pin the branch on the map'),
          'plans' => tr(lang, 'اعمل الباقات', 'Add your plans'),
          'members' => tr(lang, 'ضيف الأعضاء (أو استوردهم من Excel)', 'Add members (or import from Excel)'),
          'team' => tr(lang, 'ضيف الريسبشن والكوتشات', 'Add your desk staff and coaches'),
          _ => k,
        };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        border: GM.accent,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(lang, 'جهّز الجيم (${s['done']} من ${s['total']})', 'Set up your gym (${s['done']} of ${s['total']})'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: (s['done'] as int) / (s['total'] as int), minHeight: 6, borderRadius: BorderRadius.circular(4)),
          for (final st in steps)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(st['done'] == true ? Icons.check_circle : Icons.radio_button_unchecked, color: st['done'] == true ? GM.good : GM.muted),
              title: Text(name(st['key'] as String), style: TextStyle(decoration: st['done'] == true ? TextDecoration.lineThrough : null)),
              trailing: st['done'] == true
                  ? null
                  : switch (st['key']) {
                      'plans' => TextButton(onPressed: () => _starter(context, ref), child: Text(tr(lang, 'باقات جاهزة', 'Starter plans'))),
                      'members' => TextButton(
                          onPressed: () async {
                            await importMembers(context, ref, gym);
                            ref.invalidate(setupProvider(gym.id));
                          },
                          child: Text(tr(lang, 'استيراد', 'Import')),
                        ),
                      'location' => TextButton(
                          onPressed: () async {
                            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => GymSettingsScreen(gym: gym)));
                            ref.invalidate(setupProvider(gym.id));
                          },
                          child: Text(tr(lang, 'افتح', 'Open')),
                        ),
                      _ => null,
                    },
            ),
        ]),
      ),
    );
  }
}
