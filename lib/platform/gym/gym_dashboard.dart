import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../challenges/challenges.dart';
import '../pass/pass.dart';
import '../api/models.dart';
import '../coach/coach_partners.dart';
import '../state.dart';
import '../ui.dart';
import '../theme.dart';
import 'billing.dart';
import 'classes.dart';
import 'equipment.dart';
import 'finance.dart';
import 'gym_admin.dart';
import 'rewards.dart';
import 'sales.dart';
import 'staff.dart';
import 'pickup.dart';
import 'pos.dart';
import 'offline.dart';
import '../api/api_client.dart';
import 'member_detail.dart';
import 'my_gym_screen.dart';
import '../payments/payments.dart';

String money(num v, String currency) => '${v % 1 == 0 ? v.toInt() : v.toStringAsFixed(2)} ${currency == 'EGP' ? 'ج.م' : currency}';

/// Which tools the dashboard shows: the owner's, the front desk's, or all (old entry from "Me").
enum GymMode { all, owner, sales }

const ownerRoles = {'gym_owner', 'gym_manager'};
const deskRoles = {'gym_owner', 'gym_manager', 'branch_manager', 'receptionist'};

/// Front desk and owner dashboard for one gym.
class GymDashboard extends ConsumerStatefulWidget {
  const GymDashboard({super.key, this.mode = GymMode.all, this.onAccount});
  final GymMode mode;

  /// Opens the account page when the dashboard is the app's home.
  final VoidCallback? onAccount;
  @override
  ConsumerState<GymDashboard> createState() => _GymDashboardState();
}

class _GymDashboardState extends ConsumerState<GymDashboard> {
  String? _gymId;
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    final account = widget.onAccount == null
        ? null
        : IconButton(tooltip: tr(lang, 'حسابي', 'Me'), icon: const Icon(Icons.account_circle_outlined), onPressed: widget.onAccount);
    return AsyncView(
      ref.watch(staffGymsProvider),
      builder: (all) {
        final allowed = switch (widget.mode) {
          GymMode.owner => me?.gymIdsWith(ownerRoles).toSet(),
          GymMode.sales => me?.gymIdsWith(deskRoles).toSet(),
          GymMode.all => null,
        };
        final gyms = allowed == null ? all : all.where((g) => allowed.contains(g.id)).toList();
        if (gyms.isEmpty) {
          return switch (widget.mode) {
            GymMode.owner => CreateGymScreen(leading: account),
            GymMode.sales => _NotStaff(account: account),
            GymMode.all => Scaffold(appBar: AppBar(), body: Center(child: Text(tr(lang, 'مش شغال في أي جيم', "You don't work at a gym")))),
          };
        }
        final gym = gyms.firstWhere((g) => g.id == _gymId, orElse: () => gyms.first);
        final sales = widget.mode == GymMode.sales;
        final owner = widget.mode == GymMode.owner;
        final scanIndex = sales ? 1 : 2;
        final pages = sales
            ? [
                _Desk(gym: gym, onScan: () => setState(() => _tab = 1), onMembers: () => setState(() => _tab = 2)),
                _Scan(gym: gym, active: _tab == scanIndex),
                _Members(gym: gym),
                _Plans(gym: gym),
              ]
            : [
                _Overview(gym: gym),
                _Members(gym: gym, manage: true),
                _Scan(gym: gym, active: _tab == scanIndex),
                _Plans(gym: gym),
                if (owner) StaffTab(gym: gym),
              ];
        final destinations = sales
            ? [
                NavigationDestination(icon: const Icon(Icons.point_of_sale_outlined), label: tr(lang, 'الديسك', 'Desk')),
                NavigationDestination(icon: const Icon(Icons.qr_code_scanner), label: tr(lang, 'مسح', 'Scan')),
                NavigationDestination(icon: const Icon(Icons.people_outline), label: tr(lang, 'الأعضاء', 'Members')),
                NavigationDestination(icon: const Icon(Icons.sell_outlined), label: tr(lang, 'الباقات', 'Plans')),
              ]
            : [
                NavigationDestination(icon: const Icon(Icons.dashboard_outlined), label: tr(lang, 'نظرة عامة', 'Overview')),
                NavigationDestination(icon: const Icon(Icons.people_outline), label: tr(lang, 'الأعضاء', 'Members')),
                NavigationDestination(icon: const Icon(Icons.qr_code_scanner), label: tr(lang, 'دخول', 'Check-in')),
                NavigationDestination(icon: const Icon(Icons.sell_outlined), label: tr(lang, 'الباقات', 'Plans')),
                if (owner) NavigationDestination(icon: const Icon(Icons.badge_outlined), label: tr(lang, 'الفريق', 'Team')),
              ];
        final tab = _tab.clamp(0, pages.length - 1);
        return Scaffold(
          appBar: AppBar(
            title: gyms.length == 1
                ? Text(gym.name)
                : DropdownButton<String>(
                    value: gym.id,
                    underline: const SizedBox.shrink(),
                    items: [for (final g in gyms) DropdownMenuItem(value: g.id, child: Text(g.name))],
                    onChanged: (v) => setState(() => _gymId = v),
                  ),
            actions: [
              if (owner)
                IconButton(
                  tooltip: tr(lang, 'صفحة الجيم', 'Gym page'),
                  icon: const Icon(Icons.storefront_outlined),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GymSettingsScreen(gym: gym))),
                ),
              ?account,
            ],
          ),
          body: Column(children: [
            if (owner && gym.verificationStatus != 'verified') _VerificationBanner(gym: gym, lang: lang),
            Expanded(child: IndexedStack(index: tab, children: pages)),
          ]),
          bottomNavigationBar: PillNavBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: destinations,
          ),
        );
      },
    );
  }
}

