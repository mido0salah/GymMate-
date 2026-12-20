import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'equipment.dart';
import 'finance.dart';
import 'gym_dashboard.dart';
import 'member_detail.dart';
import 'pt_file.dart';
import 'staff.dart';

// Group classes (weekly schedule, booking, waitlist, roster) and personal
// training (packages, coaches, sessions) for the desk, coaches, owners and members.

final _day = DateFormat('yyyy-MM-dd');
String _iso(DateTime d) => _day.format(d);
String _today() => _iso(DateTime.now());

typedef _Range = ({String gymId, String from, int days});
final classScheduleProvider = FutureProvider.family<List<Map<String, dynamic>>, _Range>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/classes/schedule', query: {'from': k.from, 'days': k.days}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final classTemplatesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/classes') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final classRosterProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String classId, String date})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/classes/${k.classId}/roster', query: {'date': k.date}) as Map<String, dynamic>;
});
final myClassesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, memberId) async {
  final r = await ref.watch(apiProvider).get('/me/gyms/$memberId/classes') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final myPtProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, memberId) async {
  final r = await ref.watch(apiProvider).get('/me/gyms/$memberId/pt') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final ptPackagesProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, bool all})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/pt/packages', query: {if (k.all) 'all': true}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final ptCoachesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/pt/coaches') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final memberPtProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String memberId})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/members/${k.memberId}/pt') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final ptSessionsProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String from, int days, bool mine})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/pt/sessions', query: {'from': k.from, 'days': k.days, if (k.mine) 'mine': true}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final ptClientsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/pt/clients') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final classesPtReportProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String month})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/classes-pt/report', query: {'month': k.month}) as Map<String, dynamic>;
});

/// 0 = Sunday, as the server counts.
String weekdayName(int d, String lang) => lang == 'ar'
    ? const ['الأحد', 'الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت'][d]
    : const ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][d];

String dayLabel(String date, String lang) {
  final d = DateTime.parse(date);
  final t = DateTime.now();
  final diff = DateTime(d.year, d.month, d.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  final name = weekdayName(d.weekday % 7, lang);
  if (diff == 0) return tr(lang, 'النهارده', 'Today');
  if (diff == 1) return tr(lang, 'بكرة', 'Tomorrow');
  return '$name ${d.day}/${d.month}';
}

String bookingStatusName(String s, String lang) => switch (s) {
      'booked' => tr(lang, 'حاجز', 'Booked'),
      'waitlist' => tr(lang, 'انتظار', 'Waitlist'),
      'attended' => tr(lang, 'حضر', 'Attended'),
      'no_show' => tr(lang, 'مجاش', 'No-show'),
      'cancelled' => tr(lang, 'لغى', 'Cancelled'),
      _ => s,
    };

String sessionStatusName(String s, String lang) => switch (s) {
      'scheduled' => tr(lang, 'متحددة', 'Scheduled'),
      'done' => tr(lang, 'اتعملت', 'Done'),
      'no_show' => tr(lang, 'مجاش', 'No-show'),
      'cancelled' => tr(lang, 'اتلغت', 'Cancelled'),
      _ => s,
    };

String _time(BuildContext context, String iso) => TimeOfDay.fromDateTime(DateTime.parse(iso).toLocal()).format(context);
String _dateTime(BuildContext context, String iso, String lang) {
  final d = DateTime.parse(iso).toLocal();
  return '${dayLabel(_iso(d), lang)} ${TimeOfDay.fromDateTime(d).format(context)}';
}

Pill _bookingPill(String s, String lang) => switch (s) {
      'attended' || 'booked' => Pill(bookingStatusName(s, lang), fg: GM.good, bg: GM.goodBg),
      'waitlist' || 'no_show' => Pill(bookingStatusName(s, lang), fg: GM.warn, bg: GM.warnBg),
      _ => Pill(bookingStatusName(s, lang)),
    };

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

Widget _dayChips(String lang, List<String> days, String selected, ValueChanged<String> onPick) => SizedBox(
      height: 46,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), children: [
        for (final d in days)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ChoiceChip(label: Text(dayLabel(d, lang)), selected: d == selected, onSelected: (_) => onPick(d)),
          ),
      ]),
    );

final _compact = FilledButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 14));
final _compactOutline = OutlinedButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 12));

List<String> _nextDays(int n) => [for (var i = 0; i < n; i++) _iso(DateTime.now().add(Duration(days: i)))];

// =============================================================== desk: classes
/// The next week of classes, by day, with how full each one is.
class ClassesScreen extends ConsumerStatefulWidget {
  const ClassesScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<ClassesScreen> createState() => _ClassesScreenState();
}

class _ClassesScreenState extends ConsumerState<ClassesScreen> {
  late String _date = _today();

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = (gymId: widget.gym.id, from: _today(), days: 7);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الحصص', 'Classes')), actions: [
        TextButton.icon(
          onPressed: () async {
            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassSetupScreen(gym: widget.gym)));
            ref.invalidate(classScheduleProvider);
          },
          icon: const Icon(Icons.edit_calendar_outlined),
          label: Text(tr(lang, 'الجدول', 'Schedule')),
        ),
      ]),
      body: Column(children: [
        _dayChips(lang, _nextDays(7), _date, (d) => setState(() => _date = d)),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async => ref.invalidate(classScheduleProvider(key)),
            child: AsyncView(
              ref.watch(classScheduleProvider(key)),
              onRetry: () => ref.invalidate(classScheduleProvider(key)),
              builder: (all) {
                final items = all.where((o) => o['date'] == _date).toList();
                if (all.isEmpty) {
                  return ListView(padding: const EdgeInsets.all(24), children: [
                    Text(tr(lang, 'مفيش حصص لسه. اعمل جدول الحصص الأسبوعي والأعضاء يحجزوا من الأبلكيشن.', 'No classes yet. Set up the weekly schedule and members book from the app.'),
                        textAlign: TextAlign.center, style: const TextStyle(color: GM.muted)),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () async {
                        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassSetupScreen(gym: widget.gym)));
                        ref.invalidate(classScheduleProvider);
                      },
                      icon: const Icon(Icons.add),
                      label: Text(tr(lang, 'ضيف حصة', 'Add a class')),
                    ),
                  ]);
                }
                if (items.isEmpty) return ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش حصص اليوم ده', 'No classes this day'), textAlign: TextAlign.center))]);
                return ListView(padding: const EdgeInsets.all(12), children: [for (final o in items) ClassTile(occurrence: o, onTap: () => _open(o))]);
              },
            ),
          ),
        ),
      ]),
    );
  }

  Future<void> _open(Map<String, dynamic> o) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => RosterScreen(gym: widget.gym, classId: o['id'] as String, date: o['date'] as String)));
    ref.invalidate(classScheduleProvider);
  }
}

