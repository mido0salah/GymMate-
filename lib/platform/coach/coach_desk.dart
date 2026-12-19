import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/ai_screens.dart' show AiProgramScreen;
import '../api/models.dart';
import '../payments/payments.dart' show egp, WalletScreen;
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'client_detail.dart';
import 'coach_brand.dart' show openBrand;
import 'coach_business.dart';
import 'coach_engagement.dart';
import 'coach_nutrition.dart';
import 'program_editor.dart';

// The coach's daily command center: today's numbers, who needs attention,
// the client roster, private notes, payments outside the app, the program
// library and one message to many clients.

// ------------------------------------------------------------------ data
class RosterEntry {
  RosterEntry(this.json);
  final Map<String, dynamic> json;
  String get linkId => json['linkId'] as String;
  String get clientUserId => json['clientUserId'] as String;
  String get name => json['name'] as String;
  String get mode => json['mode'] as String;
  String get status => json['status'] as String;
  List<String> get tags => [for (final t in json['tags'] as List? ?? const []) t as String];
  DateTime? get lastWorkoutAt => json['lastWorkoutAt'] == null ? null : DateTime.parse(json['lastWorkoutAt'] as String).toLocal();
  int get workouts7d => json['workouts7d'] as int? ?? 0;
  int? get plannedPerWeek => json['plannedPerWeek'] as int?;
  int? get compliancePct => json['compliancePct'] as int?;
  String? programTitle(String lang) => (lang == 'ar' ? json['programTitleAr'] : json['programTitleEn']) as String?;
  String? get checkinWaitingId => json['checkinWaitingId'] as String?;
  double? get weightKg => (json['weightKg'] as num?)?.toDouble();
  double? get weightChange30d => (json['weightChange30d'] as num?)?.toDouble();
  String? get paidUntil => json['paidUntil'] as String?;
  int? get daysLeft => json['daysLeft'] as int?;
  int get unread => json['unread'] as int? ?? 0;
  int? get nutritionPct => json['nutritionPct'] as int?;
  int? get habitsPct => json['habitsPct'] as int?;
  List<String> get reasons => [for (final r in json['reasons'] as List? ?? const []) r as String];

  CoachLink toLink() => CoachLink({
        'id': linkId, 'coachUserId': '', 'clientUserId': clientUserId, 'otherName': name, 'mode': mode, 'status': status, 'source': 'invite',
        'lastWorkoutAt': json['lastWorkoutAt'],
      });
}

typedef Roster = ({List<RosterEntry> items, List<String> tags});

final coachDashboardProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/coach/dashboard') as Map<String, dynamic>);

final coachRosterProvider = FutureProvider<Roster>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/roster') as Map;
  return (items: [for (final x in r['items'] as List) RosterEntry(x as Map<String, dynamic>)], tags: [for (final t in r['tags'] as List) t as String]);
});

final clientNotesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('/coach/clients/$clientId/notes') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final clientPaymentsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('/coach/clients/$clientId/payments') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final coachLibraryProvider = FutureProvider<List<Program>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/library') as Map;
  return [for (final x in r['items'] as List) Program(x as Map<String, dynamic>)];
});

final coachIncomeProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, month) async => await ref.watch(apiProvider).get('/coach/income', query: {'month': month}) as Map<String, dynamic>);

/// Reloads everything the coach's lists and numbers come from.
void refreshCoachDesk(WidgetRef ref) {
  ref.invalidate(coachDashboardProvider);
  ref.invalidate(coachRosterProvider);
  ref.invalidate(coachClientsProvider);
}

String monthKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

String coachMethodName(String m, String lang) => switch (m) {
      'cash' => tr(lang, 'كاش', 'Cash'),
      'instapay' => 'InstaPay',
      'wallet' => tr(lang, 'محفظة موبايل', 'Mobile wallet'),
      'bank_transfer' => tr(lang, 'تحويل بنكي', 'Bank transfer'),
      _ => tr(lang, 'أخرى', 'Other'),
    };

/// A short label and colour for why a client needs attention.
(String, Color, Color) reasonLabel(String reason, RosterEntry e, String lang) => switch (reason) {
      'checkin_waiting' => (tr(lang, 'متابعة مستنية ردك', 'Check-in to answer'), GM.blue, const Color(0xFF16233A)),
      'expired' => (tr(lang, 'الاشتراك خلص من ${-(e.daysLeft ?? 0)} يوم', 'Paid period ended ${-(e.daysLeft ?? 0)}d ago'), const Color(0xFFFF7A7A), const Color(0xFF3A1717)),
      'ending_soon' => (e.daysLeft == 0 ? tr(lang, 'الاشتراك بيخلص النهارده', 'Paid period ends today') : tr(lang, 'الاشتراك فاضل ${e.daysLeft} يوم', '${e.daysLeft}d left'), GM.warn, GM.warnBg),
      'inactive' => (e.lastWorkoutAt == null
              ? tr(lang, 'لسه متمرنش', 'No workouts yet')
              : tr(lang, 'متمرنش من ${DateTime.now().difference(e.lastWorkoutAt!).inDays} يوم', 'No workout in ${DateTime.now().difference(e.lastWorkoutAt!).inDays}d'),
          GM.warn, GM.warnBg),
      'no_program' => (tr(lang, 'من غير برنامج', 'No program'), GM.pink, const Color(0xFF2E1A33)),
      'missed_checkin' => (tr(lang, 'مبعتش متابعة الأسبوع اللي فات', "Missed last week's check-in"), GM.muted, GM.surfaceHigh),
      _ => (reason, GM.muted, GM.surfaceHigh),
    };

Future<void> openClient(BuildContext context, WidgetRef ref, RosterEntry e) async {
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClientDetail(link: e.toLink())));
  refreshCoachDesk(ref);
}

