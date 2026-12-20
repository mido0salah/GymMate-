import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../payments/payments.dart';
import '../state.dart';
import '../ui.dart';

// Gym pickup (click and collect): members order supplements in the app and
// collect them at the gym. The desk receives parcels and hands them over
// against the member's 6-digit code; the gym earns a share of each order.

final pickupSummaryProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/pickup') as Map<String, dynamic>;
});
final pickupParcelsProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String view})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/pickup/parcels', query: {'view': k.view}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

String parcelStatusName(String s, String lang) => switch (s) {
      'paid' => tr(lang, 'اتدفع، البايع بيجهّزه', 'Paid, seller preparing'),
      'preparing' => tr(lang, 'البايع بيجهّزه', 'Seller preparing'),
      'shipped' => tr(lang, 'في الطريق للجيم', 'On the way to the gym'),
      'at_gym' => tr(lang, 'في الجيم', 'At the gym'),
      'delivered' => tr(lang, 'اتسلّم', 'Collected'),
      'cancelled' => tr(lang, 'اتلغى', 'Cancelled'),
      'refunded' => tr(lang, 'اترجع المبلغ', 'Refunded'),
      _ => s,
    };

class PickupScreen extends ConsumerWidget {
  const PickupScreen({super.key, required this.gym});
  final GymInfo gym;

  void _refresh(WidgetRef ref) {
    ref.invalidate(pickupSummaryProvider(gym.id));
    for (final v in ['incoming', 'waiting', 'done']) {
      ref.invalidate(pickupParcelsProvider((gymId: gym.id, view: v)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final summary = ref.watch(pickupSummaryProvider(gym.id)).value;
    final waiting = summary?['waiting'] as int? ?? 0;
    final incoming = summary?['incoming'] as int? ?? 0;
    return DefaultTabController(
      length: 3,
      initialIndex: 1,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'استلام طلبات الأعضاء', 'Member parcels')),
          actions: [
            IconButton(
              tooltip: tr(lang, 'الإعدادات والأرباح', 'Settings and earnings'),
              icon: const Icon(Icons.tune),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PickupSettingsScreen(gym: gym))),
            ),
          ],
          bottom: TabBar(tabs: [
            Tab(text: tr(lang, 'جاي ($incoming)', 'Incoming ($incoming)')),
            Tab(text: tr(lang, 'مستني الاستلام ($waiting)', 'Waiting ($waiting)')),
            Tab(text: tr(lang, 'خلص', 'Done')),
          ]),
        ),
        body: TabBarView(children: [
          for (final view in ['incoming', 'waiting', 'done'])
            AsyncView(
              ref.watch(pickupParcelsProvider((gymId: gym.id, view: view))),
              onRetry: () => _refresh(ref),
              builder: (items) => RefreshIndicator(
                onRefresh: () async => _refresh(ref),
                child: items.isEmpty
                    ? ListView(children: [
                        Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            switch (view) {
                              'incoming' => tr(lang, 'مفيش طلبات جاية دلوقتي.', 'Nothing on the way right now.'),
                              'waiting' => tr(lang, 'مفيش طلبات مستنية أصحابها.', 'No parcels waiting for members.'),
                              _ => tr(lang, 'لسه مفيش طلبات اتسلّمت.', 'Nothing collected yet.'),
                            },
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ])
                    : ListView(padding: const EdgeInsets.only(bottom: 24), children: [
                        for (final p in items) _ParcelCard(gym: gym, parcel: p, onChanged: () => _refresh(ref)),
                      ]),
              ),
            ),
        ]),
      ),
    );
  }
}

class _ParcelCard extends ConsumerStatefulWidget {
  const _ParcelCard({required this.gym, required this.parcel, required this.onChanged});
  final GymInfo gym;
  final Map<String, dynamic> parcel;
  final VoidCallback onChanged;
  @override
  ConsumerState<_ParcelCard> createState() => _ParcelCardState();
}