class ClassTile extends ConsumerWidget {
  const ClassTile({super.key, required this.occurrence, this.onTap, this.trailing});
  final Map<String, dynamic> occurrence;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final o = occurrence;
    final cancelled = o['cancelled'] == true;
    final full = (o['spotsLeft'] as int) == 0;
    return Card(
      child: ListTile(
        onTap: onTap,
        leading: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(o['startsAt'] as String, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          Text(tr(lang, '${o['durationMin']} د', '${o['durationMin']}m'), style: const TextStyle(color: GM.faint, fontSize: 11)),
        ]),
        title: Text(o['name'] as String, style: TextStyle(fontWeight: FontWeight.w700, decoration: cancelled ? TextDecoration.lineThrough : null)),
        subtitle: Text([
          if (o['coachName'] != null) o['coachName'],
          if (cancelled)
            tr(lang, 'اتلغت${(o['cancelReason'] ?? '') == '' ? '' : ': ${o['cancelReason']}'}', 'Cancelled${(o['cancelReason'] ?? '') == '' ? '' : ': ${o['cancelReason']}'}')
          else
            tr(lang, '${o['booked']}/${o['capacity']} حاجزين', '${o['booked']}/${o['capacity']} booked'),
          if ((o['waitlist'] as int) > 0) tr(lang, '${o['waitlist']} انتظار', '${o['waitlist']} waiting'),
        ].join(' · ')),
        trailing: trailing ??
            (cancelled
                ? Pill(tr(lang, 'ملغية', 'Off'), fg: GM.warn, bg: GM.warnBg)
                : full
                    ? Pill(tr(lang, 'كاملة', 'Full'), fg: GM.warn, bg: GM.warnBg)
                    : Pill(tr(lang, 'فاضل ${o['spotsLeft']}', '${o['spotsLeft']} left'), fg: GM.good, bg: GM.goodBg)),
      ),
    );
  }
}

/// Who's in a class on one date: book members, mark attendance, cancel.
class RosterScreen extends ConsumerWidget {
  const RosterScreen({super.key, required this.gym, required this.classId, required this.date});
  final GymInfo gym;
  final String classId, date;

  ({String gymId, String classId, String date}) get _key => (gymId: gym.id, classId: classId, date: date);

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(classRosterProvider(_key));
    ref.invalidate(classScheduleProvider);
  }

  Future<void> _book(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final m = await pickMember(context, ref, gym);
    if (m == null || !context.mounted) return;
    Map? r;
    await _try(context, ref, () async => r = await ref.read(apiProvider).post('/gyms/${gym.id}/classes/$classId/bookings', {'memberId': m.id, 'date': date}) as Map);
    if (r != null && context.mounted) {
      toast(context, r!['status'] == 'waitlist' ? tr(lang, 'الحصة كاملة، اتحط في الانتظار', 'Class full: added to the waitlist') : tr(lang, 'اتحجز', 'Booked'));
    }
    await _refresh(ref);
  }

  Future<void> _cancelDate(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'إلغاء الحصة يوم $date؟', 'Cancel this class on $date?')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr(lang, 'كل الحاجزين هيوصلهم إشعار.', 'Everyone booked gets a notification.')),
          TextField(controller: ctl, decoration: InputDecoration(labelText: tr(lang, 'السبب (اختياري)', 'Reason (optional)'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'رجوع', 'Back'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'إلغاء الحصة', 'Cancel class'))),
        ],
      ),
    );
    final reason = ctl.text.trim();
    ctl.dispose();
    if (ok != true || !context.mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/classes/$classId/cancel-date', {'date': date, 'reason': reason}), done: tr(lang, 'اتلغت', 'Cancelled'));
    await _refresh(ref);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    final past = date.compareTo(_today()) <= 0;
    return AsyncView(
      ref.watch(classRosterProvider(_key)),
      onRetry: () => ref.invalidate(classRosterProvider(_key)),
      builder: (r) {
        final c = r['class'] as Map;
        final items = [for (final x in r['items'] as List) x as Map];
        final active = items.where((x) => x['status'] != 'cancelled' && x['status'] != 'waitlist').toList();
        final waiting = items.where((x) => x['status'] == 'waitlist').toList();
        final cancelled = r['cancelled'] == true;
        return Scaffold(
          appBar: AppBar(
            title: Text('${c['name']} · ${c['startsAt']}'),
            actions: [
              if (!cancelled && date.compareTo(_today()) >= 0)
                PopupMenuButton<String>(
                  onSelected: (_) => _cancelDate(context, ref),
                  itemBuilder: (_) => [PopupMenuItem(value: 'cancel', child: Text(tr(lang, 'إلغاء الحصة اليوم ده', 'Cancel this date')))],
                ),
            ],
          ),
          floatingActionButton: cancelled
              ? null
              : FloatingActionButton.extended(onPressed: () => _book(context, ref), icon: const Icon(Icons.person_add_alt), label: Text(tr(lang, 'احجز لعضو', 'Book a member'))),
          body: RefreshIndicator(
            onRefresh: () => _refresh(ref),
            child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 90), children: [
              Text(
                [dayLabel(date, lang), if (c['coachName'] != null) c['coachName'], tr(lang, '${active.length}/${c['capacity']} حاجزين', '${active.length}/${c['capacity']} booked')].join(' · '),
                style: const TextStyle(color: GM.muted),
              ),
              if (cancelled) Padding(padding: const EdgeInsets.only(top: 8), child: Pill(tr(lang, 'الحصة دي ملغية', 'This class is cancelled'), fg: GM.warn, bg: GM.warnBg)),
              if (items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'محدش حاجز لسه', 'No one booked yet'), textAlign: TextAlign.center)),
              for (final b in active)
                Card(
                  child: ListTile(
                    title: Text(b['fullName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text((b['phone'] as String?) ?? '', textDirection: TextDirection.ltr, textAlign: TextAlign.start),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: b['memberId'] as String))),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (past && !cancelled) ...[
                        IconButton(
                          tooltip: tr(lang, 'حضر', 'Attended'),
                          icon: Icon(b['status'] == 'attended' ? Icons.check_circle : Icons.check_circle_outline, color: GM.good),
                          onPressed: () async {
                            await _try(context, ref, () => api.post('/gyms/${gym.id}/class-bookings/${b['bookingId']}/attendance', {'status': 'attended'}));
                            await _refresh(ref);
                          },
                        ),
                        IconButton(
                          tooltip: tr(lang, 'مجاش', 'No-show'),
                          icon: Icon(b['status'] == 'no_show' ? Icons.cancel : Icons.cancel_outlined, color: GM.warn),
                          onPressed: () async {
                            await _try(context, ref, () => api.post('/gyms/${gym.id}/class-bookings/${b['bookingId']}/attendance', {'status': 'no_show'}));
                            await _refresh(ref);
                          },
                        ),
                      ] else
                        _bookingPill(b['status'] as String, lang),
                      if (b['status'] == 'booked' && !cancelled)
                        IconButton(
                          tooltip: tr(lang, 'إلغاء الحجز', 'Cancel booking'),
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () async {
                            await _try(context, ref, () => api.post('/gyms/${gym.id}/class-bookings/${b['bookingId']}/cancel'), done: tr(lang, 'اتلغى الحجز', 'Booking cancelled'));
                            await _refresh(ref);
                          },
                        ),
                    ]),
                  ),
                ),
              if (waiting.isNotEmpty) ...[
                SectionTitle(tr(lang, 'قائمة الانتظار', 'Waitlist')),
                for (final (i, b) in waiting.indexed)
                  ListTile(
                    leading: CircleAvatar(radius: 14, child: Text('${i + 1}')),
                    title: Text(b['fullName'] as String),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () async {
                        await _try(context, ref, () => api.post('/gyms/${gym.id}/class-bookings/${b['bookingId']}/cancel'));
                        await _refresh(ref);
                      },
                    ),
                  ),
              ],
            ]),
          ),
        );
      },
    );
  }
}

