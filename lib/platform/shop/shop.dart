import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../payments/payments.dart';
import '../state.dart';
import '../ui.dart';

// ------------------------------------------------------------------ models

class Product {
  Product(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get sellerId => json['sellerId'] as String;
  String get sellerName => json['sellerName'] as String;
  String title(String lang) => (lang == 'ar' ? json['titleAr'] : json['titleEn']) as String;
  String get titleEn => json['titleEn'] as String;
  String get titleAr => json['titleAr'] as String;
  String get description => json['description'] as String? ?? '';
  String get category => json['category'] as String;
  String get brand => json['brand'] as String? ?? '';
  double get price => (json['price'] as num).toDouble();
  int get stock => json['stock'] as int;
  bool get inStock => json['inStock'] as bool? ?? stock > 0;
  String get status => json['status'] as String;
  double get shippingFee => (json['shippingFee'] as num).toDouble();
  double get pickupFee => (json['pickupFee'] as num? ?? 0).toDouble();
}

class ShopOrder {
  ShopOrder(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get orderId => json['orderId'] as String;
  String get status => json['status'] as String;
  String get sellerName => json['sellerName'] as String;
  double get total => (json['total'] as num).toDouble();
  double get shippingFee => (json['shippingFee'] as num).toDouble();
  String? get tracking => json['tracking'] as String?;
  Map<String, dynamic> get ship => json['ship'] as Map<String, dynamic>;
  List<Map<String, dynamic>> get items => [for (final i in json['items'] as List) i as Map<String, dynamic>];
  String? get checkoutUrl => (json['payment'] as Map)['checkoutUrl'] as String?;
  DateTime get createdAt => DateTime.parse(json['createdAt'] as String).toLocal();
  bool get isPickup => json['fulfilment'] == 'gym_pickup';

  /// Gym pickup: gymName, branchName, address, note, and the code (buyer only).
  Map<String, dynamic>? get pickup => json['pickup'] as Map<String, dynamic>?;
  String get pickupPlace => pickup == null ? '' : '${pickup!['gymName']} · ${pickup!['branchName']}';
}

class PickupPoint {
  PickupPoint(this.json);
  final Map<String, dynamic> json;
  String get branchId => json['branchId'] as String;
  String get name => '${json['gymName']} · ${json['branchName']}';
  String get city => json['city'] as String? ?? '';
  String get address => json['address'] as String? ?? '';
  String get note => json['note'] as String? ?? '';
  bool get mine => json['mine'] as bool? ?? false;
  bool get full => json['full'] as bool? ?? false;
}

const categories = {
  'protein': ('بروتين', 'Protein'), 'creatine': ('كرياتين', 'Creatine'), 'pre_workout': ('بري وركاوت', 'Pre-workout'), 'vitamins': ('فيتامينات', 'Vitamins'),
  'snacks': ('سناكس', 'Snacks'), 'gear': ('أدوات', 'Gear'), 'apparel': ('لبس', 'Apparel'), 'other': ('تاني', 'Other'),
};

String shopStatusName(String s, String lang) => switch (s) {
      'awaiting_payment' => tr(lang, 'مستني الدفع', 'Awaiting payment'),
      'paid' => tr(lang, 'اتدفع', 'Paid'),
      'preparing' => tr(lang, 'بيتجهّز', 'Preparing'),
      'shipped' => tr(lang, 'في الطريق', 'On the way'),
      'at_gym' => tr(lang, 'مستنيك في الجيم', 'Waiting at the gym'),
      'delivered' => tr(lang, 'وصل', 'Delivered'),
      'cancelled' => tr(lang, 'اتلغى', 'Cancelled'),
      'refunded' => tr(lang, 'اترجع المبلغ', 'Refunded'),
      _ => s,
    };

// ------------------------------------------------------------------ state

typedef ProductQuery = ({String? category, String q});
final productsProvider = FutureProvider.family<List<Product>, ProductQuery>((ref, q) async {
  final r = await ref.watch(apiProvider).get('/shop/products', query: {'category': q.category, 'q': q.q.isEmpty ? null : q.q, 'limit': 100}) as Map;
  return [for (final x in r['items'] as List) Product(x as Map<String, dynamic>)];
});

final shopOrdersProvider = FutureProvider<List<ShopOrder>>((ref) async {
  final r = await ref.watch(apiProvider).get('/shop/orders') as Map;
  return [for (final x in r['items'] as List) ShopOrder(x as Map<String, dynamic>)];
});

final pickupPointsProvider = FutureProvider<List<PickupPoint>>((ref) async {
  final r = await ref.watch(apiProvider).get('/shop/pickup-points') as Map;
  return [for (final x in r['items'] as List) PickupPoint(x as Map<String, dynamic>)];
});

final mySellerProvider = FutureProvider<Map<String, dynamic>?>((ref) async {
  try {
    return await ref.watch(apiProvider).get('/seller') as Map<String, dynamic>;
  } on ApiException catch (e) {
    if (e.status == 404) return null;
    rethrow;
  }
});
final sellerProductsProvider = FutureProvider<List<Product>>((ref) async {
  final r = await ref.watch(apiProvider).get('/seller/products') as Map;
  return [for (final x in r['items'] as List) Product(x as Map<String, dynamic>)];
});
final sellerOrdersProvider = FutureProvider<List<ShopOrder>>((ref) async {
  final r = await ref.watch(apiProvider).get('/seller/orders') as Map;
  return [for (final x in r['items'] as List) ShopOrder(x as Map<String, dynamic>)];
});

/// Cart: product → quantity. One seller at a time (the server pays one seller per checkout).
class Cart extends Notifier<Map<String, (Product, int)>> {
  @override
  Map<String, (Product, int)> build() => {};

