import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../payments/payments.dart' show egp;
import '../state.dart';
import '../ui.dart';

/// Financial simulation for GymMate's management: change the assumptions and
/// see monthly GMV, revenue by source, partner earnings and margins.

typedef _Json = Map<String, dynamic>;

final simulationProvider = FutureProvider.autoDispose<_Json>((ref) async => await ref.watch(apiProvider).get('/admin/simulation') as _Json);

/// The inputs, in groups. Rates are edited as percentages.
const _groups = <(String, String, List<(String, String, String, bool)>)>[
  (
    'الشبكة',
    'Network',
    [
      ('gyms', 'عدد الجيمات', 'Gyms', false),
      ('membersPerGym', 'أعضاء لكل جيم', 'Members per gym', false),
      ('activationRate', 'نسبة اللي بيستخدموا التطبيق %', 'Using the app %', true),
      ('saasPricePerGym', 'اشتراك الجيم الشهري', 'Monthly gym subscription', false),
    ],
  ),
  ('Premium', 'Premium', [('premiumConversion', 'نسبة المشتركين %', 'Subscribers %', true), ('premiumPrice', 'السعر الشهري', 'Monthly price', false)]),
  (
    'الكوتشات أونلاين',
    'Online coaching',
    [
      ('coachingConversion', 'نسبة اللي بيشتركوا في الشهر %', 'Buying per month %', true),
      ('avgCoachingValue', 'متوسط قيمة الاشتراك', 'Average package', false),
      ('coachCommission', 'عمولة GymMate %', 'GymMate commission %', true),
      ('coachGymShare', 'نصيب الجيم المرشِّح %', 'Referring gym share %', true),
      ('coachReferredShare', 'نسبة المبيعات اللي جاية من جيم %', 'Sales via a gym %', true),
    ],
  ),
  (
    'المكملات',
    'Supplements',
    [
      ('marketplaceBuyerRate', 'نسبة اللي بيطلبوا في الشهر %', 'Ordering per month %', true),
      ('avgOrderValue', 'متوسط الأوردر', 'Average order', false),
      ('shopCommission', 'عمولة GymMate %', 'GymMate commission %', true),
      ('pickupShare', 'نصيب جيم الاستلام %', 'Pickup gym share %', true),
      ('pickupRate', 'نسبة الاستلام من الجيم %', 'Picked up at a gym %', true),
    ],
  ),
  (
    'GymMate Pass',
    'GymMate Pass',
    [
      ('passSubscribers', 'المشتركين', 'Subscribers', false),
      ('passPrice', 'سعر الباس', 'Pass price', false),
      ('passVisitsPerSubscriber', 'زيارات لكل مشترك في الشهر', 'Visits per subscriber a month', false),
      ('passPayoutPerVisit', 'اللي بياخده الجيم في الزيارة', 'Gym payout per visit', false),
    ],
  ),
  (
    'التكاليف',
    'Costs',
    [
      ('aiCostPerActiveMember', 'تكلفة الـ AI لكل عضو نشط', 'AI cost per active member', false),
      ('paymentFeeRate', 'رسوم الدفع الإلكتروني %', 'Payment fees %', true),
      ('supportCostPerGym', 'تكلفة الدعم لكل جيم', 'Support cost per gym', false),
      ('infraCostMonthly', 'السيرفرات والخدمات في الشهر', 'Infrastructure per month', false),
    ],
  ),
];

class SimulationScreen extends ConsumerStatefulWidget {
  const SimulationScreen({super.key});
  @override
  ConsumerState<SimulationScreen> createState() => _SimulationScreenState();
}

class _SimulationScreenState extends ConsumerState<SimulationScreen> {
  final _ctl = <String, TextEditingController>{};
  _Json? _result;
  bool _busy = false;

  bool _isRate(String k) => _groups.expand((g) => g.$3).firstWhere((f) => f.$1 == k).$4;
  String _fmt(num v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);

  void _load(_Json inputs) {
    for (final e in inputs.entries) {
      final v = e.value as num;
      (_ctl[e.key] ??= TextEditingController()).text = _fmt(_isRate(e.key) ? v * 100 : v);
    }
  }