/// Sales staff the owner hasn't added yet.
class _NotStaff extends ConsumerWidget {
  const _NotStaff({this.account});
  final Widget? account;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    return Scaffold(
      appBar: AppBar(actions: [?account]),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        const Icon(Icons.badge_outlined, size: 56, color: GM.accent),
        const SizedBox(height: 16),
        Text(tr(lang, 'لسه مش متضاف لأي جيم', "You're not on a gym's team yet"), textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(tr(lang, 'اطلب من صاحب الجيم يضيفك من "الفريق" بالإيميل ده:', 'Ask the gym owner to add you under "Team" with this email:'),
            textAlign: TextAlign.center, style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 12),
        Panel(child: SelectableText(me?.email ?? '', textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: () {
            ref.invalidate(meProvider);
            ref.invalidate(staffGymsProvider);
          },
          icon: const Icon(Icons.refresh),
          label: Text(tr(lang, 'اتضفت؟ حدّث', 'Added? Refresh')),
        ),
      ]),
    );
  }
}

/// The front desk's home: scan, find a member, sell, and the latest entries.
class _Desk extends ConsumerWidget {
  const _Desk({required this.gym, required this.onScan, required this.onMembers});
  final GymInfo gym;
  final VoidCallback onScan, onMembers;

  String _result(String r, String lang) => switch (r) {
        'ok' => tr(lang, 'دخل', 'In'),
        'expired' => tr(lang, 'خلص', 'Expired'),
        'duplicate' => tr(lang, 'مكرر', 'Repeat'),
        'frozen' => tr(lang, 'متجمّد', 'Frozen'),
        'no_membership' => tr(lang, 'مفيش اشتراك', 'No membership'),
        _ => r,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final recent = ref.watch(gymCheckInsProvider(gym.id));
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(gymCheckInsProvider(gym.id)),
      child: ListView(padding: const EdgeInsets.all(16), children: [
        const OfflineQueueBanner(),
        MyShiftCard(gym: gym),
        Material(
          color: GM.accent,
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: onScan,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Row(children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(color: const Color(0x1F131313), borderRadius: BorderRadius.circular(16)),
                  child: const Icon(Icons.qr_code_scanner, color: GM.onAccent, size: 30),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr(lang, 'امسح كود العضو', 'Scan member code'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: GM.onAccent)),
                    Text(tr(lang, 'دخول، أو تجديد لو الاشتراك خلص', 'Entry, or renew if it ran out'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: GM.onAccent)),
                  ]),
                ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(side: const BorderSide(color: GM.accent, width: 1.5), minimumSize: const Size(0, 52)),
              onPressed: () async {
                final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => AddMemberScreen(gym: gym)));
                ref.invalidate(gymMembersProvider);
                if (id != null && context.mounted) {
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: id)));
                }
              },
              icon: const Icon(Icons.person_add_alt),
              label: Text(tr(lang, 'اشتراك جديد', 'New membership')),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
              onPressed: onMembers,
              icon: const Icon(Icons.autorenew),
              label: Text(tr(lang, 'تجديد', 'Renew')),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BalancesScreen(gym: gym))),
              icon: const Icon(Icons.request_quote_outlined),
              label: Text(tr(lang, 'المستحقات', 'Balances')),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CashCloseScreen(gym: gym))),
              icon: const Icon(Icons.point_of_sale),
              label: Text(tr(lang, 'تقفيل الخزنة', 'Close drawer')),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => LeadsScreen(gym: gym))),
              icon: Badge(
                isLabelVisible: (ref.watch(leadsProvider((gymId: gym.id, status: 'open', due: true))).value?['dueCount'] as int? ?? 0) > 0,
                label: Text('${ref.watch(leadsProvider((gymId: gym.id, status: 'open', due: true))).value?['dueCount'] ?? ''}'),
                child: const Icon(Icons.person_search_outlined),
              ),
              label: Text(tr(lang, 'المهتمين', 'Leads')),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RenewalsScreen(gym: gym))),
              icon: const Icon(Icons.phone_callback_outlined),
              label: Text(tr(lang, 'التجديدات', 'Renewals')),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassesScreen(gym: gym))),
              icon: const Icon(Icons.groups_outlined),
              label: Text(tr(lang, 'الحصص', 'Classes')),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtScreen(gym: gym))),
              icon: const Icon(Icons.fitness_center),
              label: Text(tr(lang, 'تدريب شخصي', 'Personal training')),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CashierScreen(gym: gym))),
          icon: const Icon(Icons.storefront_outlined),
          label: Text(tr(lang, 'الكاشير (كانتين ومكملات)', 'Cashier (canteen and supplements)')),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PickupScreen(gym: gym))),
          icon: Badge(
            isLabelVisible: (ref.watch(pickupSummaryProvider(gym.id)).value?['waiting'] as int? ?? 0) > 0,
            label: Text('${ref.watch(pickupSummaryProvider(gym.id)).value?['waiting'] ?? ''}'),
            child: const Icon(Icons.inventory_2_outlined),
          ),
          label: Text(tr(lang, 'طلبات الأعضاء من المتجر', 'Member shop parcels')),
        ),
        TextButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EquipmentScreen(gym: gym))),
          icon: const Icon(Icons.build_outlined, size: 18),
          label: Text(tr(lang, 'الأجهزة: بلّغ عن عطل', 'Equipment: report a fault')),
        ),
        Heading(tr(lang, 'آخر دخول', 'Latest entries')),
        AsyncView(
          recent,
          onRetry: () => ref.invalidate(gymCheckInsProvider(gym.id)),
          builder: (items) => items.isEmpty
              ? Text(tr(lang, 'مفيش دخول النهارده لسه', 'No entries yet today'), style: const TextStyle(color: GM.muted))
              : Column(children: [
                  for (final c in items.take(20))
                    Card(
                      child: ListTile(
                        leading: CircleAvatar(backgroundColor: GM.surfaceHigh, child: Text(((c['memberName'] as String?) ?? '?').characters.firstOrNull ?? '?')),
                        title: Text((c['memberName'] as String?) ?? tr(lang, 'زائر', 'Guest'), style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(TimeOfDay.fromDateTime(DateTime.parse(c['at'] as String).toLocal()).format(context)),
                        trailing: Pill(
                          _result(c['result'] as String, lang),
                          fg: c['result'] == 'ok' ? GM.good : GM.warn,
                          bg: c['result'] == 'ok' ? GM.goodBg : GM.warnBg,
                        ),
                        onTap: c['memberId'] == null
                            ? null
                            : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: c['memberId'] as String))),
                      ),
                    ),
                ]),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------- overview
