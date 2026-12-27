import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

String egp(num v, String lang) => '${v % 1 == 0 ? v.toInt() : v.toStringAsFixed(2)} ${tr(lang, 'ج.م', 'EGP')}';

/// Opens the payment page outside the app. Tests override it.
final urlOpenerProvider = Provider<Future<bool> Function(Uri)>((ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication));

/// Starts checkout, opens the payment page, then waits for the result.
/// Returns the final order, or null if the user left before it finished.
Future<Order?> buy(BuildContext context, WidgetRef ref, {required String kind, required String itemId, String? code}) async {
  final lang = ref.read(langProvider);
  try {
    final o = Order(await ref.read(apiProvider).post('/checkout', {'kind': kind, if (itemId.isNotEmpty) 'itemId': itemId, 'idempotencyKey': newId(), 'code': ?code}) as Map<String, dynamic>);
    if (o.checkoutUrl == null) throw StateError(tr(lang, 'صفحة الدفع مش متاحة', 'No payment page'));
    await ref.read(urlOpenerProvider)(Uri.parse(o.checkoutUrl!));
    if (!context.mounted) return null;
    final done = await Navigator.of(context).push<Order>(MaterialPageRoute(builder: (_) => PaymentWaitScreen(order: o)));
    if (done?.status == 'paid') {
      ref.invalidate(myOrdersProvider);
      ref.invalidate(myCoachesProvider);
      ref.invalidate(myGymsProvider);
      ref.invalidate(notificationsProvider);
    }
    return done;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return null;
  }
}

/// Checks the order every few seconds and when the app comes back from the
/// browser, until it's paid, failed or expired.
class PaymentWaitScreen extends ConsumerStatefulWidget {
  const PaymentWaitScreen({super.key, required this.order, this.every = const Duration(seconds: 3)});
  final Order order;
  final Duration every;
  @override
  ConsumerState<PaymentWaitScreen> createState() => _PaymentWaitScreenState();
}

class _PaymentWaitScreenState extends ConsumerState<PaymentWaitScreen> with WidgetsBindingObserver {
  late Order _order = widget.order;
  Timer? _timer;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(widget.every, (_) => _check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (_checking || _order.isFinal) return;
    _checking = true;
    try {
      final o = Order(await ref.read(apiProvider).get('/me/orders/${_order.id}') as Map<String, dynamic>);
      if (!mounted) return;
      setState(() => _order = o);
      if (o.isFinal) _timer?.cancel();
    } catch (_) {
      // Offline for a moment: keep trying.
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final o = _order;
    final (IconData icon, Color color, String title, String body) = switch (o.status) {
      'paid' => (
          Icons.check_circle, Colors.green, tr(lang, 'تم الدفع', 'Payment received'),
          o.delivered ? tr(lang, 'اشتراكك اتفعّل.', 'Your subscription is active.') : tr(lang, 'الدفع وصل، وفريق الدعم هيكمّل التفعيل.', 'We got the payment; support will finish setting it up.'),
        ),
      'failed' => (Icons.error, theme.colorScheme.error, tr(lang, 'الدفع ما تمّش', "Payment didn't go through"), o.failureReason ?? ''),
      'expired' => (Icons.timer_off, theme.colorScheme.error, tr(lang, 'صفحة الدفع انتهت', 'The payment page expired'), tr(lang, 'ابدأ تاني لو لسه عايز تشترك.', 'Start again if you still want it.')),
      _ => (Icons.hourglass_top, theme.colorScheme.primary, tr(lang, 'مستنيين الدفع', 'Waiting for payment'),
          tr(lang, 'كمّل الدفع في الصفحة اللي اتفتحت، وارجع هنا. هنأكد لوحدنا.', "Finish paying on the page that opened, then come back. We'll confirm by ourselves.")),
    };
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الدفع', 'Payment'))),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        const SizedBox(height: 24),
        Icon(icon, size: 72, color: color),
        const SizedBox(height: 16),
        Text(title, textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(body, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        Card(child: ListTile(title: Text(o.title), trailing: Text(egp(o.amount, lang), style: theme.textTheme.titleMedium))),
        const SizedBox(height: 24),
        if (!o.isFinal) ...[
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          if (o.checkoutUrl != null)
            OutlinedButton(onPressed: () => ref.read(urlOpenerProvider)(Uri.parse(o.checkoutUrl!)), child: Text(tr(lang, 'افتح صفحة الدفع تاني', 'Open the payment page again'))),
          TextButton(onPressed: _check, child: Text(tr(lang, 'دفعت، اتأكد دلوقتي', "I've paid, check now"))),
        ] else
          FilledButton(onPressed: () => Navigator.of(context).pop(o), child: Text(tr(lang, 'تمام', 'Done'))),
      ]),
    );
  }
}