/// Search the gym's members and pick one.
Future<GymMember?> pickMember(BuildContext context, WidgetRef ref, GymInfo gym) => showModalBottomSheet<GymMember>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _MemberPicker(gym: gym),
    );

class _MemberPicker extends ConsumerStatefulWidget {
  const _MemberPicker({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends ConsumerState<_MemberPicker> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final q = (gymId: widget.gym.id, filter: 'active', q: _q);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'اسم أو موبايل', 'Name or phone'), border: const OutlineInputBorder()),
              onChanged: (v) => setState(() => _q = v.trim()),
            ),
          ),
          Expanded(
            child: AsyncView(
              ref.watch(gymMembersProvider(q)),
              builder: (items) => ListView(children: [
                for (final m in items)
                  ListTile(title: Text(m.fullName), subtitle: m.phone == null ? null : Text(m.phone!, textDirection: TextDirection.ltr, textAlign: TextAlign.start), onTap: () => Navigator.pop(context, m)),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The weekly schedule: add classes on chosen weekdays, change or archive them.
class ClassSetupScreen extends ConsumerWidget {
  const ClassSetupScreen({super.key, required this.gym});
  final GymInfo gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'جدول الحصص الأسبوعي', 'Weekly class schedule'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          if (await showClassForm(context, ref, gym) && context.mounted) ref.invalidate(classTemplatesProvider(gym.id));
        },
        icon: const Icon(Icons.add),
        label: Text(tr(lang, 'حصة جديدة', 'New class')),
      ),
      body: AsyncView(
        ref.watch(classTemplatesProvider(gym.id)),
        onRetry: () => ref.invalidate(classTemplatesProvider(gym.id)),
        builder: (items) {
          final active = items.where((c) => c['status'] == 'active').toList();
          if (active.isEmpty) {
            return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'ضيف أول حصة: الاسم والأيام والميعاد وعدد الأماكن.', 'Add your first class: name, days, time and spots.'), textAlign: TextAlign.center)));
          }
          return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 90), children: [
            for (var d = 0; d < 7; d++)
              if (active.any((c) => c['weekday'] == d)) ...[
                SectionTitle(weekdayName(d, lang)),
                for (final c in active.where((c) => c['weekday'] == d))
                  Card(
                    child: ListTile(
                      leading: Text(c['startsAt'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                      title: Text(c['name'] as String),
                      subtitle: Text([
                        if (c['coachName'] != null) c['coachName'],
                        tr(lang, '${c['capacity']} مكان', '${c['capacity']} spots'),
                        tr(lang, '${c['durationMin']} دقيقة', '${c['durationMin']} min'),
                        if (c['gender'] == 'female') tr(lang, 'ستات بس', 'Women only'),
                        if (c['gender'] == 'male') tr(lang, 'رجالة بس', 'Men only'),
                      ].join(' · ')),
                      trailing: PopupMenuButton<String>(
                        onSelected: (v) async {
                          if (v == 'edit') {
                            if (await showClassForm(context, ref, gym, existing: c) && context.mounted) ref.invalidate(classTemplatesProvider(gym.id));
                          } else {
                            await _try(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/classes/${c['id']}', {'status': 'archived'}));
                            ref.invalidate(classTemplatesProvider(gym.id));
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(value: 'edit', child: Text(tr(lang, 'تعديل', 'Edit'))),
                          PopupMenuItem(value: 'archive', child: Text(tr(lang, 'وقّفها', 'Stop it'))),
                        ],
                      ),
                    ),
                  ),
              ],
          ]);
        },
      ),
    );
  }
}