  /// Returns false when the product is from a different seller than the cart.
  bool add(Product p, int qty) {
    if (state.isNotEmpty && state.values.first.$1.sellerId != p.sellerId) return false;
    final now = (state[p.id]?.$2 ?? 0) + qty;
    state = {...state, p.id: (p, now.clamp(1, p.stock.clamp(1, 20)))};
    return true;
  }

  void setQty(String id, int qty) {
    final e = state[id];
    if (e == null) return;
    state = qty <= 0 ? ({...state}..remove(id)) : {...state, id: (e.$1, qty.clamp(1, e.$1.stock.clamp(1, 20)))};
  }

  void clear() => state = {};
  int get count => state.values.fold(0, (a, e) => a + e.$2);
  double get itemsTotal => state.values.fold(0.0, (a, e) => a + e.$1.price * e.$2);
}

final cartProvider = NotifierProvider<Cart, Map<String, (Product, int)>>(Cart.new);

// ------------------------------------------------------------------ buyer screens

class ShopScreen extends ConsumerStatefulWidget {
  const ShopScreen({super.key});
  @override
  ConsumerState<ShopScreen> createState() => _ShopScreenState();
}

class _ShopScreenState extends ConsumerState<ShopScreen> {
  String? _category;
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cart = ref.watch(cartProvider);
    final count = cart.values.fold(0, (a, e) => a + e.$2);
    final query = (category: _category, q: _q);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'المتجر', 'Shop')), actions: [
        IconButton(
          tooltip: tr(lang, 'طلباتي', 'My orders'),
          icon: const Icon(Icons.receipt_long),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ShopOrdersScreen())),
        ),
        IconButton(
          tooltip: tr(lang, 'السلة', 'Cart'),
          icon: Badge(isLabelVisible: count > 0, label: Text('$count'), child: const Icon(Icons.shopping_cart_outlined)),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CartScreen())),
        ),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'دوّر على منتج أو براند', 'Search products or brands')),
            onSubmitted: (v) => setState(() => _q = v.trim()),
          ),
        ),
        SizedBox(
          height: 52,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), children: [
            Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: ChoiceChip(label: Text(tr(lang, 'الكل', 'All')), selected: _category == null, onSelected: (_) => setState(() => _category = null))),
            for (final c in categories.entries)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(label: Text(tr(lang, c.value.$1, c.value.$2)), selected: _category == c.key, onSelected: (_) => setState(() => _category = c.key)),
              ),
          ]),
        ),
        Expanded(
          child: AsyncView(
            ref.watch(productsProvider(query)),
            onRetry: () => ref.invalidate(productsProvider(query)),
            builder: (items) => items.isEmpty
                ? Center(child: Text(tr(lang, 'مفيش منتجات هنا لسه', 'Nothing here yet')))
                : RefreshIndicator(
                    onRefresh: () => ref.refresh(productsProvider(query).future),
                    child: ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final p = items[i];
                        return ListTile(
                          leading: CircleAvatar(child: Icon(p.category == 'gear' || p.category == 'apparel' ? Icons.fitness_center : Icons.local_drink)),
                          title: Text(p.title(lang)),
                          subtitle: Text('${p.sellerName}${p.brand.isEmpty ? '' : ' · ${p.brand}'}${p.inStock ? '' : ' · ${tr(lang, 'خلص', 'Out of stock')}'}'),
                          trailing: Text(egp(p.price, lang), style: Theme.of(context).textTheme.titleMedium),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductScreen(product: p))),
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

class ProductScreen extends ConsumerStatefulWidget {
  const ProductScreen({super.key, required this.product});
  final Product product;
  @override
  ConsumerState<ProductScreen> createState() => _ProductScreenState();
}

class _ProductScreenState extends ConsumerState<ProductScreen> {
  int _qty = 1;
  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final p = widget.product;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(p.title(lang))),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text(p.title(lang), style: theme.textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text('${p.sellerName}${p.brand.isEmpty ? '' : ' · ${p.brand}'}', style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        Text(egp(p.price, lang), style: theme.textTheme.headlineMedium),
        Text(tr(lang, 'التوصيل ${egp(p.shippingFee, lang)}', 'Delivery ${egp(p.shippingFee, lang)}')),
        Text(
          p.pickupFee == 0
              ? tr(lang, 'أو استلمه من الجيم ببلاش', 'Or collect it at your gym for free')
              : tr(lang, 'أو استلمه من الجيم بـ ${egp(p.pickupFee, lang)}', 'Or collect it at your gym for ${egp(p.pickupFee, lang)}'),
        ),
        const SizedBox(height: 16),
        if (p.description.isNotEmpty) Text(p.description),
        const SizedBox(height: 24),
        if (!p.inStock)
          Text(tr(lang, 'المنتج خلص دلوقتي', 'Out of stock right now'), style: TextStyle(color: theme.colorScheme.error))
        else ...[
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.outlined(onPressed: _qty > 1 ? () => setState(() => _qty--) : null, icon: const Icon(Icons.remove)),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text('$_qty', style: theme.textTheme.titleLarge)),
            IconButton.outlined(onPressed: _qty < p.stock.clamp(1, 20) ? () => setState(() => _qty++) : null, icon: const Icon(Icons.add)),
          ]),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.add_shopping_cart),
            label: Text(tr(lang, 'ضيف للسلة', 'Add to cart')),
            onPressed: () async {
              final cart = ref.read(cartProvider.notifier);
              if (!cart.add(p, _qty)) {
                final replace = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    content: Text(tr(lang, 'السلة فيها منتجات من بايع تاني. تفضّيها وتبدأ من هنا؟', 'Your cart has items from another seller. Empty it and start with this one?')),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'لا', 'No'))),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'أيوه', 'Yes'))),
                    ],
                  ),
                );
                if (replace != true) return;
                cart.clear();
                cart.add(p, _qty);
              }
              if (context.mounted) {
                toast(context, tr(lang, 'اتضاف للسلة', 'Added to cart'));
                Navigator.of(context).pop();
              }
            },
          ),
        ],
      ]),
    );
  }
}