class _ParcelCardState extends ConsumerState<_ParcelCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() f, String done) async {
    setState(() => _busy = true);
    try {
      await f();
      if (mounted) toast(context, done);
      widget.onChanged();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _collect() async {
    final lang = ref.read(langProvider);
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr(lang, 'سلّم الطلب', 'Hand over')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(lang, 'اطلب من ${widget.parcel['memberName']} كود الاستلام من الأبلكيشن.', 'Ask ${widget.parcel['memberName']} for the pickup code in their app.')),
          const SizedBox(height: 12),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 28, letterSpacing: 8),
              decoration: const InputDecoration(counterText: '', hintText: '000000'),
              onSubmitted: (v) => Navigator.pop(d, v.trim()),
            ),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: Text(tr(lang, 'سلّم', 'Hand over'))),
        ],
      ),
    );
    if (code == null || code.length != 6) return;
    await _run(
      () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/pickup/parcels/${widget.parcel['id']}/collect', {'code': code}),
      tr(lang, 'اتسلّم', 'Handed over'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final p = widget.parcel;
    final status = p['status'] as String;
    final df = DateFormat.MMMd(lang).add_jm();
    final arrived = p['arrivedAt'] == null ? null : DateTime.parse(p['arrivedAt'] as String).toLocal();
    final share = p['gymShare'] as num?;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('${p['memberName']} · ${tr(lang, 'موبايل', 'phone')} …${p['memberPhoneEnd']}', style: theme.textTheme.titleMedium)),
            Chip(label: Text(parcelStatusName(status, lang))),
          ]),
          for (final i in p['items'] as List) Text('${(i as Map)['quantity']} × ${i['title']}'),
          Text(
            [
              tr(lang, 'من ${p['sellerName']}', 'From ${p['sellerName']}'),
              p['branchName'] as String,
              if (p['tracking'] != null) '${tr(lang, 'تتبع', 'Tracking')}: ${p['tracking']}',
              if (arrived != null) tr(lang, 'وصل ${df.format(arrived)}', 'Arrived ${df.format(arrived)}'),
              if (share != null && share > 0) tr(lang, 'نصيب الجيم ${egp(share, lang)}', 'Gym share ${egp(share, lang)}'),
            ].join(' · '),
            style: theme.textTheme.bodySmall,
          ),
          if (p['locked'] == true && status == 'at_gym')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                tr(lang, 'اتكتب كود غلط كذا مرة. خلي العضو يطلب كود جديد من الأبلكيشن.', 'Too many wrong codes. Ask the member to get a new code in the app.'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (status == 'paid' || status == 'preparing' || status == 'shipped' || status == 'at_gym')
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: status == 'at_gym'
                  ? FilledButton.icon(onPressed: _busy ? null : _collect, icon: const Icon(Icons.how_to_reg), label: Text(tr(lang, 'سلّم للعضو', 'Hand over')))
                  : OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(
                                () => ref.read(apiProvider).post('/gyms/${widget.gym.id}/pickup/parcels/${p['id']}/arrived'),
                                tr(lang, 'اتسجّل، والعضو جاله إشعار', 'Received; the member was notified'),
                              ),
                      icon: const Icon(Icons.inventory_2_outlined),
                      label: Text(tr(lang, 'وصل الجيم', 'Received')),
                    ),
            ),
        ]),
      ),
    );
  }
}

class PickupSettingsScreen extends ConsumerWidget {
  const PickupSettingsScreen({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _edit(BuildContext context, WidgetRef ref, Map<String, dynamic> point) async {
    final lang = ref.read(langProvider);
    final cap = TextEditingController(text: '${point['capacity']}'), note = TextEditingController(text: point['note'] as String);
    var enabled = point['enabled'] as bool;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, set) => AlertDialog(
          title: Text(point['branchName'] as String),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: enabled,
              onChanged: (v) => set(() => enabled = v),
              title: Text(tr(lang, 'الفرع بيستلم طلبات الأعضاء', 'This branch takes member parcels')),
            ),
            TextField(
              controller: cap,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr(lang, 'أقصى عدد طلبات في نفس الوقت', 'Most parcels at once')),
            ),
            TextField(
              controller: note,
              maxLength: 200,
              decoration: InputDecoration(labelText: tr(lang, 'ملحوظة للأعضاء', 'Note for members'), hintText: tr(lang, 'من الريسبشن، من 10 الصبح لـ 10 بالليل', 'At reception, 10 am to 10 pm')),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(apiProvider).put('/gyms/${gym.id}/pickup/${point['branchId']}', {
        'enabled': enabled, 'capacity': (int.tryParse(cap.text.trim()) ?? 30).clamp(1, 1000), 'note': note.text.trim(),
      });
      ref.invalidate(pickupSummaryProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'استلام الطلبات في الجيم', 'Gym pickup'))),
      body: AsyncView(
        ref.watch(pickupSummaryProvider(gym.id)),
        onRetry: () => ref.invalidate(pickupSummaryProvider(gym.id)),
        builder: (s) => ListView(padding: const EdgeInsets.all(16), children: [
          Text(
            tr(
              lang,
              'الأعضاء بيطلبوا مكملات من متجر GymMate ويستلموها هنا. الجيم بياخد ${s['sharePercent']}% من تمن المنتجات في كل طلب يتسلّم عنده، من غير ما يشتري بضاعة.',
              'Members order supplements in the GymMate shop and collect them here. The gym earns ${s['sharePercent']}% of the goods on every order it hands over, without buying stock.',
            ),
          ),
          if (s['verified'] != true)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(tr(lang, 'لازم GymMate يوثّق الجيم الأول.', 'GymMate has to verify the gym first.'), style: TextStyle(color: theme.colorScheme.error)),
            ),
          if (s['earnedTotal'] != null) ...[
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: _Stat(label: tr(lang, 'آخر 30 يوم', 'Last 30 days'), value: egp(s['earned30d'] as num, lang))),
              Expanded(child: _Stat(label: tr(lang, 'الإجمالي', 'All time'), value: egp(s['earnedTotal'] as num, lang))),
            ]),
          ],
          SectionTitle(tr(lang, 'الفروع', 'Branches')),
          for (final p in s['points'] as List)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon((p as Map)['enabled'] == true ? Icons.check_circle : Icons.circle_outlined, color: p['enabled'] == true ? theme.colorScheme.primary : null),
              title: Text(p['branchName'] as String),
              subtitle: Text(
                p['enabled'] == true
                    ? tr(lang, '${p['open']} من ${p['capacity']} طلب', '${p['open']} of ${p['capacity']} parcels')
                    : tr(lang, 'مقفول', 'Off'),
              ),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => _edit(context, ref, Map<String, dynamic>.from(p)),
            ),
        ]),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});
  final String label, value;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Text(value, style: Theme.of(context).textTheme.titleLarge),
      ]);
}