/// Add a class (one entry per chosen weekday) or edit one. Returns true when saved.
Future<bool> showClassForm(BuildContext context, WidgetRef ref, GymInfo gym, {Map<String, dynamic>? existing}) async {
  final lang = ref.read(langProvider);
  List<Branch> branches;
  List<Map<String, dynamic>> coaches;
  try {
    branches = await ref.read(branchesProvider(gym.id).future);
    coaches = await ref.read(ptCoachesProvider(gym.id).future).catchError((_) => <Map<String, dynamic>>[]);
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
  if (!context.mounted) return false;
  final name = TextEditingController(text: existing?['name'] as String? ?? '');
  final cap = TextEditingController(text: '${existing?['capacity'] ?? 20}');
  final dur = TextEditingController(text: '${existing?['durationMin'] ?? 60}');
  final coachTyped = TextEditingController(text: existing != null && existing['coachUserId'] == null ? (existing['coachName'] as String? ?? '') : '');
  var branchId = existing?['branchId'] as String? ?? branches.firstOrNull?.id;
  var days = <int>{if (existing != null) existing['weekday'] as int};
  var time = existing == null
      ? const TimeOfDay(hour: 19, minute: 0)
      : TimeOfDay(hour: int.parse((existing['startsAt'] as String).substring(0, 2)), minute: int.parse((existing['startsAt'] as String).substring(3, 5)));
  String? coachId = existing?['coachUserId'] as String?;
  String? gender = existing?['gender'] as String?;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(existing == null ? tr(lang, 'حصة جديدة', 'New class') : tr(lang, 'تعديل الحصة', 'Edit class'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            const SizedBox(height: 10),
            TextField(controller: name, decoration: InputDecoration(labelText: tr(lang, 'اسم الحصة (زومبا، كروس فت…)', 'Class name (Zumba, CrossFit…)'), border: const OutlineInputBorder())),
            if (branches.length > 1 && existing == null) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: branchId,
                decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch'), border: const OutlineInputBorder()),
                items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                onChanged: (v) => set(() => branchId = v),
              ),
            ],
            const SizedBox(height: 10),
            Text(existing == null ? tr(lang, 'الأيام', 'Days') : tr(lang, 'اليوم', 'Day')),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (var d = 0; d < 7; d++)
                FilterChip(
                  label: Text(weekdayName(d, lang)),
                  selected: days.contains(d),
                  onSelected: (s) => set(() => existing != null ? days = {d} : (s ? days.add(d) : days.remove(d))),
                ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.schedule),
                  label: Text(time.format(ctx)),
                  onPressed: () async {
                    final t = await showTimePicker(context: ctx, initialTime: time);
                    if (t != null) set(() => time = t);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: dur, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'المدة بالدقايق', 'Minutes'), border: const OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: cap, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الأماكن', 'Spots'), border: const OutlineInputBorder()))),
            ]),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              initialValue: coaches.any((c) => c['userId'] == coachId) ? coachId : null,
              decoration: InputDecoration(labelText: tr(lang, 'الكوتش', 'Coach'), border: const OutlineInputBorder()),
              items: [
                DropdownMenuItem(value: null, child: Text(tr(lang, 'اكتب الاسم', 'Type a name'))),
                for (final c in coaches) DropdownMenuItem(value: c['userId'] as String, child: Text(c['name'] as String)),
              ],
              onChanged: (v) => set(() => coachId = v),
            ),
            if (coachId == null) ...[
              const SizedBox(height: 8),
              TextField(controller: coachTyped, decoration: InputDecoration(labelText: tr(lang, 'اسم الكوتش (اختياري)', 'Coach name (optional)'), border: const OutlineInputBorder())),
            ],
            const SizedBox(height: 8),
            Wrap(spacing: 6, children: [
              for (final (g, label) in [(null, tr(lang, 'للكل', 'Everyone')), ('female', tr(lang, 'ستات بس', 'Women only')), ('male', tr(lang, 'رجالة بس', 'Men only'))])
                ChoiceChip(label: Text(label), selected: gender == g, onSelected: (_) => set(() => gender = g)),
            ]),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ]),
        ),
      ),
    ),
  );
  if (ok != true || !context.mounted) return false;
  final hhmm = '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  final body = {
    'name': name.text.trim(),
    'coachUserId': coachId,
    'coachName': coachId == null && coachTyped.text.trim().isNotEmpty ? coachTyped.text.trim() : null,
    'startsAt': hhmm,
    'durationMin': int.tryParse(dur.text.trim()) ?? 60,
    'capacity': int.tryParse(cap.text.trim()) ?? 20,
    'gender': gender,
  };
  if (days.isEmpty) {
    toast(context, tr(lang, 'اختار يوم واحد على الأقل', 'Pick at least one day'));
    return false;
  }
  return _try(
    context,
    ref,
    () => existing == null
        ? ref.read(apiProvider).post('/gyms/${gym.id}/classes', {...body, 'branchId': branchId, 'weekdays': days.toList()..sort()})
        : ref.read(apiProvider).patch('/gyms/${gym.id}/classes/${existing['id']}', {...body, 'weekday': days.first}),
    done: tr(lang, 'اتحفظت', 'Saved'),
  );
}

// ================================================================== PT (desk)
/// Personal training at the desk: today's sessions, active clients, and packages.
class PtScreen extends ConsumerStatefulWidget {
  const PtScreen({super.key, required this.gym, this.mine = false});
  final GymInfo gym;

  /// A coach's own sessions and clients only.
  final bool mine;
  @override
  ConsumerState<PtScreen> createState() => _PtScreenState();
}

class _PtScreenState extends ConsumerState<PtScreen> {
  late String _date = _today();

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final gym = widget.gym;
    final key = (gymId: gym.id, from: _date, days: 1, mine: widget.mine);
    return DefaultTabController(
      length: widget.mine ? 2 : 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'التدريب الشخصي', 'Personal training')),
          bottom: TabBar(tabs: [
            Tab(text: tr(lang, 'الجلسات', 'Sessions')),
            Tab(text: tr(lang, 'العملاء', 'Clients')),
            if (!widget.mine) Tab(text: tr(lang, 'الباقات', 'Packages')),
          ]),
        ),
        body: TabBarView(children: [
          Column(children: [
            _dayChips(lang, _nextDays(7), _date, (d) => setState(() => _date = d)),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async => ref.invalidate(ptSessionsProvider(key)),
                child: AsyncView(
                  ref.watch(ptSessionsProvider(key)),
                  onRetry: () => ref.invalidate(ptSessionsProvider(key)),
                  builder: (items) => items.isEmpty
                      ? ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش جلسات اليوم ده', 'No sessions this day'), textAlign: TextAlign.center))])
                      : ListView(padding: const EdgeInsets.all(12), children: [
                          for (final s in items) SessionTile(gym: gym, session: s, showMember: true, onChanged: () => ref.invalidate(ptSessionsProvider)),
                        ]),
                ),
              ),
            ),
          ]),
          RefreshIndicator(
            onRefresh: () async => ref.invalidate(ptClientsProvider(gym.id)),
            child: AsyncView(
              ref.watch(ptClientsProvider(gym.id)),
              onRetry: () => ref.invalidate(ptClientsProvider(gym.id)),
              builder: (items) => items.isEmpty
                  ? ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش عملاء تدريب شخصي دلوقتي', 'No PT clients right now'), textAlign: TextAlign.center))])
                  : ListView(padding: const EdgeInsets.all(12), children: [
                      for (final s in items)
                        Card(
                          child: ListTile(
                            title: Text(s['memberName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                            subtitle: Text([
                              lang == 'ar' ? s['nameAr'] : s['nameEn'],
                              if (s['coachName'] != null) s['coachName'],
                              tr(lang, 'لحد ${s['endsOn']}', 'until ${s['endsOn']}'),
                            ].join(' · ')),
                            trailing: _sessionsLeftPill(s, lang),
                            onTap: widget.mine ? () => _clientSheet(context, s) : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: s['memberId'] as String))),
                          ),
                        ),
                    ]),
            ),
          ),
          if (!widget.mine) _PtPackages(gym: gym),
        ]),
      ),
    );
  }

  /// A coach can't open the member file, so show the package and schedule from here.
  Future<void> _clientSheet(BuildContext context, Map<String, dynamic> s) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (sheet) => Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              PtSubscriptionCard(gym: widget.gym, sub: s, onChanged: () => ref.invalidate(ptClientsProvider(widget.gym.id))),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(sheet);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtFileScreen(gym: widget.gym, memberId: s['memberId'] as String)));
                },
                icon: const Icon(Icons.folder_shared_outlined),
                label: Text(tr(ref.read(langProvider), 'ملف التدريب', 'Training file')),
              ),
            ]),
          ),
        ),
      );
}

Widget _sessionsLeftPill(Map s, String lang) {
  final left = s['sessionsLeft'] as int;
  return left <= 1
      ? Pill(tr(lang, 'فاضل $left', '$left left'), fg: GM.warn, bg: GM.warnBg)
      : Pill(tr(lang, 'فاضل $left', '$left left'), fg: GM.good, bg: GM.goodBg);
}

class SessionTile extends ConsumerWidget {
  const SessionTile({super.key, required this.gym, required this.session, required this.onChanged, this.showMember = false});
  final GymInfo gym;
  final Map<String, dynamic> session;
  final VoidCallback onChanged;
  final bool showMember;