class CartScreen extends ConsumerStatefulWidget {
  const CartScreen({super.key});
  @override
  ConsumerState<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends ConsumerState<CartScreen> {
  final _name = TextEditingController(), _phone = TextEditingController(text: '+20'), _city = TextEditingController(), _address = TextEditingController();
  bool _busy = false;

  /// Collect at a gym instead of home delivery.
  bool _pickup = false;
  PickupPoint? _point;

  @override
  void initState() {
    super.initState();
    _name.text = ref.read(meProvider).value?.displayName ?? '';
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _city, _address]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _checkout() async {
    final lang = ref.read(langProvider);
    final cart = ref.read(cartProvider);
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/shop/checkout', {
        'items': [for (final e in cart.values) {'productId': e.$1.id, 'quantity': e.$2}],
        'ship': {
          'name': _name.text.trim(), 'phone': _phone.text.trim().replaceAll(' ', ''),
          if (!_pickup) 'city': _city.text.trim(),
          if (!_pickup) 'address': _address.text.trim(),
        },
        if (_pickup) 'pickupBranchId': _point!.branchId,
        'idempotencyKey': newId(),
      }) as Map<String, dynamic>;
      final so = ShopOrder(r);
      if (so.checkoutUrl == null) throw StateError(tr(lang, 'صفحة الدفع مش متاحة', 'No payment page'));
      await ref.read(urlOpenerProvider)(Uri.parse(so.checkoutUrl!));
      if (!mounted) return;
      final order = Order({
        'id': so.orderId, 'kind': 'shop', 'title': so.sellerName, 'amount': so.total, 'status': 'pending', 'checkoutUrl': so.checkoutUrl, 'createdAt': r['createdAt'], 'delivered': false,
      });
      final done = await Navigator.of(context).push<Order>(MaterialPageRoute(builder: (_) => PaymentWaitScreen(order: order)));
      ref.invalidate(shopOrdersProvider);
      ref.invalidate(productsProvider);
      if (done?.status == 'paid') {
        ref.read(cartProvider.notifier).clear();
        if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ShopOrdersScreen()));
      }
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cart = ref.watch(cartProvider);
    final notifier = ref.read(cartProvider.notifier);
    final theme = Theme.of(context);
    if (cart.isEmpty) {
      return Scaffold(appBar: AppBar(title: Text(tr(lang, 'السلة', 'Cart'))), body: Center(child: Text(tr(lang, 'السلة فاضية', 'Your cart is empty'))));
    }
    final first = cart.values.first.$1;
    final fee = _pickup ? first.pickupFee : first.shippingFee;
    final items = notifier.itemsTotal;
    final canPay = !_busy && (!_pickup || _point != null);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'السلة', 'Cart'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'من ${cart.values.first.$1.sellerName}', 'From ${cart.values.first.$1.sellerName}'), style: theme.textTheme.titleMedium),
        for (final e in cart.values)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(e.$1.title(lang)),
            subtitle: Text(egp(e.$1.price * e.$2, lang)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(onPressed: () => notifier.setQty(e.$1.id, e.$2 - 1), icon: const Icon(Icons.remove_circle_outline)),
              Text('${e.$2}'),
              IconButton(onPressed: () => notifier.setQty(e.$1.id, e.$2 + 1), icon: const Icon(Icons.add_circle_outline)),
            ]),
          ),
        const Divider(),
        _row(tr(lang, 'المنتجات', 'Items'), egp(items, lang)),
        _row(_pickup ? tr(lang, 'الاستلام من الجيم', 'Gym pickup') : tr(lang, 'التوصيل', 'Delivery'), fee == 0 ? tr(lang, 'ببلاش', 'Free') : egp(fee, lang)),
        _row(tr(lang, 'الإجمالي', 'Total'), egp(items + fee, lang), bold: true),
        const SizedBox(height: 12),
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(value: false, icon: const Icon(Icons.local_shipping_outlined), label: Text(tr(lang, 'توصيل للبيت', 'Home delivery'))),
            ButtonSegment(value: true, icon: const Icon(Icons.fitness_center), label: Text(tr(lang, 'استلام من الجيم', 'Collect at a gym'))),
          ],
          selected: {_pickup},
          onSelectionChanged: (v) => setState(() => _pickup = v.first),
        ),
        SectionTitle(_pickup ? tr(lang, 'هتستلم من', 'Collect from') : tr(lang, 'عنوان التوصيل', 'Delivery address')),
        if (_pickup) _pickupPicker(lang),
        TextField(controller: _name, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'))),
        TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: tr(lang, 'الموبايل', 'Phone'), helperText: '+2010…')),
        if (!_pickup) ...[
          TextField(controller: _city, decoration: InputDecoration(labelText: tr(lang, 'المدينة', 'City'))),
          TextField(controller: _address, maxLines: 2, decoration: InputDecoration(labelText: tr(lang, 'العنوان بالتفصيل', 'Full address'))),
        ],
        const SizedBox(height: 16),
        FilledButton(onPressed: canPay ? _checkout : null, child: Text(tr(lang, 'ادفع ${egp(items + fee, lang)}', 'Pay ${egp(items + fee, lang)}'))),
      ]),
    );
  }

  Widget _pickupPicker(String lang) => AsyncView(
        ref.watch(pickupPointsProvider),
        onRetry: () => ref.invalidate(pickupPointsProvider),
        builder: (points) {
          if (points.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(tr(lang, 'مفيش جيمات بتستلم طلبات لسه. اختار التوصيل للبيت.', 'No gyms take parcels yet. Choose home delivery.')),
            );
          }
          return Column(children: [
            for (final p in points)
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: !p.full,
                selected: _point?.branchId == p.branchId,
                leading: Icon(_point?.branchId == p.branchId ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                onTap: () => setState(() => _point = p),
                title: Text(p.name),
                subtitle: Text([
                  if (p.mine) tr(lang, 'الجيم بتاعك', 'Your gym'),
                  if (p.address.isNotEmpty) p.address else if (p.city.isNotEmpty) p.city,
                  if (p.note.isNotEmpty) p.note,
                  if (p.full) tr(lang, 'مليان دلوقتي', 'Full right now'),
                ].join(' · ')),
              ),
          ]);
        },
      );

  Widget _row(String a, String b, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [Expanded(child: Text(a)), Text(b, style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null)]),
      );
}

