import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../corporate/corporate.dart' show AdminCompanies;
import 'simulation.dart' show SimulationScreen;
import '../coach/coach_match.dart' show AdminFeaturedCoaches;
import '../gym/reward_flags.dart' show AdminRewardFlags;
import '../payments/payments.dart' show egp, urlOpenerProvider;
import '../state.dart';
import '../ui.dart';

/// Platform admin console: works on the phone and, on wide screens (the web
/// build), with a side rail. Every action goes through the same API as the app.

typedef _Json = Map<String, dynamic>;

final adminGetProvider = FutureProvider.family<_Json, String>((ref, path) async => await ref.watch(apiProvider).get(path) as _Json);

List<_Json> _items(_Json r) => [for (final i in r['items'] as List) i as _Json];
String _date(Object? v, String lang) => v == null ? '' : DateFormat.yMMMd(lang).add_Hm().format(DateTime.parse(v as String).toLocal());

class _Section {
  const _Section(this.icon, this.ar, this.en, this.build);
  final IconData icon;
  final String ar, en;
  final Widget Function() build;
}

final _sections = [
  _Section(Icons.dashboard_outlined, 'نظرة عامة', 'Overview', () => const _Overview()),
  _Section(Icons.flag_outlined, 'البلاغات', 'Reports', () => const _Reports()),
  _Section(Icons.store_mall_directory_outlined, 'الجيمات', 'Gyms', () => const _Gyms()),
  _Section(Icons.workspace_premium_outlined, 'اشتراكات الجيمات', 'Gym billing', () => const _Billing()),
  _Section(Icons.verified_outlined, 'الكوتشات', 'Coaches', () => const _Certifications()),
  _Section(Icons.campaign_outlined, 'إعلانات الكوتشات', 'Sponsored', () => const AdminFeaturedCoaches()),
  _Section(Icons.storefront_outlined, 'البايعين', 'Sellers', () => const _Sellers()),
  _Section(Icons.payments_outlined, 'التحويلات', 'Payouts', () => const _Payouts()),
  _Section(Icons.receipt_long_outlined, 'الطلبات', 'Orders', () => const _Orders()),
  _Section(Icons.confirmation_number_outlined, 'الباس', 'Pass', () => const _Pass()),
  _Section(Icons.apartment_outlined, 'الشركات', 'Companies', () => const AdminCompanies()),
  _Section(Icons.calculate_outlined, 'الحسابات', 'Simulation', () => const SimulationScreen()),
  _Section(Icons.gpp_maybe_outlined, 'تنبيهات النقاط', 'Reward alerts', () => const AdminRewardFlags()),
  _Section(Icons.people_outline, 'المستخدمين', 'Users', () => const _Users()),
  _Section(Icons.toggle_on_outlined, 'المميزات', 'Features', () => const _Flags()),
];

class AdminConsole extends ConsumerStatefulWidget {
  const AdminConsole({super.key});
  @override
  ConsumerState<AdminConsole> createState() => _AdminConsoleState();
}

class _AdminConsoleState extends ConsumerState<AdminConsole> {
  int _i = 0;
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final s = _sections[_i];
    final body = KeyedSubtree(key: ValueKey(_i), child: s.build());
    return Scaffold(
      appBar: AppBar(title: Text('${tr(lang, 'الإدارة', 'Admin')} · ${tr(lang, s.ar, s.en)}'), actions: [
        IconButton(tooltip: tr(lang, 'تحديث', 'Refresh'), icon: const Icon(Icons.refresh), onPressed: () => ref.invalidate(adminGetProvider)),
      ]),
      drawer: wide
          ? null
          : Drawer(
              child: SafeArea(
                child: ListView(children: [
                  for (var i = 0; i < _sections.length; i++)
                    ListTile(
                      leading: Icon(_sections[i].icon),
                      title: Text(tr(lang, _sections[i].ar, _sections[i].en)),
                      selected: i == _i,
                      onTap: () {
                        setState(() => _i = i);
                        Navigator.pop(context);
                      },
                    ),
                ]),
              ),
            ),
      body: wide
          ? Row(children: [
              // Scrolls when the sections don't fit the window's height.
              LayoutBuilder(
                builder: (context, c) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: c.maxHeight),
                    child: IntrinsicHeight(
                      child: NavigationRail(
                        selectedIndex: _i,
                        labelType: NavigationRailLabelType.all,
                        onDestinationSelected: (i) => setState(() => _i = i),
                        destinations: [for (final x in _sections) NavigationRailDestination(icon: Icon(x.icon), label: Text(tr(lang, x.ar, x.en)))],
                      ),
                    ),
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1100), child: body))),
            ])
          : body,
    );
  }
}

/// Runs an admin action, refreshes the lists and reports the result.
Future<bool> _act(BuildContext context, WidgetRef ref, Future<void> Function() f, String done) async {
  try {
    await f();
    ref.invalidate(adminGetProvider);
    if (context.mounted) toast(context, done);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

/// Asks for a short text (a reason, a reference). Null when cancelled.
Future<String?> _ask(BuildContext context, String title, String label, {String? initial}) async {
  final ctl = TextEditingController(text: initial);
  final r = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true, decoration: InputDecoration(labelText: label)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('✕')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('OK')),
      ],
    ),
  );
  return r == null || r.isEmpty ? null : r;
}