class _Overview extends ConsumerWidget {
  const _Overview({required this.gym});
  final GymInfo gym;

  String _reason(String r, String lang) => switch (r) {
        'never_visited' => tr(lang, 'مجاش خالص', 'never came'),
        'no_visit_14_days' => tr(lang, 'غايب ١٤ يوم', 'away 14+ days'),
        'no_visit_7_days' => tr(lang, 'غايب أسبوع', 'away 7+ days'),
        'few_visits' => tr(lang, 'زيارات قليلة', 'few visits'),
        'ends_soon_not_renewed' => tr(lang, 'بيخلص ومجددش', 'ends soon, not renewed'),
        _ => r,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final scheme = Theme.of(context).colorScheme;
    final report = ref.watch(gymReportProvider(gym.id));
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(gymReportProvider(gym.id));
        await ref.read(gymReportProvider(gym.id).future);
      },
      child: AsyncView(
        report,
        onRetry: () => ref.invalidate(gymReportProvider(gym.id)),
        builder: (r) {
          final m = r['members'] as Map;
          final c = r['checkIns'] as Map;
          final rev = r['revenue'] as Map?;
          final peak = [for (final p in r['peakHours'] as List) p as Map];
          final atRisk = [for (final p in r['atRisk'] as List) p as Map];
          final maxPeak = peak.fold<num>(0, (a, p) => (p['visits'] as num) > a ? p['visits'] as num : a);
          final renewal = r['renewalRate'] as num?;
          final crowd = r['crowd'] as Map?;
          final byMonth = [for (final x in (rev?['byMonth'] as List? ?? const [])) x as Map];
          final maxMonth = byMonth.fold<num>(0, (a, x) => (x['amount'] as num) > a ? x['amount'] as num : a);
          return ListView(padding: const EdgeInsets.all(16), children: [
            BillingBanner(gym: gym),
            SetupCard(gym: gym),
            const OfflineQueueBanner(),
            MyShiftCard(gym: gym),
            if (rev != null)
              Panel(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(lang, 'إيرادات الشهر', 'Revenue this month'), style: const TextStyle(color: GM.muted, fontSize: 13)),
                  Text(money(rev['thisMonth'] as num, gym.currency), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
                  Text(tr(lang, 'النهارده ${money(rev['today'] as num, gym.currency)}', 'Today ${money(rev['today'] as num, gym.currency)}'), style: const TextStyle(color: GM.faint, fontSize: 12)),
                  if (byMonth.length > 1) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 96,
                      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        for (final (i, x) in byMonth.indexed)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                                Container(
                                  height: 70 * ((x['amount'] as num) / (maxMonth == 0 ? 1 : maxMonth)).toDouble() + 4,
                                  decoration: BoxDecoration(color: i == byMonth.length - 1 ? GM.accent : GM.surfaceHigh, borderRadius: BorderRadius.circular(6)),
                                ),
                                const SizedBox(height: 4),
                                Text((x['month'] as String).substring(5), style: const TextStyle(fontSize: 10, color: GM.faint)),
                              ]),
                            ),
                          ),
                      ]),
                    ),
                  ],
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FinanceScreen(gym: gym))),
                    icon: const Icon(Icons.insights_outlined),
                    label: Text(tr(lang, 'الحسابات: الربح والمصروفات والمستحقات', 'Finance: profit, expenses, balances')),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SalesScreen(gym: gym))),
                    icon: const Icon(Icons.campaign_outlined),
                    label: Text(tr(lang, 'المبيعات: المهتمين والتجديدات والرسائل', 'Sales: leads, renewals, messages')),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassesScreen(gym: gym))),
                        icon: const Icon(Icons.groups_outlined),
                        label: Text(tr(lang, 'الحصص', 'Classes')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PtScreen(gym: gym))),
                        icon: const Icon(Icons.fitness_center),
                        label: Text(tr(lang, 'تدريب شخصي', 'PT')),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TeamScreen(gym: gym))),
                        icon: const Icon(Icons.badge_outlined),
                        label: Text(tr(lang, 'الفريق والمرتبات', 'Team and payroll')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReportsScreen(gym: gym))),
                        icon: const Icon(Icons.query_stats),
                        label: Text(tr(lang, 'التقارير', 'Reports')),
                      ),
                    ),
                  ]),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClassesPtReportScreen(gym: gym))),
                      icon: const Icon(Icons.bar_chart, size: 18),
                      label: Text(tr(lang, 'تقرير الحصص والكوتشات', 'Classes and coaches report')),
                    ),
                  ),
                  Wrap(spacing: 4, children: [
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CashierScreen(gym: gym))),
                      icon: const Icon(Icons.storefront_outlined, size: 18),
                      label: Text(tr(lang, 'الكاشير والمخزون', 'Cashier and stock')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PickupSettingsScreen(gym: gym))),
                      icon: const Icon(Icons.inventory_2_outlined, size: 18),
                      label: Text(tr(lang, 'استلام طلبات المتجر', 'Shop pickup')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RewardsSettingsScreen(gym: gym))),
                      icon: const Icon(Icons.stars_outlined, size: 18),
                      label: Text(tr(lang, 'النقاط والإحالات', 'Points and referrals')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EquipmentScreen(gym: gym))),
                      icon: const Icon(Icons.fitness_center, size: 18),
                      label: Text(tr(lang, 'الأجهزة والصيانة', 'Equipment and service')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GymCoachPartnersScreen(gym: gym))),
                      icon: const Icon(Icons.handshake_outlined, size: 18),
                      label: Text(tr(lang, 'كوتشات أونلاين بنرشّحهم', 'Coaches we recommend')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BrandScreen(gym: gym))),
                      icon: const Icon(Icons.palette_outlined, size: 18),
                      label: Text(tr(lang, 'البراند والبوابات', 'Brand and doors')),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BillingScreen(gym: gym))),
                      icon: const Icon(Icons.workspace_premium_outlined, size: 18),
                      label: Text(tr(lang, 'اشتراك GymMate', 'GymMate subscription')),
                    ),
                  ]),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WalletScreen(account: gym.id))),
                      icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
                      label: Text(tr(lang, 'أرباح البيع أونلاين والسحب', 'Online sales and withdrawals')),
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OwnerChallengesScreen(basePath: '/gyms/${gym.id}/challenges', forGym: true))),
                      icon: const Icon(Icons.emoji_events_outlined, size: 18),
                      label: Text(tr(lang, 'تحديات الأعضاء ولوحة المتصدرين', 'Member challenges and leaderboard')),
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GymPassScreen(gymId: gym.id))),
                      icon: const Icon(Icons.confirmation_number_outlined, size: 18),
                      label: Text(tr(lang, 'GymMate Pass: زوار من جيمات تانية', 'GymMate Pass: visitors from other gyms')),
                    ),
                  ),
                ]),
              ),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.55,
              children: [
                Metric(tr(lang, 'أعضاء سارين', 'Active'), '${m['active']}', note: tr(lang, '${m['frozen']} متجمّدين', '${m['frozen']} frozen')),
                Metric(tr(lang, 'جداد الشهر ده', 'New this month'), '${m['newThisMonth']}', noteColor: GM.good, note: tr(lang, 'عضو جديد', 'new members')),
                Metric(tr(lang, 'نسبة التجديد', 'Renewal rate'), renewal == null ? '—' : '${(renewal * 100).round()}%', note: tr(lang, 'آخر 90 يوم', 'last 90 days')),
                Metric(
                  tr(lang, 'الزحمة دلوقتي', 'Inside now'),
                  tr(lang, '${crowd?['inside'] ?? 0} جوه', '${crowd?['inside'] ?? 0} inside'),
                  note: crowd?['capacity'] == null ? tr(lang, 'حدد السعة من صفحة الجيم', 'Set capacity in gym page') : tr(lang, 'من ${crowd?['capacity']}', 'of ${crowd?['capacity']}'),
                  noteColor: crowd?['level'] == 'busy' ? GM.warn : GM.faint,
                ),
                Metric(tr(lang, 'بيخلصوا خلال ٧ أيام', 'Ending in 7 days'), '${m['expiringIn7Days']}', noteColor: GM.warn, note: tr(lang, 'كلّمهم يجددوا', 'remind them')),
                Metric(tr(lang, 'دخول النهارده', 'Check-ins today'), '${c['today']}', note: tr(lang, '${c['last7Days']} آخر ٧ أيام', '${c['last7Days']} last 7 days')),
              ],
            ),
            SectionTitle(tr(lang, 'أوقات الزحمة (آخر ٣٠ يوم)', 'Busy hours (last 30 days)')),
            SizedBox(
              height: 160,
              child: peak.isEmpty
                  ? Center(child: Text(tr(lang, 'مفيش زيارات لسه', 'No visits yet')))
                  : BarChart(BarChartData(
                      maxY: maxPeak == 0 ? 1 : maxPeak * 1.15,
                      gridData: const FlGridData(show: false),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(
                        leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(showTitles: true, getTitlesWidget: (v, _) => Text('${v.toInt()}', style: const TextStyle(fontSize: 10))),
                        ),
                      ),
                      barGroups: [
                        for (final p in peak)
                          BarChartGroupData(x: p['hour'] as int, barRods: [BarChartRodData(toY: (p['visits'] as num).toDouble(), color: scheme.primary, width: 8)]),
                      ],
                    )),
            ),
            SectionTitle(tr(lang, 'أعضاء ممكن يمشوا', 'Members at risk')),
            if (atRisk.isEmpty) Text(tr(lang, 'مفيش حد في خطر دلوقتي 👍', 'Nobody at risk right now 👍')),
            for (final a in atRisk.take(15))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: Color.lerp(Colors.orange, Colors.red, ((a['score'] as num) - 40) / 60)!.withValues(alpha: 0.3),
                  child: Text('${a['score']}'),
                ),
                title: Text(a['fullName'] as String),
                subtitle: Text([for (final r in a['reasons'] as List) _reason(r as String, lang)].join(' · ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: a['memberId'] as String))),
              ),
          ]);
        },
      ),
    );
  }
}

