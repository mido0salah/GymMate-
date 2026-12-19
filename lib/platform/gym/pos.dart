import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'classes.dart';
import 'finance.dart';
import 'gym_dashboard.dart';

// The desk cashier (canteen, supplements, lockers) with stock; the gym's
// brand in the member app; and door devices.

String _today() => DateFormat('yyyy-MM-dd').format(DateTime.now());

final posProductsProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, bool all})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/products', query: {if (k.all) 'all': true}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final posSalesProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String date})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/sales', query: {'date': k.date}) as Map<String, dynamic>;
});
final brandProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/brand') as Map<String, dynamic>;
});
final devicesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/devices') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

String productCategoryName(String c, String lang) => switch (c) {
      'drinks' => tr(lang, 'مشروبات', 'Drinks'),
      'snacks' => tr(lang, 'سناكس', 'Snacks'),
      'supplements' => tr(lang, 'مكملات', 'Supplements'),
      'gear' => tr(lang, 'أدوات', 'Gear'),
      'services' => tr(lang, 'خدمات', 'Services'),
      _ => tr(lang, 'أخرى', 'Other'),
    };
const _categories = ['drinks', 'snacks', 'supplements', 'gear', 'services', 'other'];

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

// ================================================================ cashier
class CashierScreen extends ConsumerStatefulWidget {
  const CashierScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<CashierScreen> createState() => _CashierScreenState();
}

class _CashierScreenState extends ConsumerState<CashierScreen> {
  final _cart = <String, int>{};
  GymMember? _member;
  String _method = 'cash';
  bool _busy = false;

  Future<void> _sell(List<Map<String, dynamic>> products) async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/sales', {
        'memberId': _member?.id,
        'method': _method,
        'items': [for (final e in _cart.entries) {'productId': e.key, 'qty': e.value}],
      }) as Map;
      ref.invalidate(posProductsProvider);
      ref.invalidate(posSalesProvider);
      if (!mounted) return;
      setState(() {
        _cart.clear();
        _member = null;
      });
      final low = (r['lowStock'] as List).cast<Map>();
      toast(context, [
        tr(lang, 'اتباع ${money(r['total'] as num, widget.gym.currency)}', 'Sold ${money(r['total'] as num, widget.gym.currency)}'),
        if (low.isNotEmpty) tr(lang, 'قرب يخلص: ${low.map((x) => '${x['name']} (${x['stock']})').join('، ')}', 'Running low: ${low.map((x) => '${x['name']} (${x['stock']})').join(', ')}'),
      ].join(' · '));
      if (r['paymentId'] != null && r['memberId'] != null) await shareReceipt(context, ref, widget.gym, r['paymentId'] as String);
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
    final key = (gymId: widget.gym.id, all: false);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الكاشير', 'Cashier')), actions: [
        IconButton(
          tooltip: tr(lang, 'مبيعات النهارده', "Today's sales"),
          icon: const Icon(Icons.receipt_long_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SalesDayScreen(gym: widget.gym))),
        ),
        IconButton(
          tooltip: tr(lang, 'الأصناف والمخزون', 'Items and stock'),
          icon: const Icon(Icons.inventory_2_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductsScreen(gym: widget.gym))),
        ),
      ]),
      body: AsyncView(
        ref.watch(posProductsProvider(key)),
        onRetry: () => ref.invalidate(posProductsProvider(key)),
        builder: (products) {
          final byId = {for (final p in products) p['id'] as String: p};
          final total = _cart.entries.fold<num>(0, (s, e) => s + ((byId[e.key]?['price'] as num?) ?? 0) * e.value);
          if (products.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(tr(lang, 'ضيف الأصناف اللي بتبيعها (مية، بروتين بار، لوكر…) عشان تبيع من هنا.', 'Add what you sell (water, protein bars, lockers…) to sell from here.'), textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductsScreen(gym: widget.gym))),
                    child: Text(tr(lang, 'ضيف أصناف', 'Add items')),
                  ),
                ]),
              ),
            );
          }
          return Column(children: [
            Expanded(
              child: GridView.extent(
                maxCrossAxisExtent: 180,
                childAspectRatio: 1.25,
                padding: const EdgeInsets.all(12),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: [
                  for (final p in products)
                    () {
                      final inCart = _cart[p['id']] ?? 0;
                      final stock = p['stock'] as int?;
                      final out = stock != null && stock - inCart <= 0;
                      return Material(
                        color: inCart > 0 ? GM.accent.withValues(alpha: 0.18) : GM.surface,
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: out ? null : () => setState(() => _cart[p['id'] as String] = inCart + 1),
                          onLongPress: inCart == 0 ? null : () => setState(() => inCart == 1 ? _cart.remove(p['id']) : _cart[p['id'] as String] = inCart - 1),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(p['name'] as String, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800, color: out ? GM.faint : null)),
                              const Spacer(),
                              Text(money(p['price'] as num, cur), style: const TextStyle(fontWeight: FontWeight.w700)),
                              Row(children: [
                                Expanded(
                                  child: Text(stock == null ? '' : tr(lang, 'متاح ${stock - inCart}', '${stock - inCart} left'),
                                      style: TextStyle(fontSize: 11, color: p['low'] == true ? GM.warn : GM.faint)),
                                ),
                                if (inCart > 0) CircleAvatar(radius: 12, backgroundColor: GM.accent, child: Text('$inCart', style: const TextStyle(fontSize: 12, color: GM.onAccent))),
                              ]),
                            ]),
                          ),
                        ),
                      );
                    }(),
                ],
              ),
            ),
            if (_cart.isNotEmpty)
              Material(
                color: GM.surface,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Wrap(spacing: 6, runSpacing: 4, children: [
                        for (final e in _cart.entries)
                          InputChip(label: Text('${byId[e.key]?['name']} × ${e.value}'), onDeleted: () => setState(() => _cart.remove(e.key))),
                      ]),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          icon: const Icon(Icons.person_outline, size: 18),
                          label: Text(_member?.fullName ?? tr(lang, 'لعضو؟ (اختياري)', 'For a member? (optional)')),
                          onPressed: () async {
                            final m = await pickMember(context, ref, widget.gym);
                            if (m != null) setState(() => _member = m);
                          },
                        ),
                      ),
                      Row(children: [
                        Expanded(child: SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [for (final m in ['cash', 'card', 'wallet']) ButtonSegment(value: m, label: Text(methodName(m, lang)))],
                          selected: {_method},
                          onSelectionChanged: (s) => setState(() => _method = s.first),
                        )),
                      ]),
                      const SizedBox(height: 6),
                      FilledButton(
                        onPressed: _busy ? null : () => _sell(products),
                        child: Text(tr(lang, 'بيع ${money(total, cur)}', 'Sell ${money(total, cur)}')),
                      ),
                    ]),
                  ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