  _Json _inputs() => {
    for (final f in _groups.expand((g) => g.$3))
      f.$1: () {
        final v = double.tryParse(_ctl[f.$1]?.text.replaceAll(',', '.').trim() ?? '') ?? 0;
        if (f.$4) return v / 100;
        return f.$1 == 'gyms' || f.$1 == 'membersPerGym' || f.$1 == 'passSubscribers' ? v.round() : v;
      }(),
  };

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/admin/simulation/run', _inputs()) as _Json;
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save(String lang) async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'حفظ السيناريو', 'Save scenario')),
        content: TextField(
          controller: name,
          decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(apiProvider).post('/admin/simulation/scenarios', {'name': name.text.trim(), 'inputs': _inputs()});
      ref.invalidate(simulationProvider);
      if (mounted) toast(context, tr(lang, 'اتحفظ', 'Saved'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  void dispose() {
    for (final c in _ctl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _row(String label, num v, String lang, {bool money = true, bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null),
        ),
        Text(money ? egp(v, lang) : _fmt(v), style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return AsyncView(
      ref.watch(simulationProvider),
      onRetry: () => ref.invalidate(simulationProvider),
      builder: (data) {
        if (_ctl.isEmpty) {
          _load(data['defaults'] as _Json);
          _result = data['result'] as _Json;
        }
        final r = _result!;
        final src = r['revenueBySource'] as _Json, costs = r['costs'] as _Json, partners = r['partners'] as _Json;
        final last = data['last30Days'] as _Json;
        final scenarios = [for (final s in data['scenarios'] as List) s as _Json];
        String pct(Object? v) => v == null ? '—' : '$v%';
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Card(
              color: theme.colorScheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  tr(
                    lang,
                    'الأرقام دي سيناريو مبني على افتراضاتك، مش توقع مضمون. البداية من أرقام المنصة في آخر 30 يوم، والتكاليف اللي المنصة متعرفهاش بتبدأ بصفر.',
                    'These are what-ifs built on your assumptions, not a forecast. Starting values come from the last 30 days; costs the platform can\'t know start at 0.',
                  ),
                ),
              ),
            ),
            Text(
              tr(
                lang,
                'آخر 30 يوم: ${last['activeGyms']} جيم · ${last['activeMembers']} عضو · ${last['membersWithApp']} على التطبيق · ${last['premiumMembers']} Premium · ${last['passHolders']} باس',
                'Last 30 days: ${last['activeGyms']} gyms · ${last['activeMembers']} members · ${last['membersWithApp']} on the app · ${last['premiumMembers']} Premium · ${last['passHolders']} pass',
              ),
              style: theme.textTheme.bodySmall,
            ),
            SectionTitle(tr(lang, 'النتيجة الشهرية', 'Monthly result')),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    _row(tr(lang, 'الأعضاء النشطين', 'Active members'), r['activeMembers'] as num, lang, money: false),
                    _row(tr(lang, 'إجمالي اللي بيدفعه العملا (GMV)', 'Customers pay (GMV)'), r['gmv'] as num, lang),
                    _row(tr(lang, 'إيراد GymMate', 'GymMate revenue'), r['revenue'] as num, lang, bold: true),
                    _row(tr(lang, '· اشتراكات الجيمات', '· Gym subscriptions'), src['saas'] as num, lang),
                    _row('· Premium', src['premium'] as num, lang),
                    _row(tr(lang, '· عمولة الكوتشات', '· Coaching commission'), src['coaching'] as num, lang),
                    _row(tr(lang, '· عمولة المكملات', '· Supplements commission'), src['marketplace'] as num, lang),
                    _row('· GymMate Pass', src['pass'] as num, lang),
                    const Divider(),
                    _row(tr(lang, 'رسوم الدفع', 'Payment fees'), costs['paymentFees'] as num, lang),
                    _row(tr(lang, 'الـ AI', 'AI'), costs['ai'] as num, lang),
                    _row(tr(lang, 'السيرفرات', 'Infrastructure'), costs['infrastructure'] as num, lang),
                    _row(tr(lang, 'إجمالي الربح (${pct(r['grossMarginPct'])})', 'Gross profit (${pct(r['grossMarginPct'])})'), r['grossProfit'] as num, lang, bold: true),
                    _row(tr(lang, 'الدعم', 'Support'), costs['support'] as num, lang),
                    _row(tr(lang, 'هامش المساهمة (${pct(r['contributionMarginPct'])})', 'Contribution (${pct(r['contributionMarginPct'])})'), r['contribution'] as num, lang, bold: true),
                    const Divider(),
                    _row(tr(lang, 'الجيمات بتكسب (كلهم)', 'Gyms earn (all)'), partners['gymsTotal'] as num, lang),
                    _row(tr(lang, 'الجيم الواحد في المتوسط', 'Per gym on average'), partners['perGym'] as num, lang),
                    _row(tr(lang, 'الكوتشات بياخدوا', 'Coaches receive'), partners['coachesNet'] as num, lang),
                    _row(tr(lang, 'المتاجر بتاخد', 'Merchants receive'), partners['merchantsNet'] as num, lang),
                    _row(tr(lang, 'إيراد السنة', 'Yearly revenue'), r['annualRevenue'] as num, lang),
                  ],
                ),
              ),
            ),
            for (final g in _groups) ...[
              SectionTitle(tr(lang, g.$1, g.$2)),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final f in g.$3)
                    SizedBox(
                      width: 170,
                      child: TextField(
                        controller: _ctl[f.$1] ??= TextEditingController(text: '0'),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: tr(lang, f.$2, f.$3), isDense: true),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(onPressed: _busy ? null : _run, icon: const Icon(Icons.calculate_outlined), label: Text(tr(lang, 'احسب', 'Calculate'))),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(onPressed: () => _save(lang), icon: const Icon(Icons.save_outlined), label: Text(tr(lang, 'حفظ', 'Save'))),
              ],
            ),
            if (scenarios.isNotEmpty) SectionTitle(tr(lang, 'السيناريوهات المحفوظة', 'Saved scenarios')),
            for (final s in scenarios)
              Card(
                child: ListTile(
                  title: Text(s['name'] as String),
                  onTap: () {
                    setState(() => _load(s['inputs'] as _Json));
                    _run();
                  },
                  trailing: IconButton(
                    tooltip: tr(lang, 'مسح', 'Delete'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      try {
                        await ref.read(apiProvider).delete('/admin/simulation/scenarios/${s['id']}');
                        ref.invalidate(simulationProvider);
                      } catch (e) {
                        if (context.mounted) showError(context, ref, e);
                      }
                    },
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