// -------------------------------------------------------------- members
class _Members extends ConsumerStatefulWidget {
  const _Members({required this.gym, this.manage = false});
  final GymInfo gym;

  /// Owner and managers: Excel import and export.
  final bool manage;
  @override
  ConsumerState<_Members> createState() => _MembersState();
}

class _MembersState extends ConsumerState<_Members> {
  String _filter = 'all', _q = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = (gymId: widget.gym.id, filter: _filter, q: _q);
    final filters = {
      'all': tr(lang, 'الكل', 'All'),
      'active': tr(lang, 'سارين', 'Active'),
      'expiring': tr(lang, 'بيخلصوا', 'Ending soon'),
      'expired': tr(lang, 'منتهي', 'Expired'),
      'frozen': tr(lang, 'متجمّد', 'Frozen'),
      'pending': tr(lang, 'لسه مبدأش', 'Not started'),
    };
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () async {
          final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => AddMemberScreen(gym: widget.gym)));
          ref.invalidate(gymMembersProvider);
          ref.invalidate(gymReportProvider(widget.gym.id));
          if (id != null && context.mounted) {
            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: widget.gym, memberId: id)));
          }
        },
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr(lang, 'عضو جديد', 'New member')),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _search,
                decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'اسم، موبايل أو كود', 'Name, phone or code'), border: const OutlineInputBorder()),
                onSubmitted: (v) => setState(() => _q = v.trim()),
              ),
            ),
            if (widget.manage)
              PopupMenuButton<String>(
                icon: const Icon(Icons.table_view_outlined),
                tooltip: 'Excel',
                onSelected: (v) => v == 'import' ? importMembers(context, ref, widget.gym) : exportMembers(context, ref, widget.gym),
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'import', child: Text(tr(lang, 'استيراد أعضاء من Excel', 'Import members from Excel'))),
                  PopupMenuItem(value: 'export', child: Text(tr(lang, 'تصدير الأعضاء Excel', 'Export members to Excel'))),
                ],
              ),
          ]),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            for (final f in filters.entries)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(label: Text(f.value), selected: _filter == f.key, onSelected: (_) => setState(() => _filter = f.key)),
              ),
          ]),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(gymMembersProvider(key));
              await ref.read(gymMembersProvider(key).future);
            },
            child: AsyncView(
              ref.watch(gymMembersProvider(key)),
              onRetry: () => ref.invalidate(gymMembersProvider(key)),
              builder: (list) => list.isEmpty
                  ? ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش أعضاء هنا', 'No members here')))])
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final m = list[i];
                        final cur = m.current;
                        return ListTile(
                          leading: CircleAvatar(child: Text(m.fullName.characters.first)),
                          title: Row(children: [
                            Flexible(child: Text(m.fullName)),
                            if (m.linked) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.phone_android, size: 14)),
                          ]),
                          subtitle: Text(cur == null
                              ? tr(lang, 'مفيش اشتراك', 'No membership')
                              : '${cur.planName(lang)} · ${membershipStatusName(cur.status, lang)}${cur.status == 'active' ? ' · ${tr(lang, 'فاضل ${cur.daysLeft} يوم', '${cur.daysLeft}d left')}' : ''}${cur.due > 0 ? ' · ${tr(lang, 'عليه ${money(cur.due, widget.gym.currency)}', 'owes ${money(cur.due, widget.gym.currency)}')}' : ''}'),
                          trailing: cur == null ? null : Icon(Icons.circle, size: 12, color: membershipStatusColor(cur.status, Theme.of(context).colorScheme)),
                          onTap: () async {
                            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: widget.gym, memberId: m.id)));
                            ref.invalidate(gymMembersProvider(key));
                          },
                        );
                      },
                    ),
            ),
          ),
        ),
      ]),
    );
  }
}