class _Overview extends ConsumerWidget {
  const _Overview();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final fin = ref.watch(adminGetProvider('/admin/finance/summary'));
    int n(String path) => (ref.watch(adminGetProvider(path)).value?['items'] as List?)?.length ?? 0;
    final queues = [
      (Icons.flag_outlined, tr(lang, 'بلاغات مفتوحة', 'Open reports'), n('/admin/reports')),
      (Icons.verified_outlined, tr(lang, 'شهادات مستنية', 'Certificates to review'), n('/admin/coach-certifications')),
      (Icons.storefront_outlined, tr(lang, 'بايعين مستنيين', 'Seller applications'), n('/admin/sellers')),
      (Icons.payments_outlined, tr(lang, 'طلبات سحب', 'Payout requests'), n('/admin/payouts')),
    ];
    return ListView(padding: const EdgeInsets.all(16), children: [
      SectionTitle(tr(lang, 'الشهر ده', 'This month')),
      AsyncView(
        fin,
        onRetry: () => ref.invalidate(adminGetProvider('/admin/finance/summary')),
        builder: (f) => Column(children: [
          Row(children: [
            StatTile(tr(lang, 'المبيعات', 'Sales'), egp(((f['salesMonth'] as num?) ?? 0).toDouble(), lang)),
            StatTile(tr(lang, 'العمولة', 'Commission'), egp(((f['commissionMonth'] as num?) ?? 0).toDouble(), lang)),
          ]),
          Row(children: [
            StatTile(tr(lang, 'مرتجعات', 'Refunds'), egp(((f['refundsMonth'] as num?) ?? 0).toDouble(), lang)),
            StatTile(tr(lang, 'مستحق للناس', 'Owed to payees'), egp(((f['owedToPayees'] as num?) ?? 0).toDouble(), lang)),
          ]),
        ]),
      ),
      SectionTitle(tr(lang, 'محتاج منك', 'Needs you')),
      for (final q in queues)
        Card(child: ListTile(leading: Icon(q.$1), title: Text(q.$2), trailing: Text('${q.$3}', style: Theme.of(context).textTheme.titleLarge))),
      SectionTitle(tr(lang, 'أرقام المنصة (آخر 30 يوم)', 'Platform numbers (last 30 days)')),
      AsyncView(
        ref.watch(adminGetProvider('/admin/metrics')),
        onRetry: () => ref.invalidate(adminGetProvider('/admin/metrics')),
        builder: (m) {
          int v(String a, String b) => (((m[a] as Map?)?[b] as num?) ?? 0).round();
          final days = [for (final d in (m['signupsByDay'] as List?) ?? const []) (((d as Map)['users'] as num?) ?? 0).toInt()];
          final peak = days.fold<int>(1, (a, b) => b > a ? b : a);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              StatTile(tr(lang, 'المستخدمين', 'Users'), '${v('users', 'total')}'),
              StatTile(tr(lang, 'جداد الأسبوع ده', 'New this week'), '${v('users', 'new7d')}'),
              StatTile(tr(lang, 'نشطين 7 أيام', 'Active 7 days'), '${v('users', 'active7d')}'),
            ]),
            Row(children: [
              StatTile(tr(lang, 'تمارين', 'Workouts'), '${v('activity30d', 'workouts')}'),
              StatTile(tr(lang, 'زيارات جيم', 'Gym visits'), '${v('activity30d', 'checkIns')}'),
              StatTile(tr(lang, 'وجبات متسجلة', 'Meals logged'), '${v('activity30d', 'foodLogs')}'),
            ]),
            Row(children: [
              StatTile(tr(lang, 'جيمات شغالة', 'Active gyms'), '${v('gyms', 'active')}'),
              StatTile(tr(lang, 'كوتشات منشورين', 'Published coaches'), '${v('coaches', 'published')}'),
              StatTile(tr(lang, 'عملاء كوتشات', 'Coach clients'), '${v('coaches', 'activeClients')}'),
            ]),
            Row(children: [
              StatTile(tr(lang, 'المبيعات', 'GMV'), egp(v('money30d', 'gmv').toDouble(), lang)),
              StatTile(tr(lang, 'العمولة', 'Commission'), egp(v('money30d', 'commission').toDouble(), lang)),
              StatTile(tr(lang, 'المتجر', 'Shop'), egp(v('money30d', 'shopSales').toDouble(), lang)),
            ]),
            const SizedBox(height: 8),
            Text(tr(lang, 'التسجيلات آخر 14 يوم', 'Sign-ups, last 14 days'), style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            SizedBox(
              height: 60,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final d in days)
                  Expanded(
                    child: Tooltip(
                      message: '$d',
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        height: 4 + 56 * d / peak,
                        decoration: BoxDecoration(color: Theme.of(context).colorScheme.primary, borderRadius: BorderRadius.circular(3)),
                      ),
                    ),
                  ),
              ]),
            ),
          ]);
        },
      ),
    ]);
  }
}