class SalesDayScreen extends ConsumerStatefulWidget {
  const SalesDayScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<SalesDayScreen> createState() => _SalesDayScreenState();
}

class _SalesDayScreenState extends ConsumerState<SalesDayScreen> {
  late String _date = _today();

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cur = widget.gym.currency;
    final key = (gymId: widget.gym.id, date: _date);
    final days = [for (var i = 0; i < 7; i++) DateFormat('yyyy-MM-dd').format(DateTime.now().subtract(Duration(days: i)))];
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'مبيعات الكاشير', 'Cashier sales'))),
      body: Column(children: [
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), children: [
            for (final d in days)
              Padding(padding: const EdgeInsetsDirectional.only(end: 6), child: ChoiceChip(label: Text(dayLabel(d, lang)), selected: d == _date, onSelected: (_) => setState(() => _date = d))),
          ]),
        ),
        Expanded(
          child: AsyncView(
            ref.watch(posSalesProvider(key)),
            onRetry: () => ref.invalidate(posSalesProvider(key)),
            builder: (r) => ListView(padding: const EdgeInsets.all(12), children: [
              Row(children: [
                StatTile(tr(lang, 'المبيعات', 'Sales'), money(r['total'] as num, cur)),
                StatTile(tr(lang, 'المكسب', 'Profit'), money(r['profit'] as num, cur)),
                StatTile(tr(lang, 'عمليات', 'Count'), '${r['count']}'),
              ]),
              if ((r['top'] as List).isNotEmpty) ...[
                SectionTitle(tr(lang, 'الأكتر بيعاً', 'Best sellers')),
                for (final t in (r['top'] as List).cast<Map>())
                  ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text('${t['name']} × ${t['qty']}'), trailing: Text(money(t['amount'] as num, cur))),
              ],
              SectionTitle(tr(lang, 'العمليات', 'Sales')),
              for (final s in (r['items'] as List).cast<Map>())
                Card(
                  child: ListTile(
                    title: Text((s['items'] as List).cast<Map>().map((i) => '${i['name']} × ${i['qty']}').join('، '),
                        style: TextStyle(decoration: s['voided'] == true ? TextDecoration.lineThrough : null)),
                    subtitle: Text([
                      TimeOfDay.fromDateTime(DateTime.parse(s['createdAt'] as String).toLocal()).format(context),
                      methodName(s['method'] as String, lang),
                      if (s['memberName'] != null) s['memberName'],
                      if (s['soldByName'] != null) s['soldByName'],
                      if (s['voided'] == true) tr(lang, 'اترجعت: ${s['voidReason']}', 'Undone: ${s['voidReason']}'),
                    ].join(' · ')),
                    trailing: Text(money(s['total'] as num, cur), style: const TextStyle(fontWeight: FontWeight.w800)),
                    onLongPress: s['voided'] == true
                        ? null
                        : () async {
                            final ctl = TextEditingController();
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: Text(tr(lang, 'ترجع العملية دي؟', 'Undo this sale?')),
                                content: TextField(controller: ctl, decoration: InputDecoration(labelText: tr(lang, 'السبب', 'Reason'))),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'لا', 'No'))),
                                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'رجّع', 'Undo'))),
                                ],
                              ),
                            );
                            final reason = ctl.text.trim();
                            ctl.dispose();
                            if (ok != true || !context.mounted) return;
                            await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/sales/${s['id']}/void', {'reason': reason}), done: tr(lang, 'اترجعت', 'Undone'));
                            ref.invalidate(posSalesProvider);
                            ref.invalidate(posProductsProvider);
                          },
                  ),
                ),
              if ((r['items'] as List).isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'مفيش مبيعات', 'No sales'), textAlign: TextAlign.center)),
            ]),
          ),
        ),
      ]),
    );
  }
}