  Future<void> _mark(BuildContext context, WidgetRef ref, String status) async {
    final lang = ref.read(langProvider);
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/pt/sessions/${session['id']}/mark', {'status': status}), done: sessionStatusName(status, lang));
    onChanged();
    ref.invalidate(memberPtProvider);
    ref.invalidate(ptClientsProvider(gym.id));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final s = session;
    final scheduled = s['status'] == 'scheduled';
    final at = s['scheduledAt'] as String;
    final soon = DateTime.parse(at).isBefore(DateTime.now().add(const Duration(hours: 1)));
    return Card(
      child: ListTile(
        leading: Text(_time(context, at), style: const TextStyle(fontWeight: FontWeight.w800)),
        title: Text(showMember ? s['memberName'] as String : _dateTime(context, at, lang), style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text([if (s['coachName'] != null) s['coachName'], tr(lang, '${s['durationMin']} دقيقة', '${s['durationMin']} min'), if ((s['note'] as String).isNotEmpty) s['note']].join(' · ')),
        trailing: !scheduled
            ? Pill(sessionStatusName(s['status'] as String, lang), fg: s['status'] == 'done' ? GM.good : GM.warn, bg: s['status'] == 'done' ? GM.goodBg : GM.warnBg)
            : PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert),
                onSelected: (v) => _mark(context, ref, v),
                itemBuilder: (_) => [
                  if (soon) PopupMenuItem(value: 'done', child: Text(tr(lang, 'اتعملت', 'Done'))),
                  if (soon) PopupMenuItem(value: 'no_show', child: Text(tr(lang, 'العضو مجاش', 'No-show'))),
                  PopupMenuItem(value: 'cancelled', child: Text(tr(lang, 'إلغاء (ترجع الجلسة)', 'Cancel (gives it back)'))),
                ],
              ),
      ),
    );
  }
}

/// One PT package of a member: sessions left, payments, and its sessions.
class PtSubscriptionCard extends ConsumerWidget {
  const PtSubscriptionCard({super.key, required this.gym, required this.sub, required this.onChanged});
  final GymInfo gym;
  final Map<String, dynamic> sub;
  final VoidCallback onChanged;

  Future<void> _schedule(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final now = DateTime.now();
    final d = await showDatePicker(context: context, firstDate: now, lastDate: DateTime.parse(sub['endsOn'] as String).add(const Duration(days: 1)), helpText: tr(lang, 'يوم الجلسة', 'Session day'));
    if (d == null || !context.mounted) return;
    final t = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 18, minute: 0));
    if (t == null || !context.mounted) return;
    final at = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/pt/subscriptions/${sub['id']}/sessions', {'scheduledAt': at.toUtc().toIso8601String()}),
        done: tr(lang, 'الجلسة اتحددت والعضو وصله إشعار', 'Session booked; the member was notified'));
    onChanged();
    ref.invalidate(ptSessionsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final s = sub;
    final active = s['status'] == 'active';
    final balance = s['balance'] as num;
    final sessions = [for (final x in s['sessions'] as List) x as Map<String, dynamic>];
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text((lang == 'ar' ? s['nameAr'] : s['nameEn']) as String, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          if (active) _sessionsLeftPill(s, lang) else Pill(s['status'] == 'finished' ? tr(lang, 'خلصت', 'Finished') : s['status'] == 'expired' ? tr(lang, 'انتهت', 'Expired') : tr(lang, 'ملغية', 'Cancelled')),
        ]),
        Text([
          if (s['coachName'] != null) tr(lang, 'مع ${s['coachName']}', 'with ${s['coachName']}'),
          tr(lang, '${s['sessionsUsed']} من ${s['sessionsTotal']} جلسة', '${s['sessionsUsed']} of ${s['sessionsTotal']} sessions'),
          tr(lang, 'لحد ${s['endsOn']}', 'until ${s['endsOn']}'),
        ].join(' · '), style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: (s['sessionsUsed'] as int) / (s['sessionsTotal'] as int), minHeight: 6, borderRadius: BorderRadius.circular(4)),
        if (balance > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(tr(lang, 'باقي عليه ${money(balance, gym.currency)}', 'Still owes ${money(balance, gym.currency)}'), style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w700)),
          ),
        for (final x in sessions.take(6)) SessionTile(gym: gym, session: x, onChanged: onChanged),
        if (active)
          Wrap(spacing: 8, runSpacing: 4, children: [
            FilledButton.tonalIcon(style: _compact, onPressed: () => _schedule(context, ref), icon: const Icon(Icons.event_available, size: 18), label: Text(tr(lang, 'حدد جلسة', 'Book a session'))),
            if (balance > 0)
              OutlinedButton(
                onPressed: () async {
                  final pid = await _payPt(context, ref, gym, s);
                  if (pid != null && context.mounted) {
                    onChanged();
                    await shareReceipt(context, ref, gym, pid);
                  }
                },
                child: Text(tr(lang, 'تسجيل دفع', 'Record payment')),
              ),
          ]),
      ]),
    );
  }
}

Future<String?> _payPt(BuildContext context, WidgetRef ref, GymInfo gym, Map s) async {
  final lang = ref.read(langProvider);
  final amount = TextEditingController(text: '${s['balance']}');
  var method = 'cash';
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(tr(lang, 'دفع التدريب الشخصي', 'PT payment')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'المبلغ', 'Amount'))),
          const SizedBox(height: 10),
          _methods(lang, method, (m) => set(() => method = m)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'سجّل', 'Record'))),
        ],
      ),
    ),
  );
  final v = double.tryParse(amount.text.trim());
  amount.dispose();
  if (ok != true || v == null || v <= 0 || !context.mounted) return null;
  String? id;
  await _try(context, ref, () async {
    final r = await ref.read(apiProvider).post('/gyms/${gym.id}/pt/subscriptions/${s['id']}/payments', {'amount': v, 'method': method}) as Map;
    id = r['paymentId'] as String?;
  });
  return id;
}

Widget _methods(String lang, String value, ValueChanged<String> onChanged) => SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [for (final m in ['cash', 'card', 'wallet']) ButtonSegment(value: m, label: Text(methodName(m, lang)))],
      selected: {value},
      onSelectionChanged: (s) => onChanged(s.first),
    );