// ------------------------------------------------------------- invite
Future<void> inviteClient(BuildContext context, WidgetRef ref) async {
  final lang = ref.read(langProvider);
  final ctl = TextEditingController();
  var mode = 'online';
  final value = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(tr(lang, 'ادعي عميل', 'Invite a client')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: ctl,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(labelText: tr(lang, 'إيميل أو موبايل العميل على GymMate', "Client's GymMate email or phone"), hintText: 'name@mail.com / 01xxxxxxxxx'),
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: [
              ButtonSegment(value: 'online', label: Text(tr(lang, 'أونلاين', 'Online'))),
              ButtonSegment(value: 'in_gym', label: Text(tr(lang, 'في الجيم', 'In gym'))),
            ],
            selected: {mode},
            onSelectionChanged: (s) => setLocal(() => mode = s.first),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'ابعت', 'Send'))),
        ],
      ),
    ),
  );
  ctl.dispose();
  if (value == null || value.isEmpty) return;
  final body = <String, dynamic>{'mode': mode};
  if (value.contains('@')) {
    body['email'] = value;
  } else {
    final digits = value.replaceAll(RegExp(r'[^\d+]'), '');
    body['phone'] = digits.startsWith('+') ? digits : digits.startsWith('0') ? '+2$digits' : '+$digits';
  }
  try {
    await ref.read(apiProvider).post('/coach/clients/invite', body);
    refreshCoachDesk(ref);
    if (context.mounted) toast(context, tr(lang, 'الدعوة اتبعتت', 'Invite sent'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

// --------------------------------------------------------------- today
/// The coach's home: this month's income, the numbers, quick actions and
/// the clients who need attention, most urgent first.
class CoachToday extends ConsumerWidget {
  const CoachToday({super.key, required this.onClients});
  final VoidCallback onClients;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachDashboardProvider),
      onRetry: () => ref.invalidate(coachDashboardProvider),
      builder: (d) {
        final attention = [for (final x in d['attention'] as List) RosterEntry(x as Map<String, dynamic>)];
        final wallet = ref.watch(walletProvider('coach')).value;
        final requests = d['pendingRequests'] as int;
        final ending = (d['endingSoon'] as int) + (d['expired'] as int);
        final compliance = d['avgCompliancePct'] as int?;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Panel(
            border: GM.border,
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CoachIncomeScreen())),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(tr(lang, 'دخلك الشهر ده', 'Income this month'), style: const TextStyle(color: GM.muted, fontSize: 13))),
                const Icon(Icons.chevron_left, color: GM.faint, size: 18),
              ]),
              Text(egp(d['incomeTotal'] as num, lang), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: GM.accent)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 6, children: [
                Pill(tr(lang, 'من التطبيق ${egp(d['incomeApp'] as num, lang)}', 'In the app ${egp(d['incomeApp'] as num, lang)}')),
                Pill(tr(lang, 'برّه التطبيق ${egp(d['incomeOffApp'] as num, lang)}', 'Outside the app ${egp(d['incomeOffApp'] as num, lang)}')),
                if (wallet != null) Pill(tr(lang, 'متاح للسحب ${egp(wallet.available, lang)}', 'To withdraw ${egp(wallet.available, lang)}'), fg: GM.good, bg: GM.goodBg),
              ]),
            ]),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: Metric(tr(lang, 'عملاء نشطين', 'Active clients'), '${d['activeClients']}/${d['maxClients']}',
                note: (d['pausedClients'] as int) > 0 ? tr(lang, '${d['pausedClients']} متوقفين', '${d['pausedClients']} paused') : null)),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'الالتزام', 'Compliance'), compliance == null ? '—' : '$compliance%',
                note: tr(lang, '${d['workoutsThisWeek']} تمرين في ٧ أيام', '${d['workoutsThisWeek']} workouts in 7d'),
                noteColor: compliance != null && compliance < 50 ? GM.warn : GM.faint)),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: Metric(tr(lang, 'متابعات', 'Check-ins'), '${d['checkinsToReply']}', note: (d['checkinsToReply'] as int) > 0 ? tr(lang, 'مستنية ردك', 'to answer') : null, noteColor: GM.blue)),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'رسايل', 'Messages'), '${d['unreadMessages']}', note: (d['unreadMessages'] as int) > 0 ? tr(lang, 'مش مقروءة', 'unread') : null, noteColor: GM.warn)),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'تجديدات', 'Renewals'), '$ending', note: ending > 0 ? tr(lang, 'قرّبت تخلص', 'due soon') : null, noteColor: GM.warn)),
          ]),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              _Action(icon: Icons.person_add_alt, label: tr(lang, 'ادعي عميل', 'Invite'), onTap: () => inviteClient(context, ref)),
              _Action(icon: Icons.campaign_outlined, label: tr(lang, 'رسالة للكل', 'Message all'), onTap: () => openBroadcast(context, ref)),
              _Action(icon: Icons.library_books_outlined, label: tr(lang, 'مكتبة البرامج', 'Program library'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CoachLibraryScreen()))),
              _Action(icon: Icons.restaurant_menu, label: tr(lang, 'أنظمة الأكل', 'Meal plans'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MealLibraryScreen()))),
              _Action(icon: Icons.receipt_long_outlined, label: tr(lang, 'الدخل', 'Income'),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CoachIncomeScreen()))),
              _Action(icon: Icons.local_offer_outlined, label: tr(lang, 'أكواد وفورم', 'Codes & form'), onTap: () => openBusinessTools(context)),
              _Action(icon: Icons.storefront_outlined, label: tr(lang, 'صفحتي وتقييماتي', 'My page & reviews'), onTap: () => openBrand(context)),
              _Action(icon: Icons.auto_awesome_outlined, label: tr(lang, 'رسايل أوتوماتيك', 'Auto messages'), onTap: () => openAutomations(context)),
            ]),
          ),
          if (requests > 0) ...[
            const SizedBox(height: 12),
            Panel(
              border: GM.accent,
              onTap: onClients,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                const Icon(Icons.mark_email_unread_outlined, color: GM.accent),
                const SizedBox(width: 10),
                Expanded(child: Text(tr(lang, 'عندك $requests طلب تدريب جديد', 'You have $requests new coaching request(s)'), style: const TextStyle(fontWeight: FontWeight.w700))),
                const Icon(Icons.chevron_left, color: GM.faint),
              ]),
            ),
          ],
          Heading(tr(lang, 'محتاجين اهتمامك', 'Needs your attention'), action: tr(lang, 'كل العملاء', 'All clients'), onAction: onClients),
          if (attention.isEmpty)
            Panel(child: Text(tr(lang, 'كل عملائك ماشيين تمام النهارده 👌', 'Every client is on track today 👌'), style: const TextStyle(color: GM.muted))),
          for (final e in attention) Padding(padding: const EdgeInsets.only(bottom: 8), child: RosterCard(entry: e, onTap: () => openClient(context, ref, e))),
        ]);
      },
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 8),
        child: Panel(
          onTap: onTap,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 20, color: GM.accent),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
        ),
      );
}