class _Reports extends ConsumerWidget {
  const _Reports();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/reports';
    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) {
        final items = _items(r);
        if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش بلاغات مفتوحة 🎉', 'No open reports 🎉')));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final x in items)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Chip(label: Text(x['targetType'] as String)),
                    const SizedBox(width: 8),
                    Chip(label: Text(x['reason'] as String)),
                    const Spacer(),
                    Text(tr(lang, '${x['reports']} بلاغ', '${x['reports']} reports')),
                  ]),
                  if ((x['targetStatus'] as String?) == 'hidden') Text(tr(lang, 'مستخبي تلقائياً', 'Auto-hidden'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(x['preview'] as String, style: Theme.of(context).textTheme.bodyLarge)),
                  if ((x['note'] as String).isNotEmpty) Text('“${x['note']}”'),
                  Text('${tr(lang, 'من', 'By')} ${x['reporterName']} · ${_date(x['createdAt'], lang)}', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    FilledButton.tonal(
                      onPressed: () => _act(context, ref, () => ref.read(apiProvider).post('/admin/reports/${x['id']}/resolve', {'action': 'remove'}), tr(lang, 'اتشال', 'Removed')),
                      child: Text(tr(lang, 'شيله', 'Remove')),
                    ),
                    if (x['targetType'] != 'user')
                      OutlinedButton(
                        onPressed: () => _act(context, ref, () => ref.read(apiProvider).post('/admin/reports/${x['id']}/resolve', {'action': 'restore'}), tr(lang, 'رجع', 'Restored')),
                        child: Text(tr(lang, 'رجّعه', 'Restore')),
                      ),
                    TextButton(
                      onPressed: () => _act(context, ref, () => ref.read(apiProvider).post('/admin/reports/${x['id']}/resolve', {'action': 'dismiss'}), tr(lang, 'اتقفل', 'Dismissed')),
                      child: Text(tr(lang, 'تجاهل', 'Dismiss')),
                    ),
                  ]),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