/// The PT part of a member's file: their packages, and selling a new one.
class MemberPtSection extends ConsumerWidget {
  const MemberPtSection({super.key, required this.gym, required this.memberId, required this.memberName});
  final GymInfo gym;
  final String memberId, memberName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final key = (gymId: gym.id, memberId: memberId);
    final subs = ref.watch(memberPtProvider(key));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'التدريب الشخصي', 'Personal training')),
      AsyncView(
        subs,
        onRetry: () => ref.invalidate(memberPtProvider(key)),
        builder: (items) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final s in items.where((s) => s['status'] == 'active'))
            Padding(padding: const EdgeInsets.only(bottom: 8), child: PtSubscriptionCard(gym: gym, sub: s, onChanged: () => ref.invalidate(memberPtProvider(key)))),
          for (final s in items.where((s) => s['status'] != 'active').take(3))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text((lang == 'ar' ? s['nameAr'] : s['nameEn']) as String),
              subtitle: Text('${s['startsOn']} → ${s['endsOn']} · ${s['sessionsUsed']}/${s['sessionsTotal']}'),
            ),
          OutlinedButton.icon(
            onPressed: () async {
              final pid = await Navigator.of(context).push<String?>(MaterialPageRoute(builder: (_) => SellPtScreen(gym: gym, memberId: memberId, memberName: memberName)));
              ref.invalidate(memberPtProvider(key));
              ref.invalidate(gymMemberProvider(key));
              if (pid != null && pid.isNotEmpty && context.mounted) await shareReceipt(context, ref, gym, pid);
            },
            icon: const Icon(Icons.fitness_center),
            label: Text(tr(lang, 'بيع باقة تدريب شخصي', 'Sell a PT package')),
          ),
          if (ref.watch(meProvider).value?.gymIdsWith({'gym_owner', 'gym_manager', 'branch_manager'}).contains(gym.id) ?? false)
            TextButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtFileScreen(gym: gym, memberId: memberId))),
              icon: const Icon(Icons.folder_shared_outlined),
              label: Text(tr(lang, 'ملف التدريب والقياسات', 'Training file and measurements')),
            ),
        ]),
      ),
    ]);
  }
}

/// Sell a PT package: package, coach, discount, and what's paid now.
/// Pops with the payment id ('' when nothing was paid).
class SellPtScreen extends ConsumerStatefulWidget {
  const SellPtScreen({super.key, required this.gym, required this.memberId, required this.memberName});
  final GymInfo gym;
  final String memberId, memberName;
  @override
  ConsumerState<SellPtScreen> createState() => _SellPtScreenState();
}

class _SellPtScreenState extends ConsumerState<SellPtScreen> {
  Map<String, dynamic>? _pkg;
  String? _coach;
  String _method = 'cash';
  final _paid = TextEditingController();
  final _discount = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _paid.dispose();
    _discount.dispose();
    super.dispose();
  }

  double get _disc => double.tryParse(_discount.text.trim()) ?? 0;
  double get _total => _pkg == null ? 0 : ((_pkg!['price'] as num) - _disc).clamp(0, double.infinity).toDouble();

  Future<void> _save() async {
    if (_pkg == null) return;
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/members/${widget.memberId}/pt', {
        'packageId': _pkg!['id'],
        'coachUserId': _coach,
        'amountPaid': double.tryParse(_paid.text.trim()) ?? 0,
        'method': _method,
        'discount': _disc,
      }) as Map;
      if (mounted) Navigator.pop(context, (r['paymentId'] as String?) ?? '');
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cur = widget.gym.currency;
    final coaches = ref.watch(ptCoachesProvider(widget.gym.id)).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تدريب شخصي لـ ${widget.memberName}', 'PT for ${widget.memberName}'))),
      body: AsyncView(
        ref.watch(ptPackagesProvider((gymId: widget.gym.id, all: false))),
        onRetry: () => ref.invalidate(ptPackagesProvider((gymId: widget.gym.id, all: false))),
        builder: (pkgs) => ListView(padding: const EdgeInsets.all(16), children: [
          if (pkgs.isEmpty) Text(tr(lang, 'مفيش باقات تدريب شخصي. المالك يضيفها من شاشة التدريب الشخصي.', 'No PT packages yet. The owner adds them from the PT screen.')),
          for (final p in pkgs)
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: _pkg?['id'] == p['id'] ? GM.accent : Colors.transparent, width: 2)),
              child: ListTile(
                title: Text((lang == 'ar' ? p['nameAr'] : p['nameEn']) as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(tr(lang, '${p['sessions']} جلسة · صالحة ${p['validDays']} يوم', '${p['sessions']} sessions · valid ${p['validDays']} days')),
                trailing: Text(money(p['price'] as num, cur), style: const TextStyle(fontWeight: FontWeight.w800)),
                onTap: () => setState(() {
                  _pkg = p;
                  _paid.text = '${_total % 1 == 0 ? _total.toInt() : _total}';
                }),
              ),
            ),
          if (_pkg != null) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              initialValue: _coach,
              decoration: InputDecoration(labelText: tr(lang, 'الكوتش', 'Coach'), border: const OutlineInputBorder()),
              items: [
                DropdownMenuItem(value: null, child: Text(tr(lang, 'بعدين', 'Later'))),
                for (final c in coaches) DropdownMenuItem(value: c['userId'] as String, child: Text(c['name'] as String)),
              ],
              onChanged: (v) => setState(() => _coach = v),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _discount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'خصم (اختياري)', 'Discount (optional)'), border: const OutlineInputBorder()),
              onChanged: (_) => setState(() => _paid.text = '${_total % 1 == 0 ? _total.toInt() : _total}'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _paid,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'المدفوع دلوقتي', 'Paid now'), border: const OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            _methods(lang, _method, (m) => setState(() => _method = m)),
            const SizedBox(height: 10),
            Text(tr(lang, 'الإجمالي ${money(_total, cur)}', 'Total ${money(_total, cur)}'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            if ((double.tryParse(_paid.text.trim()) ?? 0) < _total)
              Text(tr(lang, 'الباقي ${money(_total - (double.tryParse(_paid.text.trim()) ?? 0), cur)}', 'Remaining ${money(_total - (double.tryParse(_paid.text.trim()) ?? 0), cur)}'), style: const TextStyle(color: GM.warn)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'بيع', 'Sell'))),
          ],
        ]),
      ),
    );
  }
}

class _PtPackages extends ConsumerWidget {
  const _PtPackages({required this.gym});
  final GymInfo gym;