// -------------------------------------------------------------- roster
/// One client: compliance this week, weight, paid-until and what's wrong.
class RosterCard extends ConsumerWidget {
  const RosterCard({super.key, required this.entry, required this.onTap});
  final RosterEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final e = entry;
    final pct = e.compliancePct;
    final barColor = pct == null ? GM.faint : pct >= 80 ? GM.good : pct >= 50 ? GM.warn : const Color(0xFFFF7A7A);
    final change = e.weightChange30d;
    final info = <String>[
      if (e.lastWorkoutAt != null)
        DateTime.now().difference(e.lastWorkoutAt!).inDays == 0
            ? tr(lang, 'اتمرن النهارده', 'Trained today')
            : tr(lang, 'آخر تمرين من ${DateTime.now().difference(e.lastWorkoutAt!).inDays} يوم', 'Last workout ${DateTime.now().difference(e.lastWorkoutAt!).inDays}d ago'),
      if (e.weightKg != null)
        '${fmtKg(e.weightKg!)} ${tr(lang, 'كجم', 'kg')}${change == null || change == 0 ? '' : ' (${change > 0 ? '+' : ''}${fmtKg(change)})'}',
      if (e.nutritionPct != null) tr(lang, 'أكل ${e.nutritionPct}%', 'Diet ${e.nutritionPct}%'),
      if (e.habitsPct != null) tr(lang, 'عادات ${e.habitsPct}%', 'Habits ${e.habitsPct}%'),
      if (e.paidUntil != null && (e.daysLeft ?? 0) > 7) tr(lang, 'مدفوع لحد ${e.paidUntil}', 'Paid until ${e.paidUntil}'),
    ];
    return Panel(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          CircleAvatar(backgroundColor: GM.surfaceHigh, child: Text(e.name.characters.firstOrNull ?? '?')),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(e.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
                if (e.status == 'paused') ...[const SizedBox(width: 6), Pill(tr(lang, 'متوقف', 'Paused'), fg: GM.muted)],
                if (e.mode == 'in_gym') ...[const SizedBox(width: 6), Pill(tr(lang, 'في الجيم', 'In gym'), fg: GM.blue)],
              ]),
              if (info.isNotEmpty) Text(info.join(' · '), style: const TextStyle(fontSize: 12, color: GM.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
          if (e.unread > 0) Badge(label: Text('${e.unread}'), child: const Icon(Icons.chat_bubble_outline, color: GM.faint, size: 20)),
        ]),
        if (e.status == 'active') ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(value: (pct ?? 0) / 100, minHeight: 6, backgroundColor: GM.surfaceHigh, color: barColor),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              e.plannedPerWeek == null ? tr(lang, 'من غير برنامج', 'No program') : tr(lang, '${e.workouts7d}/${e.plannedPerWeek} الأسبوع ده', '${e.workouts7d}/${e.plannedPerWeek} this week'),
              style: TextStyle(fontSize: 12, color: barColor, fontWeight: FontWeight.w700),
            ),
          ]),
        ],
        if (e.tags.isNotEmpty || e.reasons.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final r in e.reasons.where((r) => r != 'no_program' || e.plannedPerWeek != null))
              () {
                final (text, fg, bg) = reasonLabel(r, e, lang);
                return Pill(text, fg: fg, bg: bg);
              }(),
            for (final t in e.tags) Pill('#$t', fg: GM.accent),
          ]),
        ],
        if (needsIntake(e)) ...[
          const SizedBox(height: 6),
          Text(tr(lang, 'لسه ما ملاش فورم البيانات', 'Intake form not filled yet'), style: const TextStyle(fontSize: 12, color: GM.faint)),
        ],
      ]),
    );
  }
}

/// Search, filters (needs attention, renewals, inactive, paused, tags) and
/// the client cards.
class RosterList extends ConsumerStatefulWidget {
  const RosterList({super.key});
  @override
  ConsumerState<RosterList> createState() => _RosterListState();
}

class _RosterListState extends ConsumerState<RosterList> {
  String _filter = 'all';
  String? _tag;
  String _q = '';