class AddMemberScreen extends ConsumerStatefulWidget {
  const AddMemberScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<AddMemberScreen> createState() => _AddMemberScreenState();
}

class _AddMemberScreenState extends ConsumerState<AddMemberScreen> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _emergency = TextEditingController();
  final _nid = TextEditingController();
  final _referral = TextEditingController();
  String? _gender, _birth;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _emergency, _nid, _referral]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Saves the member, then (optionally) goes straight to selling a plan.
  Future<void> _save({required bool sell}) async {
    final lang = ref.read(langProvider);
    final phone = normalPhone(_phone.text), emergency = normalPhone(_emergency.text);
    final nid = _nid.text.trim();
    if (_name.text.trim().length < 2 || phone == 'bad' || emergency == 'bad' || (nid.isNotEmpty && !RegExp(r'^\d{14}$').hasMatch(nid))) {
      toast(context, tr(lang, 'اكتب الاسم ورقم موبايل صحيح (01xxxxxxxxx)، والرقم القومي ١٤ رقم', 'Enter a name and a valid mobile (01xxxxxxxxx); national ID is 14 digits'));
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/members', {
        'fullName': _name.text.trim(),
        'phone': phone,
        'emergencyPhone': ?emergency,
        if (nid.isNotEmpty) 'nationalId': nid,
        'gender': ?_gender,
        'birthDate': ?_birth,
        if (_referral.text.trim().isNotEmpty) 'referralCode': _referral.text.trim().toUpperCase(),
      }) as Map;
      final id = r['id'] as String;
      if (sell && mounted) {
        await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => SaleScreen(gym: widget.gym, memberId: id, memberName: _name.text.trim())));
      }
      if (mounted) Navigator.of(context).pop(id);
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
      appBar: AppBar(title: Text(tr(lang, 'عضو جديد', 'New member'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        MemberFields(
          lang: lang,
          name: _name,
          phone: _phone,
          emergency: _emergency,
          nationalId: _nid,
          gender: _gender,
          birthDate: _birth,
          onGender: (v) => setState(() => _gender = v),
          onBirthDate: (v) => setState(() => _birth = v),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _referral,
          textCapitalization: TextCapitalization.characters,
          maxLength: 6,
          decoration: InputDecoration(
            labelText: tr(lang, 'كود الصاحب اللي جابه (اختياري)', "Friend's referral code (optional)"),
            helperText: tr(lang, 'الاتنين ياخدوا نقاط أول ما يدفع', 'Both get points once they pay'),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          onPressed: _busy ? null : () => _save(sell: true),
          icon: const Icon(Icons.sell_outlined),
          label: Text(tr(lang, 'حفظ وبيع باقة', 'Save and sell a plan')),
        ),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: _busy ? null : () => _save(sell: false), child: Text(tr(lang, 'حفظ من غير باقة', 'Save without a plan'))),
      ]),
    );
  }
}