class ShopOrdersScreen extends ConsumerWidget {
  const ShopOrdersScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final df = DateFormat.yMMMd(lang);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'طلبات المتجر', 'Shop orders'))),
      body: AsyncView(
        ref.watch(shopOrdersProvider),
        onRetry: () => ref.invalidate(shopOrdersProvider),
        builder: (orders) => orders.isEmpty
            ? Center(child: Text(tr(lang, 'مفيش طلبات لسه', 'No orders yet')))
            : RefreshIndicator(
                onRefresh: () => ref.refresh(shopOrdersProvider.future),
                child: ListView(children: [
                  for (final o in orders)
                    Card(
                      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Expanded(child: Text(o.sellerName, style: Theme.of(context).textTheme.titleMedium)),
                            Chip(label: Text(shopStatusName(o.status, lang))),
                          ]),
                          for (final i in o.items) Text('${i['quantity']} × ${i['title']}'),
                          Text('${df.format(o.createdAt)} · ${egp(o.total, lang)}${o.tracking == null ? '' : ' · ${tr(lang, 'تتبع', 'Tracking')}: ${o.tracking}'}', style: Theme.of(context).textTheme.bodySmall),
                          if (o.isPickup) _PickupCard(order: o),
                          if (o.status == 'shipped' && !o.isPickup)
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton(
                                onPressed: () async {
                                  try {
                                    await ref.read(apiProvider).post('/shop/orders/${o.id}/received');
                                    ref.invalidate(shopOrdersProvider);
                                  } catch (e) {
                                    if (context.mounted) showError(context, ref, e);
                                  }
                                },
                                child: Text(tr(lang, 'استلمت الطلب', 'I received it')),
                              ),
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

/// Where to collect a gym pickup order, and the code to show at the desk.
class _PickupCard extends ConsumerWidget {
  const _PickupCard({required this.order});
  final ShopOrder order;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final p = order.pickup!;
    final code = p['code'] as String?;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.fitness_center, size: 18),
          const SizedBox(width: 6),
          Expanded(child: Text(tr(lang, 'استلام من ${order.pickupPlace}', 'Collect at ${order.pickupPlace}'))),
        ]),
        if ((p['note'] as String? ?? '').isNotEmpty) Text(p['note'] as String, style: theme.textTheme.bodySmall),
        if (code != null && order.status != 'awaiting_payment') ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
            child: Column(children: [
              Text(tr(lang, 'كود الاستلام', 'Pickup code'), style: theme.textTheme.labelMedium),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(code, style: theme.textTheme.headlineMedium?.copyWith(letterSpacing: 6, fontWeight: FontWeight.bold)),
              ),
              Text(
                order.status == 'at_gym'
                    ? tr(lang, 'طلبك وصل. وري الكود ده للريسبشن.', 'Your order is here. Show this code at the desk.')
                    : tr(lang, 'هنبعتلك إشعار أول ما يوصل الجيم.', "We'll tell you when it reaches the gym."),
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ]),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: () async {
                try {
                  await ref.read(apiProvider).post('/shop/orders/${order.id}/pickup-code');
                  ref.invalidate(shopOrdersProvider);
                } catch (e) {
                  if (context.mounted) showError(context, ref, e);
                }
              },
              child: Text(tr(lang, 'كود جديد', 'New code')),
            ),
          ),
        ],
      ]),
    );
  }
}