  bool _keep(RosterEntry r) {
    if (_filter == 'attention' && r.reasons.isEmpty) return false;
    if (_filter == 'ending' && !r.reasons.any((x) => x == 'ending_soon' || x == 'expired')) return false;
    if (_filter == 'inactive' && !r.reasons.contains('inactive')) return false;
    if (_filter == 'paused' && r.status != 'paused') return false;
    if (_tag != null && !r.tags.contains(_tag)) return false;
    if (_q.isNotEmpty && !r.name.toLowerCase().contains(_q.toLowerCase())) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachRosterProvider),
      onRetry: () => ref.invalidate(coachRosterProvider),
      builder: (roster) {
        final all = roster.items;
        final shown = all.where(_keep).toList();
        int count(bool Function(RosterEntry) f) => all.where(f).length;
        final filters = [
          ('all', tr(lang, 'الكل', 'All'), all.length),
          ('attention', tr(lang, 'محتاجين اهتمام', 'Need attention'), count((r) => r.reasons.isNotEmpty)),
          ('ending', tr(lang, 'تجديدات', 'Renewals'), count((r) => r.reasons.any((x) => x == 'ending_soon' || x == 'expired'))),
          ('inactive', tr(lang, 'مش بيتمرنوا', 'Inactive'), count((r) => r.reasons.contains('inactive'))),
          ('paused', tr(lang, 'متوقفين', 'Paused'), count((r) => r.status == 'paused')),
        ];
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionTitle(tr(lang, 'عملائي (${all.length})', 'My clients (${all.length})')),
          if (all.length > 4)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'دوّر باسم العميل', 'Search by name'), isDense: true),
                onChanged: (v) => setState(() => _q = v.trim()),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final (key, label, n) in filters)
                if (key == 'all' || n > 0)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(label: Text('$label $n'), selected: _filter == key, onSelected: (_) => setState(() => _filter = key)),
                  ),
              for (final t in roster.tags)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: FilterChip(label: Text('#$t'), selected: _tag == t, onSelected: (v) => setState(() => _tag = v ? t : null)),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          if (all.isEmpty) Text(tr(lang, 'لسه معندكش عملاء. ادعي أول عميل أو انشر بروفايلك.', 'No clients yet. Invite one or publish your profile.'), style: const TextStyle(color: GM.muted)),
          if (all.isNotEmpty && shown.isEmpty) Text(tr(lang, 'مفيش عملاء بالفلتر ده.', 'No clients match.'), style: const TextStyle(color: GM.muted)),
          for (final e in shown) Padding(padding: const EdgeInsets.only(bottom: 8), child: RosterCard(entry: e, onTap: () => openClient(context, ref, e))),
        ]);
      },
    );
  }
}

// ------------------------------------------------------------ overview
/// A client at a glance: numbers, tags, private notes and payments.
class ClientOverview extends ConsumerWidget {
  const ClientOverview({super.key, required this.clientId});
  final String clientId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final entry = ref.watch(coachRosterProvider).value?.items.where((r) => r.clientUserId == clientId).firstOrNull;
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(coachRosterProvider);
        ref.invalidate(clientNotesProvider(clientId));
        ref.invalidate(clientPaymentsProvider(clientId));
        ref.invalidate(clientHabitsProvider(clientId));
      },
      child: ListView(padding: const EdgeInsets.all(16), children: [
        if (entry != null) ...[
          Row(children: [
            Expanded(child: Metric(tr(lang, 'الالتزام', 'Compliance'), entry.compliancePct == null ? '—' : '${entry.compliancePct}%',
                note: entry.plannedPerWeek == null ? tr(lang, 'من غير برنامج', 'No program') : tr(lang, '${entry.workouts7d}/${entry.plannedPerWeek} في ٧ أيام', '${entry.workouts7d}/${entry.plannedPerWeek} in 7d'))),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'الوزن', 'Weight'), entry.weightKg == null ? '—' : '${fmtKg(entry.weightKg!)} ${tr(lang, 'كجم', 'kg')}',
                note: entry.weightChange30d == null ? null : tr(lang, '${entry.weightChange30d! > 0 ? '+' : ''}${fmtKg(entry.weightChange30d!)} في شهر', '${entry.weightChange30d! > 0 ? '+' : ''}${fmtKg(entry.weightChange30d!)} in a month'))),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'مدفوع لحد', 'Paid until'), entry.paidUntil ?? '—',
                note: entry.daysLeft == null ? tr(lang, 'مفيش دفعات', 'No payments') : entry.daysLeft! < 0 ? tr(lang, 'خلص', 'Ended') : tr(lang, 'فاضل ${entry.daysLeft} يوم', '${entry.daysLeft}d left'),
                noteColor: (entry.daysLeft ?? 99) <= 7 ? GM.warn : GM.faint)),
          ]),
          if (entry.reasons.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final r in entry.reasons)
                () {
                  final (text, fg, bg) = reasonLabel(r, entry, lang);
                  return Pill(text, fg: fg, bg: bg);
                }(),
            ]),
          ],
          if (entry.paidUntil != null && (entry.daysLeft ?? 99) <= 7) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => remindRenewal(context, ref, clientId),
              icon: const Icon(Icons.notifications_active_outlined, size: 18),
              label: Text(tr(lang, 'فكّره بالتجديد', 'Remind to renew')),
            ),
          ],
          _Tags(clientId: clientId, tags: entry.tags),
        ],
        ClientHabits(clientId: clientId),
        IntakeSection(clientId: clientId),
        _Notes(clientId: clientId),
        _Payments(clientId: clientId),
      ]),
    );
  }
}

class _Tags extends ConsumerWidget {
  const _Tags({required this.clientId, required this.tags});
  final String clientId;
  final List<String> tags;