/// New gyms wait here until GymMate checks they're real; only verified gyms
/// show up for members nearby and sell plans online.
class _Gyms extends ConsumerWidget {
  const _Gyms();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/gyms?status=pending';
    Future<void> decide(_Json g, String status) async {
      final note = status == 'rejected' ? await _ask(context, tr(lang, 'سبب الرفض', 'Reason'), tr(lang, 'هيوصل لصاحب الجيم', 'Sent to the gym owner')) : null;
      if (status == 'rejected' && note == null) return;
      if (!context.mounted) return;
      await _act(
        context,
        ref,
        () => ref.read(apiProvider).post('/admin/gyms/${g['id']}/verification', {'status': status, 'note': ?note}),
        status == 'verified' ? tr(lang, 'الجيم اتوثّق', 'Gym verified') : tr(lang, 'الجيم اترفض', 'Gym rejected'),
      );
    }

    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) {
        final items = _items(r);
        if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش جيمات مستنية توثيق', 'No gyms waiting for verification')));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final g in items)
            Card(
              child: ListTile(
                title: Text('${g['name']} · ${g['city']}'),
                subtitle: Text([
                  '${g['ownerName']}${g['ownerContact'] != null ? ' · ${g['ownerContact']}' : ''}',
                  tr(lang, '${g['branches']} فرع · ${_date(g['createdAt'], lang)}', '${g['branches']} branches · ${_date(g['createdAt'], lang)}'),
                ].join('\n')),
                isThreeLine: true,
                trailing: Wrap(spacing: 4, children: [
                  IconButton(tooltip: tr(lang, 'وثّق', 'Verify'), icon: const Icon(Icons.check_circle_outline), onPressed: () => decide(g, 'verified')),
                  IconButton(tooltip: tr(lang, 'ارفض', 'Reject'), icon: const Icon(Icons.cancel_outlined), onPressed: () => decide(g, 'rejected')),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

class _Certifications extends ConsumerWidget {
  const _Certifications();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/coach-certifications';
    Future<void> review(_Json x, String decision) async {
      final note = decision == 'rejected' ? await _ask(context, tr(lang, 'سبب الرفض', 'Reason'), tr(lang, 'هيوصل للكوتش', 'Sent to the coach')) : null;
      if (decision == 'rejected' && note == null) return;
      if (!context.mounted) return;
      await _act(context, ref, () => ref.read(apiProvider).post('/admin/coach-certifications/${x['id']}/review', {'decision': decision, 'note': note}), tr(lang, 'اتراجع', 'Reviewed'));
    }

    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) {
        final items = _items(r);
        if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش شهادات مستنية', 'Nothing to review')));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final x in items)
            Card(
              child: ListTile(
                title: Text('${x['coachName']} · ${x['title']}'),
                subtitle: Text('${x['issuer']}${x['issuedOn'] != null ? ' · ${x['issuedOn']}' : ''}'),
                trailing: Wrap(spacing: 4, children: [
                  if (x['fileUrl'] != null)
                    IconButton(tooltip: tr(lang, 'افتح الملف', 'Open file'), icon: const Icon(Icons.open_in_new), onPressed: () => ref.read(urlOpenerProvider)(Uri.parse(x['fileUrl'] as String))),
                  IconButton(tooltip: tr(lang, 'وافق', 'Approve'), icon: const Icon(Icons.check_circle_outline), onPressed: () => review(x, 'approved')),
                  IconButton(tooltip: tr(lang, 'ارفض', 'Reject'), icon: const Icon(Icons.cancel_outlined), onPressed: () => review(x, 'rejected')),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

class _Sellers extends ConsumerStatefulWidget {
  const _Sellers();
  @override
  ConsumerState<_Sellers> createState() => _SellersState();
}

class _SellersState extends ConsumerState<_Sellers> {
  String _status = 'pending';
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final path = '/admin/sellers?status=$_status';
    Future<void> review(_Json x, String status) async {
      final note = status != 'approved' ? await _ask(context, tr(lang, 'السبب', 'Reason'), tr(lang, 'هيوصل للبايع', 'Sent to the seller')) : null;
      if (status != 'approved' && note == null) return;
      if (!mounted) return;
      await _act(this.context, ref, () => ref.read(apiProvider).post('/admin/sellers/${x['id']}/review', {'status': status, 'note': ?note}), tr(lang, 'اتحدث', 'Updated'));
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: SegmentedButton<String>(
          segments: [
            ButtonSegment(value: 'pending', label: Text(tr(lang, 'مستنيين', 'Pending'))),
            ButtonSegment(value: 'approved', label: Text(tr(lang, 'شغالين', 'Approved'))),
            ButtonSegment(value: 'suspended', label: Text(tr(lang, 'موقوفين', 'Suspended'))),
          ],
          selected: {_status},
          onSelectionChanged: (v) => setState(() => _status = v.first),
        ),
      ),
      Expanded(
        child: AsyncView(
          ref.watch(adminGetProvider(path)),
          onRetry: () => ref.invalidate(adminGetProvider(path)),
          builder: (r) {
            final items = _items(r);
            if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش حد هنا', 'Nobody here')));
            return ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final x in items)
                Card(
                  child: ListTile(
                    title: Text('${x['name']} · ${x['city']}'),
                    subtitle: Text('${x['phone']} · ${tr(lang, 'سجل تجاري', 'License')} ${x['licenseNo']} · ${tr(lang, 'توصيل', 'Delivery')} ${egp((x['shippingFee'] as num).toDouble(), lang)}'),
                    trailing: Wrap(spacing: 4, children: [
                      if (_status != 'approved') IconButton(tooltip: tr(lang, 'وافق', 'Approve'), icon: const Icon(Icons.check_circle_outline), onPressed: () => review(x, 'approved')),
                      if (_status == 'pending') IconButton(tooltip: tr(lang, 'ارفض', 'Reject'), icon: const Icon(Icons.cancel_outlined), onPressed: () => review(x, 'rejected')),
                      if (_status == 'approved') IconButton(tooltip: tr(lang, 'أوقف', 'Suspend'), icon: const Icon(Icons.block), onPressed: () => review(x, 'suspended')),
                    ]),
                  ),
                ),
            ]);
          },
        ),
      ),
    ]);
  }
}

class _Payouts extends ConsumerWidget {
  const _Payouts();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/payouts';
    Future<void> paid(_Json x) async {
      final refNo = await _ask(context, tr(lang, 'رقم التحويل', 'Transfer reference'), tr(lang, 'من InstaPay أو البنك', 'From InstaPay or the bank'));
      if (refNo == null || !context.mounted) return;
      await _act(context, ref, () => ref.read(apiProvider).post('/admin/payouts/${x['id']}/review', {'status': 'paid', 'reference': refNo}), tr(lang, 'اتسجل إنه اتحول', 'Marked as paid'));
    }

    Future<void> reject(_Json x) async {
      final note = await _ask(context, tr(lang, 'سبب الرفض', 'Reason'), tr(lang, 'هيوصل لصاحب الطلب', 'Sent to the requester'));
      if (note == null || !context.mounted) return;
      await _act(context, ref, () => ref.read(apiProvider).post('/admin/payouts/${x['id']}/review', {'status': 'rejected', 'note': note}), tr(lang, 'اترفض', 'Rejected'));
    }

    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) {
        final items = _items(r);
        if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش طلبات سحب', 'No payout requests')));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final x in items)
            Card(
              child: ListTile(
                title: Text('${x['accountName'] ?? x['accountType']} · ${egp((x['amount'] as num).toDouble(), lang)}'),
                subtitle: Text('${x['accountType']} · ${x['method']}: ${x['destination']}\n${_date(x['createdAt'], lang)}'),
                isThreeLine: true,
                trailing: Wrap(spacing: 4, children: [
                  IconButton(tooltip: tr(lang, 'اتحول', 'Mark paid'), icon: const Icon(Icons.check_circle_outline), onPressed: () => paid(x)),
                  IconButton(tooltip: tr(lang, 'ارفض', 'Reject'), icon: const Icon(Icons.cancel_outlined), onPressed: () => reject(x)),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

class _Orders extends ConsumerStatefulWidget {
  const _Orders();
  @override
  ConsumerState<_Orders> createState() => _OrdersState();
}

class _OrdersState extends ConsumerState<_Orders> {
  String _status = 'paid';
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final path = '/admin/orders?status=$_status&limit=100';
    Future<void> refund(_Json x) async {
      final reason = await _ask(context, tr(lang, 'استرداد ${egp((x['amount'] as num).toDouble(), lang)}', 'Refund ${egp((x['amount'] as num).toDouble(), lang)}'), tr(lang, 'السبب', 'Reason'));
      if (reason == null || !mounted) return;
      await _act(this.context, ref, () => ref.read(apiProvider).post('/admin/orders/${x['id']}/refund', {'reason': reason}), tr(lang, 'اترجع المبلغ', 'Refunded'));
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: SegmentedButton<String>(
          segments: [
            for (final s in ['paid', 'pending', 'failed', 'refunded']) ButtonSegment(value: s, label: Text(s)),
          ],
          selected: {_status},
          onSelectionChanged: (v) => setState(() => _status = v.first),
        ),
      ),
      Expanded(
        child: AsyncView(
          ref.watch(adminGetProvider(path)),
          onRetry: () => ref.invalidate(adminGetProvider(path)),
          builder: (r) {
            final items = _items(r);
            if (items.isEmpty) return Center(child: Text(tr(lang, 'مفيش طلبات', 'No orders')));
            return ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final x in items)
                Card(
                  child: ListTile(
                    title: Text('${x['title']} · ${egp((x['amount'] as num).toDouble(), lang)}'),
                    subtitle: Text('${x['kind']} · ${tr(lang, 'عمولة', 'commission')} ${egp((x['commissionAmount'] as num).toDouble(), lang)} · ${_date(x['createdAt'], lang)}'),
                    trailing: _status == 'paid' ? TextButton(onPressed: () => refund(x), child: Text(tr(lang, 'استرداد', 'Refund'))) : null,
                  ),
                ),
            ]);
          },
        ),
      ),
    ]);
  }
}

class _Users extends ConsumerStatefulWidget {
  const _Users();
  @override
  ConsumerState<_Users> createState() => _UsersState();
}

class _UsersState extends ConsumerState<_Users> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final path = _q.length >= 2 ? '/admin/users?q=${Uri.encodeQueryComponent(_q)}&limit=50' : '/admin/users?limit=50';
    Future<void> setStatus(_Json x, String status) async {
      final reason = await _ask(context, status == 'suspended' ? tr(lang, 'إيقاف ${x['displayName']}', 'Suspend ${x['displayName']}') : tr(lang, 'تفعيل ${x['displayName']}', 'Reactivate ${x['displayName']}'), tr(lang, 'السبب', 'Reason'));
      if (reason == null || !mounted) return;
      await _act(this.context, ref, () => ref.read(apiProvider).post('/admin/users/${x['id']}/status', {'status': status, 'reason': reason}), tr(lang, 'اتحدث', 'Updated'));
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'اسم أو إيميل أو موبايل', 'Name, email or phone'), border: const OutlineInputBorder()),
          onSubmitted: (v) => setState(() => _q = v.trim()),
        ),
      ),
      Expanded(
        child: AsyncView(
          ref.watch(adminGetProvider(path)),
          onRetry: () => ref.invalidate(adminGetProvider(path)),
          builder: (r) => ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            for (final x in _items(r))
              Card(
                child: ListTile(
                  title: Text(x['displayName'] as String),
                  subtitle: Text([x['email'], x['phone'], x['status']].whereType<String>().join(' · ')),
                  trailing: x['status'] == 'active'
                      ? TextButton(onPressed: () => setStatus(x, 'suspended'), child: Text(tr(lang, 'إيقاف', 'Suspend')))
                      : x['status'] == 'suspended'
                          ? TextButton(onPressed: () => setStatus(x, 'active'), child: Text(tr(lang, 'تفعيل', 'Reactivate')))
                          : null,
                ),
              ),
          ]),
        ),
      ),
    ]);
  }
}