// ------------------------------------------------------------------ seller screens

class SellerScreen extends ConsumerWidget {
  const SellerScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(mySellerProvider),
      onRetry: () => ref.invalidate(mySellerProvider),
      builder: (s) {
        if (s == null || s['status'] == 'rejected') return _SellerApply(previous: s);
        if (s['status'] != 'approved') {
          return Scaffold(
            appBar: AppBar(title: Text(s['name'] as String)),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  s['status'] == 'pending'
                      ? tr(lang, 'طلبك قيد المراجعة. هنبعتلك إشعار أول ما يتوافق عليه.', "Your application is in review. We'll notify you once it's approved.")
                      : tr(lang, 'متجرك متوقف. كلّم الدعم.', 'Your shop is suspended. Contact support.'),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          );
        }
        return DefaultTabController(
          length: 2,
          child: Scaffold(
            appBar: AppBar(
              title: Text(s['name'] as String),
              actions: [
                IconButton(
                  tooltip: tr(lang, 'الأرباح', 'Earnings'),
                  icon: const Icon(Icons.account_balance_wallet_outlined),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletScreen(account: 'seller'))),
                ),
              ],
              bottom: TabBar(tabs: [Tab(text: tr(lang, 'الطلبات', 'Orders')), Tab(text: tr(lang, 'المنتجات', 'Products'))]),
            ),
            body: const TabBarView(children: [_SellerOrders(), _SellerProducts()]),
          ),
        );
      },
    );
  }
}