  Future<void> _save(BuildContext context, WidgetRef ref, List<String> next) async {
    try {
      await ref.read(apiProvider).put('/coach/clients/$clientId/tags', {'tags': next});
      refreshCoachDesk(ref);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final suggestions = ref.read(coachRosterProvider).value?.tags.where((t) => !tags.contains(t)).toList() ?? const <String>[];
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'ضيف تاج', 'Add a tag')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: ctl, autofocus: true, maxLength: 24, decoration: InputDecoration(hintText: tr(lang, 'تنشيف، VIP، إصابة ركبة...', 'cutting, VIP, knee injury...'))),
          if (suggestions.isNotEmpty)
            Wrap(spacing: 6, children: [for (final s in suggestions) ActionChip(label: Text(s), onPressed: () => Navigator.pop(ctx, s))]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'ضيف', 'Add'))),
        ],
      ),
    );
    ctl.dispose();
    if (t == null || t.isEmpty || tags.contains(t) || !context.mounted) return;
    await _save(context, ref, [...tags, t]);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'تاجز', 'Tags')),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final t in tags) InputChip(label: Text('#$t'), onDeleted: () => _save(context, ref, [...tags]..remove(t))),
        if (tags.length < 10) ActionChip(avatar: const Icon(Icons.add, size: 18), label: Text(tr(lang, 'تاج', 'Tag')), onPressed: () => _add(context, ref)),
      ]),
    ]);
  }
}

class _Notes extends ConsumerWidget {
  const _Notes({required this.clientId});
  final String clientId;

  Future<void> _edit(BuildContext context, WidgetRef ref, [Map<String, dynamic>? note]) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController(text: note?['body'] as String? ?? '');
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(note == null ? tr(lang, 'ملاحظة جديدة', 'New note') : tr(lang, 'عدّل الملاحظة', 'Edit note')),
        content: TextField(controller: ctl, maxLines: 5, autofocus: true, maxLength: 4000,
            decoration: InputDecoration(hintText: tr(lang, 'إصابات، أكل مش بيحبه، مواعيده... محدش بيشوفها غيرك', 'Injuries, foods they avoid, schedule... only you see this'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    ctl.dispose();
    if (text == null || text.isEmpty) return;
    try {
      if (note == null) {
        await ref.read(apiProvider).post('/coach/clients/$clientId/notes', {'body': text});
      } else {
        await ref.read(apiProvider).patch('/coach/notes/${note['id']}', {'body': text});
      }
      ref.invalidate(clientNotesProvider(clientId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _act(BuildContext context, WidgetRef ref, Map<String, dynamic> n, String action) async {
    try {
      if (action == 'pin') await ref.read(apiProvider).patch('/coach/notes/${n['id']}', {'pinned': !(n['pinned'] as bool)});
      if (action == 'delete') await ref.read(apiProvider).delete('/coach/notes/${n['id']}');
      if (action == 'edit' && context.mounted) return await _edit(context, ref, n);
      ref.invalidate(clientNotesProvider(clientId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'ملاحظاتي الخاصة', 'My private notes'),
          trailing: TextButton.icon(onPressed: () => _edit(context, ref), icon: const Icon(Icons.add, size: 18), label: Text(tr(lang, 'ملاحظة', 'Note')))),
      AsyncView(
        ref.watch(clientNotesProvider(clientId)),
        onRetry: () => ref.invalidate(clientNotesProvider(clientId)),
        builder: (notes) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (notes.isEmpty) Text(tr(lang, 'سجّل هنا اللي محتاج تفتكره عن العميل. العميل مش بيشوفها.', "Keep what you need to remember here. The client can't see it."), style: const TextStyle(color: GM.muted)),
          for (final n in notes)
            Card(
              child: ListTile(
                leading: n['pinned'] as bool ? const Icon(Icons.push_pin, color: GM.accent, size: 20) : null,
                title: Text(n['body'] as String),
                subtitle: Text((n['createdAt'] as String).substring(0, 10)),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) => _act(context, ref, n, v),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'pin', child: Text(n['pinned'] as bool ? tr(lang, 'شيل التثبيت', 'Unpin') : tr(lang, 'ثبّت فوق', 'Pin'))),
                    PopupMenuItem(value: 'edit', child: Text(tr(lang, 'عدّل', 'Edit'))),
                    PopupMenuItem(value: 'delete', child: Text(tr(lang, 'امسح', 'Delete'))),
                  ],
                ),
              ),
            ),
        ]),
      ),
    ]);
  }
}