class _Flags extends ConsumerWidget {
  const _Flags();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/feature-flags';
    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) => ListView(padding: const EdgeInsets.all(12), children: [
        Text(tr(lang, 'الميزة المقفولة بتختفي من التطبيق عند كل الناس. القواعد (بلد، جيم، نسبة) بتتعدل من الـ API.', 'A switched-off feature disappears for everyone. Rollout rules (country, gym, percentage) are edited through the API.'),
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        for (final f in _items(r))
          Card(
            child: SwitchListTile(
              title: Text(f['key'] as String),
              subtitle: Text('${f['description']}${(f['rules'] as List).isEmpty ? '' : ' · ${tr(lang, '${(f['rules'] as List).length} قاعدة', '${(f['rules'] as List).length} rules')}'}'),
              value: f['enabled'] as bool,
              onChanged: (v) => _act(
                context,
                ref,
                () => ref.read(apiProvider).put('/admin/feature-flags/${f['key']}', {
                  'description': f['description'],
                  'enabled': v,
                  'rules': [for (final rule in f['rules'] as List) Map<String, dynamic>.from(rule as Map)..remove('id')],
                }),
                v ? tr(lang, 'اتفتحت', 'Turned on') : tr(lang, 'اتقفلت', 'Turned off'),
              ),
            ),
          ),
      ]),
    );
  }
}