class _SellerApply extends ConsumerStatefulWidget {
  const _SellerApply({this.previous});
  final Map<String, dynamic>? previous;
  @override
  ConsumerState<_SellerApply> createState() => _SellerApplyState();
}

class _SellerApplyState extends ConsumerState<_SellerApply> {
  final _name = TextEditingController(), _phone = TextEditingController(text: '+20'), _city = TextEditingController(), _license = TextEditingController(), _fee = TextEditingController(text: '50'),
      _pickupFee = TextEditingController(text: '0');
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _city, _license, _fee, _pickupFee]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'بيع في متجر GymMate', 'Sell on GymMate'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (widget.previous?['reviewNote'] != null) Text(tr(lang, 'ملاحظة المراجعة: ${widget.previous!['reviewNote']}', 'Review note: ${widget.previous!['reviewNote']}')),
        Text(tr(lang, 'بنراجع كل متجر قبل ما يبيع عشان نحمي الأعضاء من المنتجات المضروبة.', 'We review every shop before it sells, to protect members from fake products.')),
        TextField(controller: _name, decoration: InputDecoration(labelText: tr(lang, 'اسم المتجر', 'Shop name'))),
        TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: tr(lang, 'موبايل', 'Phone'))),
        TextField(controller: _city, decoration: InputDecoration(labelText: tr(lang, 'المدينة', 'City'))),
        TextField(controller: _license, decoration: InputDecoration(labelText: tr(lang, 'رقم السجل التجاري أو البطاقة الضريبية', 'Commercial register or tax card number'))),
        TextField(controller: _fee, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'مصاريف التوصيل (ج.م)', 'Delivery fee (EGP)'))),
        TextField(
          controller: _pickupFee,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: tr(lang, 'مصاريف الاستلام من الجيم (ج.م)', 'Gym pickup fee (EGP)'),
            helperText: tr(lang, 'بتبعت طلبات كل جيم مع بعض، فغالباً أقل من التوصيل', 'You send each gym its orders together, so usually less than delivery'),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  try {
                    await ref.read(apiProvider).post('/seller/apply', {
                      'name': _name.text.trim(), 'phone': _phone.text.trim(), 'city': _city.text.trim(), 'licenseNo': _license.text.trim(), 'shippingFee': double.tryParse(_fee.text.trim()) ?? 50,
                      'pickupFee': double.tryParse(_pickupFee.text.trim()) ?? 0,
                    });
                    ref.invalidate(mySellerProvider);
                  } catch (e) {
                    if (context.mounted) showError(context, ref, e);
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          child: Text(tr(lang, 'ابعت الطلب', 'Apply')),
        ),
      ]),
    );
  }
}