/// Packages on a coach's page, each with a Subscribe button.
class CoachPackagesSection extends ConsumerWidget {
  const CoachPackagesSection({super.key, required this.coachId});
  final String coachId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final v = ref.watch(coachPackagesProvider(coachId));
    final (items, enabled) = v.value ?? (const <CoachPackage>[], false);
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'الباقات', 'Packages')),
      for (final p in items) _PackageCard(p: p, enabled: enabled),
    ]);
  }
}

/// One package: price, details, an optional discount code, and Subscribe.
class _PackageCard extends ConsumerStatefulWidget {
  const _PackageCard({required this.p, required this.enabled});
  final CoachPackage p;
  final bool enabled;
  @override
  ConsumerState<_PackageCard> createState() => _PackageCardState();
}

class _PackageCardState extends ConsumerState<_PackageCard> {
  Map<String, dynamic>? _quote;

  Future<void> _enterCode() async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'كود الخصم', 'Discount code')),
        content: TextField(controller: ctl, autofocus: true, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(hintText: 'RAMADAN')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'طبّق', 'Apply'))),
        ],
      ),
    );
    ctl.dispose();
    if (code == null || code.length < 3) return;
    try {
      final q = await ref.read(apiProvider).get('/coaches/${widget.p.coachUserId}/packages/${widget.p.id}/quote', query: {'code': code}) as Map<String, dynamic>;
      if (mounted) setState(() => _quote = q);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final p = widget.p;
    final q = _quote;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(p.title(lang), style: Theme.of(context).textTheme.titleMedium)),
            if (q != null) ...[
              Text(egp(p.price, lang), style: const TextStyle(decoration: TextDecoration.lineThrough, color: GM.faint)),
              const SizedBox(width: 6),
              Text(egp(q['price'] as num, lang), style: Theme.of(context).textTheme.titleMedium?.copyWith(color: GM.accent)),
            ] else
              Text(egp(p.price, lang), style: Theme.of(context).textTheme.titleMedium),
          ]),
          Text(tr(lang, '${p.durationDays} يوم · ${p.mode == 'online' ? 'أونلاين' : 'في الجيم'}', '${p.durationDays} days · ${p.mode == 'online' ? 'online' : 'in the gym'}'),
              style: Theme.of(context).textTheme.bodySmall),
          if (p.description.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(p.description)),
          if (widget.enabled)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: q == null
                  ? TextButton.icon(onPressed: _enterCode, icon: const Icon(Icons.local_offer_outlined, size: 18), label: Text(tr(lang, 'عندك كود خصم؟', 'Have a code?')))
                  : InputChip(
                      label: Text(tr(lang, '${q['code']} · وفّرت ${egp(q['discount'] as num, lang)}', '${q['code']} · you save ${egp(q['discount'] as num, lang)}')),
                      onDeleted: () => setState(() => _quote = null),
                    ),
            ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: widget.enabled
                ? () async {
                    final o = await buy(context, ref, kind: 'coach_package', itemId: p.id, code: q?['code'] as String?);
                    if (o?.status == 'paid' && context.mounted) Navigator.of(context).pop();
                  }
                : null,
            child: Text(widget.enabled ? tr(lang, 'اشترك وادفع', 'Subscribe and pay') : tr(lang, 'الدفع أونلاين مش متاح لسه', 'Online payment not available yet')),
          ),
        ]),
      ),
    );
  }
}