/// GymMate subscriptions for gyms: tiers by active members, who owes what, and recording payments.
class _Billing extends ConsumerWidget {
  const _Billing();

  static const _tiers = '/admin/billing/tiers', _gyms = '/admin/billing/gyms', _due = '/admin/billing/invoices?status=due';

  Future<void> _editTier(BuildContext context, WidgetRef ref, String lang, [_Json? t]) async {
    final en = TextEditingController(text: t?['nameEn'] as String? ?? ''), ar = TextEditingController(text: t?['nameAr'] as String? ?? '');
    final max = TextEditingController(text: t?['maxActiveMembers']?.toString() ?? ''), price = TextEditingController(text: t == null ? '' : '${t['monthlyPrice']}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t == null ? tr(lang, 'شريحة جديدة', 'New tier') : tr(lang, 'تعديل الشريحة', 'Edit tier')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic name'))),
            TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English name'))),
            TextField(controller: max, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أقصى عدد أعضاء نشطين (فاضي = مفتوح)', 'Most active members (empty = no limit)'))),
            TextField(controller: price, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر الشهري (ج.م)', 'Monthly price (EGP)'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    final body = {
      'nameEn': en.text.trim(), 'nameAr': ar.text.trim(),
      'maxActiveMembers': int.tryParse(max.text.trim()), 'monthlyPrice': double.tryParse(price.text.trim()) ?? 0,
    };
    for (final c in [en, ar, max, price]) {
      c.dispose();
    }
    if (ok != true || !context.mounted) return;
    final api = ref.read(apiProvider);
    await _act(context, ref, () => t == null ? api.post(_tiers, body) : api.patch('$_tiers/${t['id']}', body), tr(lang, 'الشريحة اتحفظت', 'Tier saved'));
  }

  Future<void> _pay(BuildContext context, WidgetRef ref, String lang, _Json inv) async {
    var method = 'instapay';
    final refCtl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(tr(lang, 'تسجيل دفع ${inv['gymName']}', 'Record payment: ${inv['gymName']}')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('${inv['month']} · ${egp(inv['amount'] as num, lang)}'),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: method,
              items: [
                for (final m in const [('instapay', 'InstaPay'), ('bank_transfer', 'تحويل بنكي'), ('wallet', 'محفظة'), ('cash', 'كاش'), ('card', 'كارت')])
                  DropdownMenuItem(value: m.$1, child: Text(m.$2)),
              ],
              onChanged: (v) => set(() => method = v ?? method),
            ),
            TextField(controller: refCtl, decoration: InputDecoration(labelText: tr(lang, 'رقم العملية (اختياري)', 'Reference (optional)'))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'اتدفعت', 'Paid'))),
          ],
        ),
      ),
    );
    final reference = refCtl.text.trim();
    refCtl.dispose();
    if (ok != true || !context.mounted) return;
    await _act(context, ref, () => ref.read(apiProvider).post('/admin/billing/invoices/${inv['id']}/pay', {'method': method, if (reference.isNotEmpty) 'reference': reference}),
        tr(lang, 'الدفع اتسجل وصاحب الجيم اتبلغ', 'Payment recorded; the owner was told'));
  }

  Future<void> _extend(BuildContext context, WidgetRef ref, String lang, _Json g) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.parse(g['trialEndsOn'] as String),
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !context.mounted) return;
    final d = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    await _act(context, ref, () => ref.read(apiProvider).patch('$_gyms/${g['gymId']}', {'trialEndsOn': d}), tr(lang, 'الفترة المجانية اتغيرت', 'Trial changed'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final tiers = ref.watch(adminGetProvider(_tiers)), gyms = ref.watch(adminGetProvider(_gyms)), due = ref.watch(adminGetProvider(_due));
    return ListView(padding: const EdgeInsets.all(12), children: [
      SectionTitle(
        tr(lang, 'الشرايح (حسب الأعضاء النشطين)', 'Tiers (by active members)'),
        trailing: IconButton(tooltip: tr(lang, 'شريحة جديدة', 'New tier'), icon: const Icon(Icons.add), onPressed: () => _editTier(context, ref, lang)),
      ),
      AsyncView(tiers, onRetry: () => ref.invalidate(adminGetProvider(_tiers)), builder: (r) {
        final items = _items(r);
        return Column(children: [
          if (items.where((t) => t['status'] == 'active').every((t) => (t['monthlyPrice'] as num) == 0))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(tr(lang, 'كل الشرايح ببلاش لحد ما تحط أسعارها، ومفيش فواتير هتطلع.', 'Every tier is free until you set prices, so no invoices go out.')),
            ),
          for (final t in items)
            Card(
              child: ListTile(
                enabled: t['status'] == 'active',
                title: Text('${t['nameAr']} · ${t['nameEn']}'),
                subtitle: Text(t['maxActiveMembers'] == null ? tr(lang, 'أي عدد', 'Any size') : tr(lang, 'لحد ${t['maxActiveMembers']} عضو', 'Up to ${t['maxActiveMembers']} members')),
                trailing: Text(egp(t['monthlyPrice'] as num, lang), style: const TextStyle(fontWeight: FontWeight.w700)),
                onTap: () => _editTier(context, ref, lang, t),
              ),
            ),
        ]);
      }),
      SectionTitle(
        tr(lang, 'فواتير مستحقة', 'Unpaid invoices'),
        trailing: TextButton(
          onPressed: () => _act(context, ref, () => ref.read(apiProvider).post('/admin/billing/run', <String, dynamic>{}), tr(lang, 'فواتير الشهر اتعملت', "This month's invoices are out")),
          child: Text(tr(lang, 'اعمل فواتير الشهر', "Issue this month's")),
        ),
      ),
      AsyncView(due, onRetry: () => ref.invalidate(adminGetProvider(_due)), builder: (r) {
        final items = _items(r);
        if (items.isEmpty) return Padding(padding: const EdgeInsets.all(8), child: Text(tr(lang, 'مفيش فواتير مستحقة', 'Nothing unpaid')));
        return Column(children: [
          for (final i in items)
            Card(
              child: ListTile(
                title: Text('${i['gymName']} · ${i['month']}'),
                subtitle: Text(tr(lang, '${i['activeMembers']} عضو · ${i['tierNameAr']} · آخر ميعاد ${i['dueOn']}${i['overdue'] == true ? ' (متأخرة)' : ''}',
                    "${i['activeMembers']} members · ${i['tierNameEn']} · due ${i['dueOn']}${i['overdue'] == true ? ' (overdue)' : ''}")),
                trailing: Text(egp(i['amount'] as num, lang), style: const TextStyle(fontWeight: FontWeight.w700)),
                onTap: () => _pay(context, ref, lang, i),
              ),
            ),
        ]);
      }),
      SectionTitle(tr(lang, 'الجيمات', 'Gyms')),
      AsyncView(gyms, onRetry: () => ref.invalidate(adminGetProvider(_gyms)), builder: (r) {
        final items = _items(r);
        return Column(children: [
          for (final g in items)
            Card(
              child: ListTile(
                title: Text('${g['name']} · ${g['city']}'),
                subtitle: Text([
                  tr(lang, '${g['activeMembers']} عضو نشط${g['tier'] != null ? ' · ${(g['tier'] as _Json)['nameAr']}' : ''}',
                      "${g['activeMembers']} active${g['tier'] != null ? ' · ${(g['tier'] as _Json)['nameEn']}' : ''}"),
                  tr(lang, 'المجاني لحد ${g['trialEndsOn']}${g['lastPaidMonth'] != null ? ' · آخر دفع ${g['lastPaidMonth']}' : ''}',
                      "Trial until ${g['trialEndsOn']}${g['lastPaidMonth'] != null ? ' · last paid ${g['lastPaidMonth']}' : ''}"),
                ].join('\n')),
                isThreeLine: true,
                trailing: (g['unpaid'] as num) > 0
                    ? Text(egp(g['unpaid'] as num, lang), style: TextStyle(fontWeight: FontWeight.w700, color: g['overdue'] == true ? Theme.of(context).colorScheme.error : null))
                    : null,
                onTap: () => _extend(context, ref, lang, g),
              ),
            ),
        ]);
      }),
    ]);
  }
}