  Future<void> _form(BuildContext context, WidgetRef ref, [Map<String, dynamic>? p]) async {
    final lang = ref.read(langProvider);
    final ar = TextEditingController(text: p?['nameAr'] as String? ?? '');
    final en = TextEditingController(text: p?['nameEn'] as String? ?? '');
    final sessions = TextEditingController(text: '${p?['sessions'] ?? 12}');
    final price = TextEditingController(text: p == null ? '' : '${p['price']}');
    final valid = TextEditingController(text: '${p?['validDays'] ?? 45}');
    final share = TextEditingController(text: '${p?['coachSharePct'] ?? 0}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(p == null ? tr(lang, 'باقة تدريب شخصي', 'PT package') : tr(lang, 'تعديل الباقة', 'Edit package')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic name'))),
            TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English name'))),
            TextField(controller: sessions, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الجلسات', 'Sessions'))),
            TextField(controller: price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'السعر', 'Price'))),
            TextField(controller: valid, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'صالحة كام يوم', 'Valid for days'))),
            TextField(
              controller: share,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'نسبة الكوتش من السعر %', "Coach's share of the price %"), helperText: tr(lang, 'بتتحسب على الجلسات اللي اتعملت', 'Earned per session done')),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final body = {
      'nameAr': ar.text.trim(),
      'nameEn': en.text.trim().isEmpty ? ar.text.trim() : en.text.trim(),
      'sessions': int.tryParse(sessions.text.trim()) ?? 0,
      'price': double.tryParse(price.text.trim()) ?? 0,
      'validDays': int.tryParse(valid.text.trim()) ?? 0,
      'coachSharePct': double.tryParse(share.text.trim()) ?? 0,
    };
    final api = ref.read(apiProvider);
    await _try(context, ref, () => p == null ? api.post('/gyms/${gym.id}/pt/packages', body) : api.patch('/gyms/${gym.id}/pt/packages/${p['id']}', body), done: tr(lang, 'اتحفظت', 'Saved'));
    ref.invalidate(ptPackagesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final key = (gymId: gym.id, all: true);
    return AsyncView(
      ref.watch(ptPackagesProvider(key)),
      onRetry: () => ref.invalidate(ptPackagesProvider(key)),
      builder: (items) => ListView(padding: const EdgeInsets.all(12), children: [
        for (final p in items)
          Card(
            child: ListTile(
              title: Text((lang == 'ar' ? p['nameAr'] : p['nameEn']) as String, style: TextStyle(fontWeight: FontWeight.w700, color: p['status'] == 'active' ? null : GM.faint)),
              subtitle: Text([tr(lang, '${p['sessions']} جلسة · ${p['validDays']} يوم', '${p['sessions']} sessions · ${p['validDays']} days'), if ((p['coachSharePct'] ?? 0) as num > 0) tr(lang, 'الكوتش ${p['coachSharePct']}%', 'Coach ${p['coachSharePct']}%')].join(' · ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(money(p['price'] as num, gym.currency), style: const TextStyle(fontWeight: FontWeight.w800)),
                Switch(
                  value: p['status'] == 'active',
                  onChanged: (v) async {
                    await _try(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/pt/packages/${p['id']}', {'status': v ? 'active' : 'archived'}));
                    ref.invalidate(ptPackagesProvider);
                  },
                ),
              ]),
              onTap: () => _form(context, ref, p),
            ),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: () => _form(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'باقة جديدة', 'New package'))),
      ]),
    );
  }
}

// ================================================================== report
class ClassesPtReportScreen extends ConsumerStatefulWidget {
  const ClassesPtReportScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<ClassesPtReportScreen> createState() => _ClassesPtReportScreenState();
}

class _ClassesPtReportScreenState extends ConsumerState<ClassesPtReportScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final m = DateFormat('yyyy-MM').format(_month);
    final key = (gymId: widget.gym.id, month: m);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تقرير الحصص والتدريب', 'Classes and PT report'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1))),
          Expanded(child: Text(DateFormat.yMMMM(lang).format(_month), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800))),
          IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1))),
        ]),
        AsyncView(
          ref.watch(classesPtReportProvider(key)),
          onRetry: () => ref.invalidate(classesPtReportProvider(key)),
          builder: (r) {
            final classes = [for (final x in r['classes'] as List) x as Map];
            final coaches = [for (final x in r['coaches'] as List) x as Map];
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SectionTitle(tr(lang, 'الحصص', 'Classes')),
              if (classes.isEmpty) Text(tr(lang, 'مفيش حصص', 'No classes'), style: const TextStyle(color: GM.muted)),
              for (final c in classes)
                Card(
                  child: ListTile(
                    title: Text('${c['name']} · ${weekdayName(c['weekday'] as int, lang)} ${c['startsAt']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(tr(lang, '${c['runs']} مرة · ${c['booked']} حجز · ${c['attended']} حضور · ${c['noShows']} مجاش · ${c['lateCancels']} لغى متأخر',
                        '${c['runs']} runs · ${c['booked']} booked · ${c['attended']} came · ${c['noShows']} no-show · ${c['lateCancels']} late cancels')),
                    trailing: c['fillRate'] == null ? null : Text('${((c['fillRate'] as num) * 100).round()}%', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                  ),
                ),
              SectionTitle(tr(lang, 'الكوتشات (تدريب شخصي)', 'Coaches (PT)')),
              if (coaches.isEmpty) Text(tr(lang, 'مفيش تدريب شخصي الشهر ده', 'No PT this month'), style: const TextStyle(color: GM.muted)),
              for (final c in coaches)
                Card(
                  child: ListTile(
                    title: Text((c['name'] as String?) ?? tr(lang, 'من غير كوتش', 'No coach'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(tr(lang, '${c['sessionsDone']} جلسة · ${c['noShows']} مجاش · ${c['activeClients']} عميل', '${c['sessionsDone']} sessions · ${c['noShows']} no-shows · ${c['activeClients']} clients')),
                    trailing: Text(money(c['sales'] as num, widget.gym.currency), style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
            ]);
          },
        ),
      ]),
    );
  }
}

// ============================================================ gym coach home
/// For a coach who works at a gym: today's PT sessions, their clients, today's classes.
class GymCoachPanel extends ConsumerWidget {
  const GymCoachPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    final ids = me?.gymIdsWith({'gym_coach'}).toSet() ?? const <String>{};
    if (ids.isEmpty) return const SizedBox.shrink();
    final gyms = (ref.watch(staffGymsProvider).value ?? const <GymInfo>[]).where((g) => ids.contains(g.id)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final gym in gyms)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Panel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(tr(lang, 'شغلي في ${gym.name}', 'My work at ${gym.name}'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
              const SizedBox(height: 6),
              MyShiftCard(gym: gym),
              AsyncView(
                ref.watch(ptSessionsProvider((gymId: gym.id, from: _today(), days: 1, mine: true))),
                builder: (s) => Text(
                  s.isEmpty ? tr(lang, 'مفيش جلسات تدريب شخصي النهارده', 'No PT sessions today') : tr(lang, '${s.length} جلسة النهارده، أولها ${_time(context, s.first['scheduledAt'] as String)}', '${s.length} sessions today, first at ${_time(context, s.first['scheduledAt'] as String)}'),
                  style: const TextStyle(color: GM.muted),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtScreen(gym: gym, mine: true))),
                    icon: const Icon(Icons.fitness_center, size: 18),
                    label: Text(tr(lang, 'جلساتي وعملائي', 'My sessions')),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassesScreen(gym: gym))),
                    icon: const Icon(Icons.groups_outlined, size: 18),
                    label: Text(tr(lang, 'الحصص', 'Classes')),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachDeskScreen(gym: gym))),
                icon: const Icon(Icons.folder_shared_outlined, size: 18),
                label: Text(tr(lang, 'ملفات عملائي والمتابعة', 'My client files')),
              ),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EquipmentScreen(gym: gym))),
                icon: const Icon(Icons.build_outlined, size: 18),
                label: Text(tr(lang, 'الأجهزة: بلّغ عن عطل', 'Equipment: report a fault')),
              ),
            ]),
          ),
        ),
    ]);
  }
}