/// Record a payment taken in cash, InstaPay or a wallet, and the period it covers.
Future<bool> recordCoachPayment(BuildContext context, WidgetRef ref, String clientId) async {
  final lang = ref.read(langProvider);
  final amount = TextEditingController();
  final note = TextEditingController();
  var method = 'instapay';
  var days = 30;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(lang, 'سجّل دفعة', 'Record a payment'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          Text(tr(lang, 'للفلوس اللي استلمتها برّه التطبيق. المدة بتبدأ بعد آخر فترة مدفوعة.', 'For money you took outside the app. The period starts after the last paid one.'),
              style: const TextStyle(color: GM.muted, fontSize: 12)),
          const SizedBox(height: 14),
          TextField(controller: amount, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'المبلغ', 'Amount'), suffixText: tr(lang, 'ج.م', 'EGP'))),
          const SizedBox(height: 12),
          Text(tr(lang, 'اتدفع إزاي', 'Paid by'), style: const TextStyle(color: GM.muted, fontSize: 13)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in ['instapay', 'cash', 'wallet', 'bank_transfer', 'other'])
              ChoiceChip(label: Text(coachMethodName(m, lang)), selected: method == m, onSelected: (_) => setLocal(() => method = m)),
          ]),
          const SizedBox(height: 12),
          Text(tr(lang, 'المدة', 'Period'), style: const TextStyle(color: GM.muted, fontSize: 13)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (d, label) in [(7, tr(lang, 'أسبوع', '1 week')), (14, tr(lang, 'أسبوعين', '2 weeks')), (30, tr(lang, 'شهر', '1 month')), (60, tr(lang, 'شهرين', '2 months')), (90, tr(lang, '٣ شهور', '3 months')), (180, tr(lang, '٦ شهور', '6 months'))])
              ChoiceChip(label: Text(label), selected: days == d, onSelected: (_) => setLocal(() => days = d)),
          ]),
          const SizedBox(height: 12),
          TextField(controller: note, maxLength: 300, decoration: InputDecoration(labelText: tr(lang, 'ملاحظة (اختياري)', 'Note (optional)'))),
          const SizedBox(height: 8),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'سجّل', 'Record'))),
        ]),
      ),
    ),
  );
  final value = double.tryParse(amount.text.replaceAll(',', '.'));
  final text = note.text.trim();
  amount.dispose();
  note.dispose();
  if (ok != true) return false;
  if (value == null || value <= 0) {
    if (context.mounted) toast(context, tr(lang, 'اكتب المبلغ', 'Enter the amount'));
    return false;
  }
  try {
    await ref.read(apiProvider).post('/coach/clients/$clientId/payments', {'amount': (value * 100).round() / 100, 'method': method, 'days': days, 'note': text});
    ref.invalidate(clientPaymentsProvider(clientId));
    refreshCoachDesk(ref);
    if (context.mounted) toast(context, tr(lang, 'الدفعة اتسجلت', 'Payment recorded'));
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

Future<void> voidCoachPayment(BuildContext context, WidgetRef ref, Map<String, dynamic> p, {VoidCallback? onDone}) async {
  final lang = ref.read(langProvider);
  final ctl = TextEditingController();
  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr(lang, 'إلغاء الدفعة؟', 'Cancel this payment?')),
      content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(labelText: tr(lang, 'السبب', 'Reason'))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'رجوع', 'Back'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'ألغي الدفعة', 'Cancel payment'))),
      ],
    ),
  );
  ctl.dispose();
  if (reason == null || reason.length < 2) return;
  try {
    await ref.read(apiProvider).post('/coach/payments/${p['id']}/void', {'reason': reason});
    ref.invalidate(clientPaymentsProvider(p['clientUserId'] as String));
    refreshCoachDesk(ref);
    onDone?.call();
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

class PaymentTile extends ConsumerWidget {
  const PaymentTile({super.key, required this.p, this.showClient = false, this.onVoided});
  final Map<String, dynamic> p;
  final bool showClient;
  final VoidCallback? onVoided;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final voided = p['voided'] as bool;
    final style = voided ? const TextStyle(decoration: TextDecoration.lineThrough, color: GM.faint) : null;
    return Card(
      child: ListTile(
        title: Text('${egp(p['amount'] as num, lang)} · ${coachMethodName(p['method'] as String, lang)}', style: style),
        subtitle: Text([
          if (showClient && p['clientName'] != null) p['clientName'] as String,
          tr(lang, 'من ${p['coversFrom']} لـ ${p['coversTo']}', '${p['coversFrom']} → ${p['coversTo']}'),
          if ((p['note'] as String).isNotEmpty) p['note'] as String,
          if (voided) tr(lang, 'اتلغت: ${p['voidReason']}', 'Cancelled: ${p['voidReason']}'),
        ].join(' · ')),
        trailing: voided
            ? null
            : Row(mainAxisSize: MainAxisSize.min, children: [
                if (p['receiptUrl'] != null)
                  IconButton(tooltip: tr(lang, 'ابعت الإيصال', 'Send receipt'), icon: const Icon(Icons.receipt_outlined), onPressed: () => shareCoachReceipt(context, ref, p)),
                IconButton(tooltip: tr(lang, 'إلغاء', 'Cancel'), icon: const Icon(Icons.undo), onPressed: () => voidCoachPayment(context, ref, p, onDone: onVoided)),
              ]),
      ),
    );
  }
}

class _Payments extends ConsumerWidget {
  const _Payments({required this.clientId});
  final String clientId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'المدفوعات', 'Payments'),
          trailing: TextButton.icon(onPressed: () => recordCoachPayment(context, ref, clientId), icon: const Icon(Icons.add, size: 18), label: Text(tr(lang, 'سجّل دفعة', 'Record')))),
      AsyncView(
        ref.watch(clientPaymentsProvider(clientId)),
        onRetry: () => ref.invalidate(clientPaymentsProvider(clientId)),
        builder: (items) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (items.isEmpty) Text(tr(lang, 'لو العميل دفعلك كاش أو InstaPay سجّلها هنا، وهنفكّرك قبل ما الاشتراك يخلص.', "If the client paid in cash or InstaPay, record it here and we'll remind you before it runs out."), style: const TextStyle(color: GM.muted)),
          for (final p in items) PaymentTile(p: p),
        ]),
      ),
    ]);
  }
}

// ------------------------------------------------------------- library
Program blankProgram(String lang) => Program({
      'id': '', 'source': 'library', 'titleEn': 'New program', 'titleAr': 'برنامج جديد', 'level': null, 'goal': null, 'isActive': false, 'version': 1,
      'days': [
        {'id': 'd0', 'index': 0, 'titleEn': 'Day 1', 'titleAr': 'يوم 1', 'exercises': <dynamic>[]},
      ],
    });

Future<Program> loadLibraryProgram(WidgetRef ref, String id) async => Program(await ref.read(apiProvider).get('/coach/library/$id') as Map<String, dynamic>);