// ------------------------------------------------------------- check-in
class _Scan extends ConsumerStatefulWidget {
  const _Scan({required this.gym, required this.active});
  final GymInfo gym;
  final bool active;
  @override
  ConsumerState<_Scan> createState() => _ScanState();
}

class _ScanState extends ConsumerState<_Scan> {
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates, autoStart: false);
  String? _branchId;
  bool _busy = false;
  CheckInResult? _result;
  String? _lastRaw;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void didUpdateWidget(_Scan old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active && _result == null) _controller.start();
    if (!widget.active && old.active) _controller.stop();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit(String code) async {
    if (_branchId == null || _busy) return;
    setState(() => _busy = true);
    try {
      final r = CheckInResult(await ref.read(apiProvider).post('/gyms/${widget.gym.id}/check-ins', {
        'branchId': _branchId,
        'code': code,
        'device': {'platform': 'staff_app'},
      }) as Map<String, dynamic>);
      r.ok ? HapticFeedback.heavyImpact() : HapticFeedback.vibrate();
      await _controller.stop();
      if (mounted) setState(() => _result = r);
      ref.invalidate(gymReportProvider(widget.gym.id));
    } on ApiException catch (e) {
      if (e.isNetwork) {
        // No internet: keep the scan with its time and send it later.
        await ref.read(deskQueueProvider.notifier).add(gymId: widget.gym.id, branchId: _branchId!, code: code);
        HapticFeedback.mediumImpact();
        if (mounted) {
          final lang = ref.read(langProvider);
          toast(context, tr(lang, 'مفيش نت: الدخول اتسجل على الموبايل وهيترفع لما النت يرجع', 'Offline: the check-in is saved on this phone and sends when you’re back online'));
        }
      } else if (mounted) {
        showError(context, ref, e);
      }
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onDetect(BarcodeCapture capture) {
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    if (raw == _lastRaw && DateTime.now().difference(_lastAt).inSeconds < 5) return;
    _lastRaw = raw;
    _lastAt = DateTime.now();
    _submit(raw);
  }

  Future<void> _typeCode() async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'كود العضو', 'Member code')),
        content: TextField(controller: ctl, textCapitalization: TextCapitalization.characters, maxLength: 8, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'دخول', 'Check in'))),
        ],
      ),
    );
    ctl.dispose();
    if (code != null && code.isNotEmpty) await _submit(code);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(branchesProvider(widget.gym.id)),
      builder: (branches) {
        _branchId ??= branches.firstOrNull?.id;
        if (_result != null) {
          return CheckInResultView(
            result: _result!,
            onDone: () {
              setState(() => _result = null);
              if (widget.active) _controller.start();
            },
          );
        }
        return Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _branchId,
                  decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch'), border: const OutlineInputBorder()),
                  items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                  onChanged: (v) => setState(() => _branchId = v),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(onPressed: _typeCode, icon: const Icon(Icons.keyboard), label: Text(tr(lang, 'اكتب كود', 'Type code'))),
            ]),
          ),
          Expanded(
            child: Stack(children: [
              MobileScanner(controller: _controller, onDetect: _onDetect),
              if (_busy) const Center(child: CircularProgressIndicator()),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr(lang, 'وجّه الكاميرا على كود العضو', "Point the camera at the member's code"), style: const TextStyle(color: Colors.white)),
                ),
              ),
            ]),
          ),
        ]);
      },
    );
  }
}