/// GymMate Pass: plans GymMate sells and the gyms that take pass members.
class _Pass extends ConsumerWidget {
  const _Pass();

  Future<void> _newPlan(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final c = {for (final k in ['ar', 'en', 'credits', 'price', 'days']) k: TextEditingController(text: k == 'days' ? '30' : '')};
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr(lang, 'باقة جديدة', 'New plan')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: c['ar'], decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic name'))),
            TextField(controller: c['en'], decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English name'))),
            TextField(controller: c['credits'], keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الكريدت', 'Credits'))),
            TextField(controller: c['price'], keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر (جنيه)', 'Price (EGP)'))),
            TextField(controller: c['days'], keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'المدة (يوم)', 'Days'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('✕')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('OK')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _act(
      context,
      ref,
      () => ref.read(apiProvider).post('/admin/pass/plans', {
        'nameAr': c['ar']!.text.trim(), 'nameEn': c['en']!.text.trim(), 'credits': int.tryParse(c['credits']!.text.trim()) ?? 0,
        'price': double.tryParse(c['price']!.text.trim()) ?? 0, 'durationDays': int.tryParse(c['days']!.text.trim()) ?? 30,
      }),
      tr(lang, 'اتضافت', 'Added'),
    );
  }

  Future<void> _approve(BuildContext context, WidgetRef ref, _Json g) async {
    final lang = ref.read(langProvider);
    final credits = TextEditingController(text: '${g['creditsPerVisit'] ?? ''}');
    final payout = TextEditingController(text: '${g['payoutPerVisit'] ?? g['requestedPayout']}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr(lang, 'وافق على ${g['gymName']}', 'Approve ${g['gymName']}')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: credits, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'كريدت لكل زيارة', 'Credits per visit'))),
          TextField(controller: payout, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'ندفع للجيم عن الزيارة (جنيه)', 'We pay the gym per visit (EGP)'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('✕')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('OK')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _act(
      context,
      ref,
      () => ref.read(apiProvider).post('/admin/pass/partners/${g['gymId']}', {
        'status': 'active', 'creditsPerVisit': int.tryParse(credits.text.trim()) ?? 0, 'payoutPerVisit': double.tryParse(payout.text.trim()) ?? 0,
      }),
      tr(lang, 'اتوافق', 'Approved'),
    );
  }

  Future<void> _stop(BuildContext context, WidgetRef ref, _Json g, String status) async {
    final lang = ref.read(langProvider);
    final note = await _ask(context, tr(lang, 'السبب', 'Reason'), tr(lang, 'هيوصل للجيم', 'Sent to the gym'));
    if (note == null || !context.mounted) return;
    await _act(context, ref, () => ref.read(apiProvider).post('/admin/pass/partners/${g['gymId']}', {'status': status, 'note': note}), tr(lang, 'اتسجل', 'Saved'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    const path = '/admin/pass';
    return AsyncView(
      ref.watch(adminGetProvider(path)),
      onRetry: () => ref.invalidate(adminGetProvider(path)),
      builder: (r) {
        final s = r['stats'] as _Json;
        final plans = [for (final p in r['plans'] as List) p as _Json];
        final partners = [for (final p in r['partners'] as List) p as _Json];
        return ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [
            StatTile(tr(lang, 'مشتركين', 'Members'), '${s['activePasses']}'),
            StatTile(tr(lang, 'مبيعات 30 يوم', 'Sales, 30 days'), egp(s['sales30d'] as num, lang)),
          ]),
          Row(children: [
            StatTile(tr(lang, 'زيارات 30 يوم', 'Visits, 30 days'), '${s['visits30d']}'),
            StatTile(tr(lang, 'مدفوع للجيمات', 'Paid to gyms'), egp(s['payouts30d'] as num, lang)),
          ]),
          SectionTitle(tr(lang, 'الباقات', 'Plans')),
          for (final p in plans)
            Card(
              child: ListTile(
                title: Text('${p['nameAr']} · ${p['nameEn']}'),
                subtitle: Text(tr(lang, '${p['credits']} كريدت · ${p['durationDays']} يوم · ${egp(p['price'] as num, lang)}${p['status'] == 'archived' ? ' · متوقفة' : ''}',
                    '${p['credits']} credits · ${p['durationDays']} days · ${egp(p['price'] as num, lang)}${p['status'] == 'archived' ? ' · archived' : ''}')),
                trailing: p['status'] == 'active'
                    ? IconButton(
                        tooltip: tr(lang, 'وقّف البيع', 'Stop selling'),
                        icon: const Icon(Icons.archive_outlined),
                        onPressed: () => _act(context, ref, () => ref.read(apiProvider).post('/admin/pass/plans/${p['id']}/archive'), tr(lang, 'اتوقفت', 'Archived')),
                      )
                    : null,
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(onPressed: () => _newPlan(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'باقة جديدة', 'New plan'))),
          ),
          SectionTitle(tr(lang, 'الجيمات', 'Gyms')),
          if (partners.isEmpty) Text(tr(lang, 'مفيش طلبات لسه', 'No requests yet')),
          for (final g in partners)
            Card(
              child: ListTile(
                title: Text('${g['gymName']} · ${g['city']}'),
                subtitle: Text([
                  '${g['status']}',
                  if (g['creditsPerVisit'] != null) tr(lang, '${g['creditsPerVisit']} كريدت · ${egp(g['payoutPerVisit'] as num, lang)}', '${g['creditsPerVisit']} credits · ${egp(g['payoutPerVisit'] as num, lang)}'),
                  tr(lang, 'طالب ${egp(g['requestedPayout'] as num, lang)}', 'Asks ${egp(g['requestedPayout'] as num, lang)}'),
                  if ((g['note'] as String).isNotEmpty) g['note'] as String,
                ].join(' · ')),
                trailing: Wrap(spacing: 4, children: [
                  IconButton(tooltip: tr(lang, 'وافق', 'Approve'), icon: const Icon(Icons.check_circle_outline), onPressed: () => _approve(context, ref, g)),
                  if (g['status'] == 'active') IconButton(tooltip: tr(lang, 'وقّف', 'Pause'), icon: const Icon(Icons.pause_circle_outline), onPressed: () => _stop(context, ref, g, 'paused')),
                  if (g['status'] == 'pending') IconButton(tooltip: tr(lang, 'ارفض', 'Reject'), icon: const Icon(Icons.cancel_outlined), onPressed: () => _stop(context, ref, g, 'rejected')),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}