/// Pick active clients and give each of them this library program.
Future<void> assignLibraryProgram(BuildContext context, WidgetRef ref, Program lib, {String? onlyClientId}) async {
  final lang = ref.read(langProvider);
  List<String>? ids;
  if (onlyClientId != null) {
    ids = [onlyClientId];
  } else {
    final roster = await ref.read(coachRosterProvider.future);
    final active = roster.items.where((r) => r.status == 'active').toList();
    if (!context.mounted) return;
    if (active.isEmpty) {
      toast(context, tr(lang, 'معندكش عملاء نشطين', 'You have no active clients'));
      return;
    }
    final picked = <String>{};
    ids = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (ctx, scroll) => Column(children: [
            ListTile(
              title: Text(tr(lang, 'ابعت "${lib.title(lang)}" لـ', 'Send "${lib.title(lang)}" to'), style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(tr(lang, 'هيبقى البرنامج الحالي لكل عميل تختاره', "It becomes each client's current program")),
              trailing: TextButton(
                onPressed: () => setLocal(() => picked.length == active.length ? picked.clear() : picked.addAll(active.map((r) => r.clientUserId))),
                child: Text(tr(lang, 'الكل', 'All')),
              ),
            ),
            Expanded(
              child: ListView(controller: scroll, children: [
                for (final r in active)
                  CheckboxListTile(
                    value: picked.contains(r.clientUserId),
                    title: Text(r.name),
                    subtitle: Text(r.programTitle(lang) ?? tr(lang, 'من غير برنامج', 'No program')),
                    onChanged: (v) => setLocal(() => v == true ? picked.add(r.clientUserId) : picked.remove(r.clientUserId)),
                  ),
              ]),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, picked.toList()),
                    child: Text(tr(lang, 'ابعت لـ ${picked.length}', 'Send to ${picked.length}')),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
  if (ids == null || ids.isEmpty) return;
  try {
    final r = await ref.read(apiProvider).post('/coach/library/${lib.id}/assign', {'clientIds': ids}) as Map;
    ref.invalidate(coachLibraryProvider);
    refreshCoachDesk(ref);
    for (final id in ids) {
      ref.invalidate(clientProgramsProvider(id));
    }
    if (context.mounted) toast(context, tr(lang, 'البرنامج اتبعت لـ ${(r['assigned'] as List).length} عميل', 'Sent to ${(r['assigned'] as List).length} client(s)'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

class CoachLibraryScreen extends ConsumerWidget {
  const CoachLibraryScreen({super.key});

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final templates = await ref.read(templatesProvider.future);
    if (!context.mounted) return;
    final start = await showModalBottomSheet<Program>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(tr(lang, 'ابدأ منين؟', 'Start from'), style: Theme.of(ctx).textTheme.titleMedium)),
          ListTile(
            leading: const Icon(Icons.auto_awesome),
            title: Text(tr(lang, 'اعمله بالذكاء الاصطناعي', 'Draft it with AI')),
            subtitle: Text(tr(lang, 'لعميل معيّن أو للمكتبة، وتعدّله بعدها', 'For a client or the library; edit it after')),
            onTap: () {
              Navigator.pop(ctx);
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiProgramScreen(forCoach: true)));
            },
          ),
          ListTile(leading: const Icon(Icons.edit_note), title: Text(tr(lang, 'برنامج فاضي', 'A blank program')), onTap: () => Navigator.pop(ctx, blankProgram(lang))),
          for (final t in templates)
            ListTile(leading: const Icon(Icons.copy_all_outlined), title: Text(t.title(lang)), subtitle: Text(tr(lang, '${t.days.length} أيام', '${t.days.length} days')), onTap: () => Navigator.pop(ctx, t)),
        ]),
      ),
    );
    if (start == null || !context.mounted) return;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ProgramEditor(initial: start, forLibrary: true, onSave: (body) => ref.read(apiProvider).post('/coach/library', body)),
    ));
    if (saved == true) ref.invalidate(coachLibraryProvider);
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, Program p) async {
    try {
      final full = await loadLibraryProgram(ref, p.id);
      if (!context.mounted) return;
      final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ProgramEditor(initial: full, forLibrary: true, onSave: (body) => ref.read(apiProvider).put('/coach/library/${p.id}', body)),
      ));
      if (saved == true) ref.invalidate(coachLibraryProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Program p) async {
    final lang = ref.read(langProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'تمسح "${p.title(lang)}" من المكتبة؟', 'Delete "${p.title(lang)}" from your library?')),
        content: Text(tr(lang, 'العملاء اللي استلموه هيفضل معاهم.', 'Clients who got it keep their copy.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'رجوع', 'Back'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'امسح', 'Delete'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(apiProvider).delete('/coach/library/${p.id}');
      ref.invalidate(coachLibraryProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'مكتبة البرامج', 'Program library'))),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _create(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'برنامج جديد', 'New program'))),
      body: AsyncView(
        ref.watch(coachLibraryProvider),
        onRetry: () => ref.invalidate(coachLibraryProvider),
        builder: (items) => RefreshIndicator(
          onRefresh: () async => ref.invalidate(coachLibraryProvider),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
            Text(tr(lang, 'اعمل البرنامج مرة واحدة وابعته لأي عدد من العملاء. وتقدر تحفظ أي برنامج عملته لعميل هنا.', 'Build a program once and send it to any number of clients. You can also save any client program here.'),
                style: const TextStyle(color: GM.muted)),
            const SizedBox(height: 12),
            if (items.isEmpty) Panel(child: Text(tr(lang, 'مكتبتك فاضية. ابدأ بأول برنامج.', 'Your library is empty. Start your first program.'))),
            for (final p in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Panel(
                  onTap: () => _edit(context, ref, p),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(p.title(lang), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(tr(lang, '${p.dayCount} أيام · اتبعت ${p.json['timesAssigned']} مرة', '${p.dayCount} days · sent ${p.json['timesAssigned']} times'), style: const TextStyle(color: GM.muted, fontSize: 12)),
                      ]),
                    ),
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                      onPressed: () => assignLibraryProgram(context, ref, p),
                      child: Text(tr(lang, 'ابعت', 'Send')),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (v) => v == 'edit' ? _edit(context, ref, p) : _delete(context, ref, p),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'edit', child: Text(tr(lang, 'عدّل', 'Edit'))),
                        PopupMenuItem(value: 'delete', child: Text(tr(lang, 'امسح', 'Delete'))),
                      ],
                    ),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------- broadcast