// ---------------------------------------------------------------- plans
class _Plans extends ConsumerWidget {
  const _Plans({required this.gym});
  final GymInfo gym;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ar = TextEditingController(), en = TextEditingController(), days = TextEditingController(text: '30'), price = TextEditingController(),
        freeze = TextEditingController(text: '0'), visits = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'باقة جديدة', 'New plan')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic name'))),
            TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English name'))),
            TextField(controller: days, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'المدة (أيام)', 'Duration (days)'))),
            TextField(controller: price, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر', 'Price'))),
            TextField(controller: freeze, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أيام التجميد المسموحة', 'Freeze days allowed'))),
            TextField(controller: visits, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الزيارات (اختياري)', 'Visit limit (optional)'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiProvider).post('/gyms/${gym.id}/plans', {
          'nameAr': ar.text.trim(),
          'nameEn': en.text.trim().isEmpty ? ar.text.trim() : en.text.trim(),
          'durationDays': int.tryParse(days.text) ?? 30,
          'price': double.tryParse(price.text) ?? 0,
          'maxFreezeDays': int.tryParse(freeze.text) ?? 0,
          'visitLimit': int.tryParse(visits.text),
        });
        ref.invalidate(plansProvider(gym.id));
      } catch (e) {
        if (context.mounted) showError(context, ref, e);
      }
    }
    for (final c in [ar, en, days, price, freeze, visits]) {
      c.dispose();
    }
  }

  Future<void> _toggleOnline(BuildContext context, WidgetRef ref, Plan p) async {
    final lang = ref.read(langProvider);
    final on = await showDialog<bool>(
      context: context,
      builder: (c) => SimpleDialog(title: Text(p.name(lang)), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'اعرضها للأعضاء يشتروها من الأبلكيشن', 'Let members buy it in the app'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'من الريسبشن بس', 'Front desk only'))),
      ]),
    );
    if (on == null || on == p.sellOnline) return;
    try {
      await ref.read(apiProvider).patch('/gyms/${gym.id}/plans/${p.id}', {'sellOnline': on});
      ref.invalidate(plansProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton(heroTag: null, onPressed: () => _add(context, ref), child: const Icon(Icons.add)),
      body: AsyncView(
        ref.watch(plansProvider(gym.id)),
        builder: (plans) => ListView(padding: const EdgeInsets.all(16), children: [
          if (plans.isEmpty) Text(tr(lang, 'اعمل أول باقة', 'Create your first plan')),
          for (final p in plans)
            Card(
              child: ListTile(
                title: Text(p.name(lang)),
                subtitle: Text([
                  tr(lang, '${p.durationDays} يوم', '${p.durationDays} days'),
                  if (p.maxFreezeDays > 0) tr(lang, 'تجميد ${p.maxFreezeDays} يوم', '${p.maxFreezeDays} freeze days'),
                  if (p.visitLimit != null) tr(lang, '${p.visitLimit} زيارة', '${p.visitLimit} visits'),
                  if (p.sellOnline) tr(lang, 'بتتباع أونلاين', 'Sold online'),
                ].join(' · ')),
                trailing: Text(money(p.price, gym.currency), style: Theme.of(context).textTheme.titleMedium),
                onTap: () => _toggleOnline(context, ref, p),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Tells a new gym's owner that GymMate is checking the gym, and what that holds back.
class _VerificationBanner extends StatelessWidget {
  const _VerificationBanner({required this.gym, required this.lang});
  final GymInfo gym;
  final String lang;
  @override
  Widget build(BuildContext context) {
    final rejected = gym.verificationStatus == 'rejected';
    return Container(
      width: double.infinity,
      color: rejected ? const Color(0xFF3A1A1A) : GM.warnBg,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(rejected ? Icons.error_outline : Icons.hourglass_top, color: rejected ? Colors.redAccent : GM.warn, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            rejected
                ? tr(lang, 'مقدرناش نوثّق الجيم: ${gym.verificationNote ?? ''}\nكلمنا على الدعم بعد ما تظبطها.', "We couldn't verify this gym: ${gym.verificationNote ?? ''}\nContact support once it's fixed.")
                : tr(lang, 'بنراجع الجيم بتاعك. تقدر تشتغل عادي، والجيم هيظهر للأعضاء ويبيع أونلاين بعد التوثيق.',
                    'We are reviewing your gym. You can work as usual; members will find it and buy online once it is verified.'),
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
        ),
      ]),
    );
  }
}