/// Plans a member can buy or renew in the app.
class OnlinePlansSheet extends ConsumerWidget {
  const OnlinePlansSheet({super.key, required this.gymId, required this.gymName});
  final String gymId;
  final String gymName;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'اشترك أو جدّد أونلاين', 'Join or renew online'))),
      body: AsyncView(
        ref.watch(onlinePlansProvider(gymId)),
        onRetry: () => ref.invalidate(onlinePlansProvider(gymId)),
        builder: (data) {
          final (plans, enabled) = data;
          if (plans.isEmpty) {
            return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, '$gymName مش بيبيع اشتراكات أونلاين لسه. جدّد من الريسبشن.', "$gymName doesn't sell plans online yet. Renew at the front desk."), textAlign: TextAlign.center)));
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(tr(lang, 'لو عندك اشتراك شغال، الجديد هيبدأ بعده على طول.', 'If you have a running membership, the new one starts right after it.')),
            const SizedBox(height: 12),
            for (final p in plans)
              Card(
                child: ListTile(
                  title: Text(p.name(lang)),
                  subtitle: Text([
                    p.visitLimit == null ? tr(lang, '${p.durationDays} يوم', '${p.durationDays} days') : tr(lang, '${p.visitLimit} زيارة في ${p.durationDays} يوم', '${p.visitLimit} visits in ${p.durationDays} days'),
                    if (p.offerName != null) p.offerName!,
                  ].join(' · ')),
                  trailing: p.offerPrice == null
                      ? Text(egp(p.price, lang), style: Theme.of(context).textTheme.titleMedium)
                      : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(egp(p.price, lang), style: const TextStyle(decoration: TextDecoration.lineThrough, color: GM.faint, fontSize: 12)),
                          Text(egp(p.offerPrice!, lang), style: Theme.of(context).textTheme.titleMedium?.copyWith(color: GM.accent)),
                        ]),
                  onTap: enabled
                      ? () async {
                          final o = await buy(context, ref, kind: 'gym_plan', itemId: p.id);
                          if (o?.status == 'paid' && context.mounted) Navigator.of(context).pop();
                        }
                      : null,
                ),
              ),
            if (!enabled) Text(tr(lang, 'الدفع أونلاين مش متاح لسه.', 'Online payment is not available yet.')),
          ]);
        },
      ),
    );
  }
}

String orderStatusName(String s, String lang) => switch (s) {
      'paid' => tr(lang, 'مدفوع', 'Paid'),
      'pending' => tr(lang, 'مستني الدفع', 'Waiting'),
      'failed' => tr(lang, 'فشل', 'Failed'),
      'expired' => tr(lang, 'انتهى', 'Expired'),
      'refunded' => tr(lang, 'اترجع', 'Refunded'),
      _ => s,
    };

class MyOrdersScreen extends ConsumerWidget {
  const MyOrdersScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final df = DateFormat.yMMMd(lang);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'مدفوعاتي', 'My payments'))),
      body: AsyncView(
        ref.watch(myOrdersProvider),
        onRetry: () => ref.invalidate(myOrdersProvider),
        builder: (orders) => orders.isEmpty
            ? Center(child: Text(tr(lang, 'مفيش مدفوعات لسه', 'No payments yet')))
            : RefreshIndicator(
                onRefresh: () => ref.refresh(myOrdersProvider.future),
                child: ListView(children: [
                  for (final o in orders)
                    ListTile(
                      title: Text(o.title),
                      subtitle: Text('${df.format(o.createdAt)} · ${orderStatusName(o.status, lang)}'),
                      trailing: Text(egp(o.amount, lang)),
                    ),
                ]),
              ),
      ),
    );
  }
}