class ProductsScreen extends ConsumerWidget {
  const ProductsScreen({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _form(BuildContext context, WidgetRef ref, [Map<String, dynamic>? p]) async {
    final lang = ref.read(langProvider);
    final name = TextEditingController(text: p?['name'] as String? ?? '');
    final price = TextEditingController(text: p == null ? '' : '${p['price']}');
    final cost = TextEditingController(text: p == null ? '' : '${p['cost']}');
    final stock = TextEditingController();
    var category = p?['category'] as String? ?? 'drinks';
    var tracked = p == null ? true : p['stock'] != null;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(p == null ? tr(lang, 'صنف جديد', 'New item') : tr(lang, 'تعديل الصنف', 'Edit item'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            const SizedBox(height: 8),
            TextField(controller: name, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'), border: const OutlineInputBorder())),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final c in _categories) ChoiceChip(label: Text(productCategoryName(c, lang)), selected: category == c, onSelected: (_) => set(() => category = c)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: TextField(controller: price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'سعر البيع', 'Price'), border: const OutlineInputBorder()))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: cost, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'التكلفة (اختياري)', 'Cost (optional)'), border: const OutlineInputBorder()))),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr(lang, 'بنعد المخزون', 'Count stock')),
              subtitle: Text(tr(lang, 'اقفله للخدمات زي اللوكر والساونا', 'Turn off for services like lockers or sauna')),
              value: tracked,
              onChanged: (v) => set(() => tracked = v),
            ),
            if (tracked && p == null)
              TextField(controller: stock, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'الكمية الموجودة', 'Stock on hand'), border: const OutlineInputBorder())),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ]),
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final body = {
      'name': name.text.trim(),
      'category': category,
      'price': double.tryParse(price.text.trim()) ?? 0,
      'cost': double.tryParse(cost.text.trim()) ?? 0,
    };
    final api = ref.read(apiProvider);
    await _try(
      context,
      ref,
      () => p == null
          ? api.post('/gyms/${gym.id}/products', {...body, 'stock': tracked ? (int.tryParse(stock.text.trim()) ?? 0) : null})
          : api.patch('/gyms/${gym.id}/products/${p['id']}', {...body, 'tracked': tracked}),
      done: tr(lang, 'اتحفظ', 'Saved'),
    );
    ref.invalidate(posProductsProvider);
  }