// ================================================================== member
/// The member's classes for the coming week: book, cancel, and their waitlist place.
class MyClassesScreen extends ConsumerStatefulWidget {
  const MyClassesScreen({super.key, required this.gym});
  final MyGym gym;
  @override
  ConsumerState<MyClassesScreen> createState() => _MyClassesScreenState();
}

class _MyClassesScreenState extends ConsumerState<MyClassesScreen> {
  late String _date = _today();

  Future<void> _book(Map o) async {
    final lang = ref.read(langProvider);
    Map? r;
    await _try(context, ref, () async => r = await ref.read(apiProvider).post('/me/gyms/${widget.gym.memberId}/classes/${o['id']}/book', {'date': o['date']}) as Map);
    if (r != null && mounted) {
      toast(context, r!['status'] == 'waitlist' ? tr(lang, 'الحصة كاملة، انت في الانتظار وهنبلغك لو مكان فضي', "It's full: you're on the waitlist and we'll tell you if a spot opens") : tr(lang, 'اتحجزلك ✅', 'Booked ✅'));
    }
    ref.invalidate(myClassesProvider(widget.gym.memberId));
  }

  Future<void> _cancel(Map o) async {
    final lang = ref.read(langProvider);
    final late = o['myStatus'] == 'booked' && _minutesTo(o) < (o['cancelCutoffMin'] as int);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'تلغي الحجز؟', 'Cancel your booking?')),
        content: late ? Text(tr(lang, 'الحصة قربت، الإلغاء هيتحسب إلغاء متأخر.', 'The class is soon, so this counts as a late cancel.')) : null,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'لا', 'No'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'الغي', 'Cancel it'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).post('/me/class-bookings/${o['myBookingId']}/cancel'), done: tr(lang, 'اتلغى', 'Cancelled'));
    ref.invalidate(myClassesProvider(widget.gym.memberId));
  }

  int _minutesTo(Map o) {
    final d = DateTime.parse('${o['date']}T${o['startsAt']}:00');
    return d.difference(DateTime.now()).inMinutes;
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final id = widget.gym.memberId;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'حصص ${widget.gym.gymName}', '${widget.gym.gymName} classes'))),
      body: Column(children: [
        _dayChips(lang, _nextDays(7), _date, (d) => setState(() => _date = d)),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async => ref.invalidate(myClassesProvider(id)),
            child: AsyncView(
              ref.watch(myClassesProvider(id)),
              onRetry: () => ref.invalidate(myClassesProvider(id)),
              builder: (all) {
                final items = all.where((o) => o['date'] == _date).toList();
                if (items.isEmpty) {
                  return ListView(children: [
                    Padding(padding: const EdgeInsets.all(24), child: Text(all.isEmpty ? tr(lang, 'الجيم لسه منزلش جدول حصص', "The gym hasn't posted classes yet") : tr(lang, 'مفيش حصص اليوم ده', 'No classes this day'), textAlign: TextAlign.center)),
                  ]);
                }
                return ListView(padding: const EdgeInsets.all(12), children: [
                  for (final o in items)
                    ClassTile(
                      occurrence: o,
                      trailing: switch (o['myStatus']) {
                        'booked' => FilledButton.tonal(style: _compact, onPressed: () => _cancel(o), child: Text(tr(lang, 'حاجز ✓', 'Booked ✓'))),
                        'waitlist' => OutlinedButton(style: _compactOutline, onPressed: () => _cancel(o), child: Text(tr(lang, 'انتظار #${o['waitlistPosition']}', 'Waitlist #${o['waitlistPosition']}'))),
                        'attended' => Pill(tr(lang, 'حضرت', 'Attended'), fg: GM.good, bg: GM.goodBg),
                        'no_show' => Pill(tr(lang, 'مجيتش', 'Missed'), fg: GM.warn, bg: GM.warnBg),
                        _ when o['cancelled'] == true => Pill(tr(lang, 'ملغية', 'Off'), fg: GM.warn, bg: GM.warnBg),
                        _ when o['bookable'] == true => FilledButton(
                            style: _compact,
                            onPressed: () => _book(o),
                            child: Text((o['spotsLeft'] as int) > 0 ? tr(lang, 'احجز', 'Book') : tr(lang, 'انتظار', 'Waitlist')),
                          ),
                        _ => Text(tr(lang, 'مش متاحة', 'Closed'), style: const TextStyle(color: GM.faint)),
                      },
                    ),
                ]);
              },
            ),
          ),
        ),
      ]),
    );
  }
}

/// On the member's gym card: their PT package and next session, and a way into classes.
class MyGymExtras extends ConsumerWidget {
  const MyGymExtras({super.key, required this.gym});
  final MyGym gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final pt = ref.watch(myPtProvider(gym.memberId)).value ?? const [];
    final classes = ref.watch(myClassesProvider(gym.memberId)).value ?? const [];
    final active = pt.where((s) => s['status'] == 'active').toList();
    final myNext = classes.where((o) => o['myStatus'] == 'booked' || o['myStatus'] == 'waitlist').firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final s in active) ...[
        const Divider(),
        Row(children: [
          const Icon(Icons.fitness_center, size: 18),
          const SizedBox(width: 6),
          Expanded(child: Text(tr(lang, 'تدريب شخصي${s['coachName'] == null ? '' : ' مع ${s['coachName']}'}', 'Personal training${s['coachName'] == null ? '' : ' with ${s['coachName']}'}'), style: const TextStyle(fontWeight: FontWeight.w700))),
          _sessionsLeftPill(s, lang),
        ]),
        for (final x in (s['sessions'] as List).cast<Map>().where((x) => x['status'] == 'scheduled' && DateTime.parse(x['scheduledAt'] as String).isAfter(DateTime.now())).take(2))
          Text(tr(lang, 'جلسة ${_dateTime(context, x['scheduledAt'] as String, lang)}', 'Session ${_dateTime(context, x['scheduledAt'] as String, lang)}'), style: const TextStyle(color: GM.muted)),
      ],
      if (myNext != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            myNext['myStatus'] == 'waitlist'
                ? tr(lang, 'في انتظار ${myNext['name']} ${dayLabel(myNext['date'] as String, lang)} (#${myNext['waitlistPosition']})', 'Waitlisted: ${myNext['name']} ${dayLabel(myNext['date'] as String, lang)} (#${myNext['waitlistPosition']})')
                : tr(lang, 'حصتك الجاية: ${myNext['name']} ${dayLabel(myNext['date'] as String, lang)} ${myNext['startsAt']}', 'Next class: ${myNext['name']} ${dayLabel(myNext['date'] as String, lang)} ${myNext['startsAt']}'),
          ),
        ),
      if (classes.isNotEmpty)
        TextButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MyClassesScreen(gym: gym))),
          icon: const Icon(Icons.event_available),
          label: Text(tr(lang, 'احجز حصة', 'Book a class')),
        ),
    ]);
  }
}