Future<void> openBroadcast(BuildContext context, WidgetRef ref) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BroadcastScreen()));

/// One message to every active client, or to those with a tag.
class BroadcastScreen extends ConsumerStatefulWidget {
  const BroadcastScreen({super.key});
  @override
  ConsumerState<BroadcastScreen> createState() => _BroadcastScreenState();
}

class _BroadcastScreenState extends ConsumerState<BroadcastScreen> {
  final _ctl = TextEditingController();
  String? _tag;
  bool _busy = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final lang = ref.read(langProvider);
    if (_ctl.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/coach/broadcast', {'body': _ctl.text.trim(), 'tag': ?_tag}) as Map;
      ref.invalidate(conversationsProvider);
      if (!mounted) return;
      toast(context, tr(lang, 'الرسالة وصلت لـ ${r['sent']} عميل', 'Sent to ${r['sent']} client(s)'));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final roster = ref.watch(coachRosterProvider).value;
    final active = roster?.items.where((r) => r.status == 'active').toList() ?? const <RosterEntry>[];
    final count = _tag == null ? active.length : active.where((r) => r.tags.contains(_tag)).length;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'رسالة لكل العملاء', 'Message all clients'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'كل عميل هيستلمها في الشات بتاعه معاك، ويقدر يرد عليك لوحده.', 'Each client gets it in their own chat with you and can reply privately.'), style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [
          ChoiceChip(label: Text(tr(lang, 'كل العملاء النشطين', 'All active clients')), selected: _tag == null, onSelected: (_) => setState(() => _tag = null)),
          for (final t in roster?.tags ?? const <String>[]) ChoiceChip(label: Text('#$t'), selected: _tag == t, onSelected: (_) => setState(() => _tag = t)),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: _ctl,
          maxLines: 6,
          maxLength: 4000,
          decoration: InputDecoration(hintText: tr(lang, 'مثلاً: الجمعة الجيم قافل، اعملوا تمرين البيت اللي في البرنامج 💪', 'e.g. The gym is closed Friday, do the home workout in your plan 💪')),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _busy || count == 0 ? null : _send,
          icon: const Icon(Icons.send),
          label: Text(tr(lang, 'ابعت لـ $count عميل', 'Send to $count client(s)')),
        ),
      ]),
    );
  }
}

// -------------------------------------------------------------- income
/// A month's income: app sales after the fee, payments outside the app by
/// method, and every payment recorded.
class CoachIncomeScreen extends ConsumerStatefulWidget {
  const CoachIncomeScreen({super.key});
  @override
  ConsumerState<CoachIncomeScreen> createState() => _CoachIncomeScreenState();
}

class _CoachIncomeScreenState extends ConsumerState<CoachIncomeScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = monthKey(_month);
    final isCurrent = key == monthKey(DateTime.now());
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(lang, 'الدخل', 'Income')),
        actions: [
          IconButton(
            tooltip: tr(lang, 'المحفظة والسحب', 'Wallet and payouts'),
            icon: const Icon(Icons.account_balance_wallet_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletScreen(account: 'coach'))),
          ),
        ],
      ),
      body: AsyncView(
        ref.watch(coachIncomeProvider(key)),
        onRetry: () => ref.invalidate(coachIncomeProvider(key)),
        builder: (d) {
          final by = d['byMethod'] as Map<String, dynamic>;
          final payments = [for (final p in d['payments'] as List) p as Map<String, dynamic>];
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1))),
              Expanded(child: Text(key, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
              IconButton(icon: const Icon(Icons.chevron_left), onPressed: isCurrent ? null : () => setState(() => _month = DateTime(_month.year, _month.month + 1))),
            ]),
            Panel(
              border: GM.border,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(lang, 'إجمالي الشهر', 'Month total'), style: const TextStyle(color: GM.muted, fontSize: 13)),
                Text(egp(d['total'] as num, lang), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: GM.accent)),
              ]),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: Metric(tr(lang, 'من التطبيق (بعد العمولة)', 'In the app (after fee)'), egp(d['app'] as num, lang))),
              const SizedBox(width: 10),
              Expanded(child: Metric(tr(lang, 'برّه التطبيق', 'Outside the app'), egp(d['offApp'] as num, lang))),
            ]),
            SectionTitle(tr(lang, 'برّه التطبيق حسب طريقة الدفع', 'Outside the app by method')),
            for (final m in ['instapay', 'cash', 'wallet', 'bank_transfer', 'other'])
              if ((by[m] as num) > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [Expanded(child: Text(coachMethodName(m, lang))), Text(egp(by[m] as num, lang), style: const TextStyle(fontWeight: FontWeight.w700))]),
                ),
            if (payments.isEmpty) Text(tr(lang, 'مفيش دفعات متسجلة الشهر ده.', 'No payments recorded this month.'), style: const TextStyle(color: GM.muted)),
            if (payments.isNotEmpty) SectionTitle(tr(lang, 'الدفعات (${payments.length})', 'Payments (${payments.length})')),
            for (final p in payments) PaymentTile(p: p, showClient: true, onVoided: () => ref.invalidate(coachIncomeProvider(key))),
          ]);
        },
      ),
    );
  }
}