class _SellerOrders extends ConsumerWidget {
  const _SellerOrders();

  Future<void> _move(BuildContext context, WidgetRef ref, ShopOrder o, String status) async {
    final lang = ref.read(langProvider);
    String? tracking;
    if (status == 'shipped') {
      final c = TextEditingController();
      tracking = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(tr(lang, 'اتشحن', 'Shipped')),
          content: TextField(controller: c, decoration: InputDecoration(labelText: tr(lang, 'رقم التتبع (اختياري)', 'Tracking number (optional)'))),
          actions: [TextButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: Text(tr(lang, 'تمام', 'OK')))],
        ),
      );
      if (tracking == null) return;
    }
    try {
      await ref.read(apiProvider).post('/seller/orders/${o.id}/status', {'status': status, if (tracking != null && tracking.isNotEmpty) 'tracking': tracking});
      ref.invalidate(sellerOrdersProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(sellerOrdersProvider),
      onRetry: () => ref.invalidate(sellerOrdersProvider),
      builder: (orders) => orders.isEmpty
          ? Center(child: Text(tr(lang, 'مفيش طلبات لسه', 'No orders yet')))
          : RefreshIndicator(
              onRefresh: () => ref.refresh(sellerOrdersProvider.future),
              child: ListView(children: [
                for (final o in orders)
                  Card(
                    margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Row(children: [
                          Expanded(child: Text('${o.ship['name']} · ${o.isPickup ? o.pickupPlace : o.ship['city']}', style: Theme.of(context).textTheme.titleMedium)),
                          Chip(label: Text(shopStatusName(o.status, lang))),
                        ]),
                        for (final i in o.items) Text('${i['quantity']} × ${i['title']}'),
                        Text(
                          o.isPickup
                              ? '${o.ship['phone']} · ${tr(lang, 'ابعته للجيم: ${o.pickup!['address']}', 'Send to the gym: ${o.pickup!['address']}')}'
                              : '${o.ship['phone']} · ${o.ship['address']}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        Text(egp(o.total, lang)),
                        Wrap(spacing: 8, children: [
                          if (o.status == 'paid') OutlinedButton(onPressed: () => _move(context, ref, o, 'preparing'), child: Text(tr(lang, 'بجهّزه', 'Preparing'))),
                          if (o.status == 'paid' || o.status == 'preparing') FilledButton(onPressed: () => _move(context, ref, o, 'shipped'), child: Text(tr(lang, 'اتشحن', 'Shipped'))),
                          if (o.status == 'shipped' && !o.isPickup) OutlinedButton(onPressed: () => _move(context, ref, o, 'delivered'), child: Text(tr(lang, 'وصل', 'Delivered'))),
                        ]),
                      ]),
                    ),
                  ),
              ]),
            ),
    );
  }
}