  Future<void> _stock(BuildContext context, WidgetRef ref, Map p, String kind) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController(text: kind == 'count' ? '${p['stock']}' : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(kind == 'restock' ? tr(lang, 'وصل كام من ${p['name']}؟', 'How many ${p['name']} arrived?') : tr(lang, 'عديت كام ${p['name']}؟', 'How many ${p['name']} did you count?')),
        content: TextField(controller: ctl, autofocus: true, keyboardType: TextInputType.number),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    final v = int.tryParse(ctl.text.trim());
    ctl.dispose();
    if (ok != true || v == null || !context.mounted) return;
    await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/products/${p['id']}/stock', {'kind': kind, 'qty': v}));
    ref.invalidate(posProductsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final key = (gymId: gym.id, all: true);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الأصناف والمخزون', 'Items and stock'))),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _form(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'صنف', 'Item'))),
      body: AsyncView(
        ref.watch(posProductsProvider(key)),
        onRetry: () => ref.invalidate(posProductsProvider(key)),
        builder: (items) => ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 90), children: [
          for (final p in items)
            Card(
              child: ListTile(
                title: Text(p['name'] as String, style: TextStyle(fontWeight: FontWeight.w700, color: p['status'] == 'active' ? null : GM.faint)),
                subtitle: Text([
                  productCategoryName(p['category'] as String, lang),
                  money(p['price'] as num, gym.currency),
                  if (p['stock'] != null) tr(lang, 'المخزون ${p['stock']}', 'Stock ${p['stock']}'),
                ].join(' · ')),
                leading: p['low'] == true ? const Icon(Icons.warning_amber_rounded, color: GM.warn) : null,
                onTap: () => _form(context, ref, p),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) async {
                    if (v == 'restock' || v == 'count') return _stock(context, ref, p, v);
                    await _try(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/products/${p['id']}', {'status': p['status'] == 'active' ? 'archived' : 'active'}));
                    ref.invalidate(posProductsProvider);
                  },
                  itemBuilder: (_) => [
                    if (p['stock'] != null) PopupMenuItem(value: 'restock', child: Text(tr(lang, 'وصل مخزون', 'Stock arrived'))),
                    if (p['stock'] != null) PopupMenuItem(value: 'count', child: Text(tr(lang, 'جرد', 'Count'))),
                    PopupMenuItem(value: 'toggle', child: Text(p['status'] == 'active' ? tr(lang, 'وقّف بيعه', 'Stop selling') : tr(lang, 'رجّعه', 'Sell again'))),
                  ],
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

// ================================================== brand and door devices
const _swatches = ['#C6F432', '#FF6600', '#E53935', '#1E88E5', '#8E24AA', '#00897B', '#FDD835', '#F06292'];

Color? hexColor(String? hex) => hex == null || hex.length != 7 ? null : Color(int.parse('FF${hex.substring(1)}', radix: 16));

class BrandScreen extends ConsumerStatefulWidget {
  const BrandScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<BrandScreen> createState() => _BrandScreenState();
}

class _BrandScreenState extends ConsumerState<BrandScreen> {
  final _logo = TextEditingController(), _tagline = TextEditingController();
  String? _color;
  bool _loaded = false;

  @override
  void dispose() {
    _logo.dispose();
    _tagline.dispose();
    super.dispose();
  }

  Future<void> _addDevice() async {
    final lang = ref.read(langProvider);
    final branches = await ref.read(branchesProvider(widget.gym.id).future);
    if (!mounted || branches.isEmpty) return;
    final name = TextEditingController(text: tr(lang, 'البوابة الرئيسية', 'Main gate'));
    var branchId = branches.first.id;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(tr(lang, 'بوابة جديدة', 'New door')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'))),
            if (branches.length > 1)
              DropdownButtonFormField<String>(
                initialValue: branchId,
                items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                onChanged: (v) => set(() => branchId = v ?? branchId),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'ضيف', 'Add'))),
          ],
        ),
      ),
    );
    final n = name.text.trim();
    name.dispose();
    if (ok != true || !mounted) return;
    Map? r;
    await _try(context, ref, () async => r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/devices', {'branchId': branchId, 'name': n}) as Map);
    ref.invalidate(devicesProvider(widget.gym.id));
    if (r == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'مفتاح البوابة', 'Door key')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr(lang, 'ادي المفتاح ده لفني البوابة. هيظهر مرة واحدة بس.', "Give this key to the person installing the door. It's shown only once.")),
          const SizedBox(height: 8),
          SelectableText(r!['key'] as String, style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 8),
          Text(tr(lang, 'البوابة تبعت كود العضو لـ POST /api/v1/door/check مع المفتاح في x-device-key.', 'The door sends the member code to POST /api/v1/door/check with the key in x-device-key.'), style: const TextStyle(color: GM.faint, fontSize: 12)),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: r!['key'] as String));
              toast(ctx, tr(lang, 'اتنسخ', 'Copied'));
            },
            child: Text(tr(lang, 'انسخ', 'Copy')),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'تمام', 'Done'))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final brand = ref.watch(brandProvider(widget.gym.id));
    final b = brand.value;
    if (b != null && !_loaded) {
      _loaded = true;
      _logo.text = (b['logoUrl'] as String?) ?? '';
      _tagline.text = b['tagline'] as String;
      _color = b['brandColor'] as String?;
    }
    final color = hexColor(_color) ?? GM.accent;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'البراند والبوابات', 'Brand and doors'))),
      body: AsyncView(
        brand,
        onRetry: () => ref.invalidate(brandProvider(widget.gym.id)),
        builder: (_) => ListView(padding: const EdgeInsets.all(16), children: [
          Text(tr(lang, 'ده اللي العضو بيشوفه في كارت الجيم في الأبلكيشن.', 'This is what members see on the gym card in the app.'), style: const TextStyle(color: GM.muted)),
          const SizedBox(height: 10),
          Panel(
            border: color,
            child: Row(children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: color.withValues(alpha: 0.2),
                foregroundImage: _logo.text.startsWith('https://') ? NetworkImage(_logo.text) : null,
                child: Text(widget.gym.name.characters.first, style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 22)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.gym.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                  if (_tagline.text.isNotEmpty) Text(_tagline.text, style: TextStyle(color: color)),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _logo,
            keyboardType: TextInputType.url,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: tr(lang, 'رابط اللوجو (https)', 'Logo link (https)'), border: const OutlineInputBorder()),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tagline,
            maxLength: 120,
            decoration: InputDecoration(labelText: tr(lang, 'جملة قصيرة', 'Short line'), border: const OutlineInputBorder()),
            onChanged: (_) => setState(() {}),
          ),
          Text(tr(lang, 'لون الجيم', 'Gym colour')),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in _swatches)
              GestureDetector(
                onTap: () => setState(() => _color = s),
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: hexColor(s),
                  child: _color == s ? const Icon(Icons.check, color: Colors.black) : null,
                ),
              ),
          ]),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () async {
              await _try(
                context,
                ref,
                () => ref.read(apiProvider).patch('/gyms/${widget.gym.id}/brand', {
                  'logoUrl': _logo.text.trim().isEmpty ? null : _logo.text.trim(),
                  'brandColor': _color,
                  'tagline': _tagline.text.trim(),
                }),
                done: tr(lang, 'اتحفظ', 'Saved'),
              );
              ref.invalidate(brandProvider(widget.gym.id));
            },
            child: Text(tr(lang, 'حفظ', 'Save')),
          ),
          SectionTitle(tr(lang, 'بوابات الدخول (turnstile)', 'Entry doors (turnstiles)')),
          Text(tr(lang, 'لو عندك بوابة بتقرا QR، اربطها هنا وهتفتح للعضو اللي اشتراكه ساري بس.', 'If you have a door that reads QR codes, connect it here and it opens only for members with a valid membership.'),
              style: const TextStyle(color: GM.muted)),
          AsyncView(
            ref.watch(devicesProvider(widget.gym.id)),
            builder: (items) => Column(children: [
              for (final d in items)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.door_sliding_outlined, color: d['status'] == 'active' ? GM.good : GM.faint),
                  title: Text('${d['name']} (…${d['keyHint']})'),
                  subtitle: Text(d['status'] != 'active'
                      ? tr(lang, 'متوقفة', 'Revoked')
                      : d['lastSeenAt'] == null
                          ? tr(lang, 'لسه ماشتغلتش', 'Not used yet')
                          : tr(lang, 'آخر استخدام ${DateFormat.yMMMd(lang).add_Hm().format(DateTime.parse(d['lastSeenAt'] as String).toLocal())}', 'Last used ${DateFormat.yMMMd(lang).add_Hm().format(DateTime.parse(d['lastSeenAt'] as String).toLocal())}')),
                  trailing: d['status'] != 'active'
                      ? null
                      : TextButton(
                          onPressed: () async {
                            await _try(context, ref, () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/devices/${d['id']}/revoke'));
                            ref.invalidate(devicesProvider(widget.gym.id));
                          },
                          child: Text(tr(lang, 'وقّفها', 'Revoke')),
                        ),
                ),
            ]),
          ),
          OutlinedButton.icon(onPressed: _addDevice, icon: const Icon(Icons.add), label: Text(tr(lang, 'ضيف بوابة', 'Add a door'))),
        ]),
      ),
    );
  }
}