/// Earnings for a coach (`account` = 'coach') or a gym (its id).
class WalletScreen extends ConsumerWidget {
  const WalletScreen({super.key, required this.account});
  final String account;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final df = DateFormat.yMMMd(lang);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الأرباح', 'Earnings'))),
      body: AsyncView(
        ref.watch(walletProvider(account)),
        onRetry: () => ref.invalidate(walletProvider(account)),
        builder: (w) => RefreshIndicator(
          onRefresh: () => ref.refresh(walletProvider(account).future),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              StatTile(tr(lang, 'متاح للسحب', 'Available'), egp(w.available, lang)),
              const SizedBox(width: 12),
              StatTile(tr(lang, 'في الانتظار', 'On hold'), egp(w.pending, lang)),
            ]),
            const SizedBox(height: 8),
            Text(tr(lang, 'كل بيعة بتفضل ${w.holdDays} أيام قبل ما تقدر تسحبها (فترة الاسترجاع). عمولة المنصة متخصومة.',
                'Each sale is held ${w.holdDays} days (refund window) before you can withdraw it. The platform commission is already taken off.'),
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 16),
            if (w.openPayout != null)
              Card(child: ListTile(
                leading: const Icon(Icons.schedule),
                title: Text(tr(lang, 'طلب سحب قيد المراجعة', 'Withdrawal in review')),
                subtitle: Text('${egp(w.openPayout!['amount'] as num, lang)} · ${w.openPayout!['destination']}'),
              ))
            else
              FilledButton.icon(
                onPressed: w.available >= 100 ? () => _withdraw(context, ref, w.available) : null,
                icon: const Icon(Icons.account_balance),
                label: Text(w.available >= 100 ? tr(lang, 'اسحب الأرباح', 'Withdraw') : tr(lang, 'أقل سحب 100 ج.م', 'Minimum withdrawal is 100 EGP')),
              ),
            SectionTitle(tr(lang, 'الحركات', 'Activity')),
            if (w.entries.isEmpty) Text(tr(lang, 'مفيش حركات لسه', 'Nothing yet')),
            for (final e in w.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.title ?? _kindName(e.kind, lang)),
                subtitle: Text('${_kindName(e.kind, lang)} · ${df.format(e.createdAt)}'
                    '${e.kind == 'sale' && e.availableAt.isAfter(DateTime.now()) ? tr(lang, ' · متاح ${df.format(e.availableAt)}', ' · available ${df.format(e.availableAt)}') : ''}'),
                trailing: Text(egp(e.amount, lang), style: TextStyle(color: e.amount < 0 ? theme.colorScheme.error : null)),
              ),
          ]),
        ),
      ),
    );
  }

  String _kindName(String k, String lang) => switch (k) {
        'sale' => tr(lang, 'بيع', 'Sale'),
        'refund' => tr(lang, 'استرجاع', 'Refund'),
        'payout' => tr(lang, 'سحب', 'Withdrawal'),
        'payout_reversal' => tr(lang, 'سحب مرفوض رجع', 'Withdrawal returned'),
        _ => k,
      };

  Future<void> _withdraw(BuildContext context, WidgetRef ref, double max) async {
    final lang = ref.read(langProvider);
    final amount = TextEditingController(text: max.toStringAsFixed(max % 1 == 0 ? 0 : 2));
    final dest = TextEditingController();
    var method = 'instapay';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(tr(lang, 'سحب الأرباح', 'Withdraw')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'المبلغ', 'Amount'))),
            DropdownButtonFormField<String>(
              initialValue: method,
              items: [
                DropdownMenuItem(value: 'instapay', child: const Text('InstaPay')),
                DropdownMenuItem(value: 'mobile_wallet', child: Text(tr(lang, 'محفظة موبايل', 'Mobile wallet'))),
                DropdownMenuItem(value: 'bank_transfer', child: Text(tr(lang, 'تحويل بنكي', 'Bank transfer'))),
              ],
              onChanged: (v) => set(() => method = v!),
              decoration: InputDecoration(labelText: tr(lang, 'الطريقة', 'Method')),
            ),
            TextField(controller: dest, decoration: InputDecoration(labelText: tr(lang, 'العنوان أو رقم الحساب', 'Address or account number'))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'اطلب', 'Request'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      final path = account == 'coach' ? '/coach/payouts' : account == 'seller' ? '/seller/payouts' : '/gyms/$account/payouts';
      await ref.read(apiProvider).post(path, {'amount': double.parse(amount.text.trim()), 'method': method, 'destination': dest.text.trim()});
      ref.invalidate(walletProvider(account));
      if (context.mounted) toast(context, tr(lang, 'طلب السحب اتبعت للمراجعة', 'Withdrawal requested'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }
}

/// A coach's own packages: add, edit price, archive.
class MyPackagesScreen extends ConsumerWidget {
  const MyPackagesScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'باقاتي', 'My packages'))),
      floatingActionButton: FloatingActionButton(heroTag: null, onPressed: () => _edit(context, ref, null), child: const Icon(Icons.add)),
      body: AsyncView(
        ref.watch(myPackagesProvider),
        onRetry: () => ref.invalidate(myPackagesProvider),
        builder: (items) => items.isEmpty
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'اعمل باقة عشان العملاء يقدروا يشتركوا ويدفعوا من الأبلكيشن.', 'Add a package so clients can subscribe and pay in the app.'), textAlign: TextAlign.center)))
            : ListView(children: [
                for (final p in items)
                  ListTile(
                    title: Text(p.title(lang)),
                    subtitle: Text('${p.durationDays} ${tr(lang, 'يوم', 'days')} · ${p.status == 'active' ? tr(lang, 'ظاهرة', 'Visible') : tr(lang, 'متأرشفة', 'Archived')}'),
                    trailing: Text(egp(p.price, lang)),
                    onTap: () => _edit(context, ref, p),
                  ),
              ]),
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, CoachPackage? p) async {
    final lang = ref.read(langProvider);
    final en = TextEditingController(text: p?.titleEn), ar = TextEditingController(text: p?.titleAr), desc = TextEditingController(text: p?.description);
    final days = TextEditingController(text: '${p?.durationDays ?? 30}'), price = TextEditingController(text: p == null ? '' : p.price.toStringAsFixed(0));
    var active = p?.status != 'archived';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(p == null ? tr(lang, 'باقة جديدة', 'New package') : tr(lang, 'تعديل الباقة', 'Edit package')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Name (Arabic)'))),
              TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'Name (English)'))),
              TextField(controller: days, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'المدة بالأيام', 'Days'))),
              TextField(controller: price, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر (ج.م)', 'Price (EGP)'))),
              TextField(controller: desc, maxLines: 3, decoration: InputDecoration(labelText: tr(lang, 'إيه اللي فيها', "What's included"))),
              if (p != null) SwitchListTile(value: active, onChanged: (v) => set(() => active = v), title: Text(tr(lang, 'ظاهرة للعملاء', 'Visible to clients'))),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final body = {
      'titleEn': en.text.trim(), 'titleAr': ar.text.trim(), 'description': desc.text.trim(),
      'durationDays': int.tryParse(days.text.trim()) ?? 30, 'price': double.tryParse(price.text.trim()) ?? 0,
      if (p != null) 'status': active ? 'active' : 'archived',
    };
    try {
      if (p == null) {
        await ref.read(apiProvider).post('/coach/packages', body);
      } else {
        await ref.read(apiProvider).patch('/coach/packages/${p.id}', body);
      }
      ref.invalidate(myPackagesProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }
}