class _SellerProducts extends ConsumerWidget {
  const _SellerProducts();

  Future<void> _edit(BuildContext context, WidgetRef ref, Product? p) async {
    final lang = ref.read(langProvider);
    final en = TextEditingController(text: p?.titleEn), ar = TextEditingController(text: p?.titleAr), brand = TextEditingController(text: p?.brand);
    final price = TextEditingController(text: p == null ? '' : p.price.toStringAsFixed(0)), stock = TextEditingController(text: '${p?.stock ?? 0}');
    final desc = TextEditingController(text: p?.description);
    var category = p?.category ?? 'protein';
    var active = p?.status != 'archived';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(p == null ? tr(lang, 'منتج جديد', 'New product') : tr(lang, 'تعديل المنتج', 'Edit product')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Name (Arabic)'))),
              TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'Name (English)'))),
              DropdownButtonFormField<String>(
                initialValue: category,
                items: [for (final e in categories.entries) DropdownMenuItem(value: e.key, child: Text(tr(lang, e.value.$1, e.value.$2)))],
                onChanged: (v) => set(() => category = v!),
              ),
              TextField(controller: brand, decoration: InputDecoration(labelText: tr(lang, 'البراند', 'Brand'))),
              TextField(controller: price, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر', 'Price'))),
              TextField(controller: stock, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'الكمية المتاحة', 'In stock'))),
              TextField(controller: desc, maxLines: 3, decoration: InputDecoration(labelText: tr(lang, 'الوصف', 'Description'))),
              if (p != null) SwitchListTile(value: active, onChanged: (v) => set(() => active = v), title: Text(tr(lang, 'ظاهر في المتجر', 'Visible in the shop'))),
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
      'titleEn': en.text.trim().isEmpty ? ar.text.trim() : en.text.trim(), 'titleAr': ar.text.trim(), 'category': category, 'brand': brand.text.trim(),
      'price': double.tryParse(price.text.trim()) ?? 0, 'stock': int.tryParse(stock.text.trim()) ?? 0, 'description': desc.text.trim(),
      if (p != null) 'status': active ? 'active' : 'archived',
    };
    try {
      if (p == null) {
        await ref.read(apiProvider).post('/seller/products', body);
      } else {
        await ref.read(apiProvider).patch('/seller/products/${p.id}', body);
      }
      ref.invalidate(sellerProductsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton(heroTag: null, onPressed: () => _edit(context, ref, null), child: const Icon(Icons.add)),
      body: AsyncView(
        ref.watch(sellerProductsProvider),
        onRetry: () => ref.invalidate(sellerProductsProvider),
        builder: (items) => ListView(children: [
          if (items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'ضيف أول منتج', 'Add your first product'))),
          for (final p in items)
            ListTile(
              title: Text(p.title(lang)),
              subtitle: Text('${tr(lang, 'المتاح', 'In stock')}: ${p.stock}${p.status == 'active' ? '' : ' · ${p.status == 'blocked' ? tr(lang, 'محظور', 'Blocked') : tr(lang, 'مخفي', 'Hidden')}'}'),
              trailing: Text(egp(p.price, lang)),
              onTap: p.status == 'blocked' ? null : () => _edit(context, ref, p),
            ),
        ]),
      ),
    );
  }
}
