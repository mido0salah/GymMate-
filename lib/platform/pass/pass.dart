import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../corporate/corporate.dart' show CorporateInvitations, myCorporateProvider;
import '../gym/my_gym_screen.dart' show ScanBranchScreen;
import '../payments/payments.dart' show buy, egp;
import '../state.dart';
import '../ui.dart';

/// GymMate Pass: monthly credits a member spends at partner gyms.

typedef _Json = Map<String, dynamic>;

final passProvider = FutureProvider.autoDispose<_Json>((ref) async => await ref.watch(apiProvider).get('/pass') as _Json);
final gymPassProvider = FutureProvider.autoDispose.family<_Json, String>((ref, gymId) async => await ref.watch(apiProvider).get('/gyms/$gymId/pass') as _Json);

List<_Json> _list(Object? v) => [for (final x in (v as List? ?? const [])) x as _Json];
String _when(Object? v, String lang) => v == null ? '' : DateFormat.MMMd(lang).add_Hm().format(DateTime.parse(v as String).toLocal());

/// The member's pass: credits, a scan button, plans to buy and partner gyms.
class PassScreen extends ConsumerWidget {
  const PassScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('GymMate Pass')),
      body: AsyncView(
        ref.watch(passProvider),
        onRetry: () => ref.invalidate(passProvider),
        builder: (p) {
          final credits = (p['creditsLeft'] as num).toInt();
          final passes = _list(p['passes']);
          final plans = _list(p['plans']);
          final gyms = _list(p['gyms']);
          final visits = _list(p['visits']);
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(passProvider);
              ref.invalidate(myCorporateProvider);
            },
            child: ListView(padding: const EdgeInsets.all(16), children: [
              CorporateInvitations(onChanged: () => ref.invalidate(passProvider)),
              Card(
                color: theme.colorScheme.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr(lang, 'رصيدك', 'Your credits'), style: theme.textTheme.titleSmall),
                    Text('$credits', style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w700)),
                    for (final s in passes)
                      Text(tr(lang, '${s['nameAr']}: ${s['creditsTotal'] - s['creditsUsed']} من ${s['creditsTotal']} لحد ${s['endsOn']}',
                          '${s['nameEn']}: ${s['creditsTotal'] - s['creditsUsed']} of ${s['creditsTotal']} until ${s['endsOn']}') +
                          (s['companyName'] == null ? '' : tr(lang, ' · على حساب ${s['companyName']}', ' · paid by ${s['companyName']}'))),
                    if (passes.isEmpty) Text(tr(lang, 'اشترك مرة واحدة واتمرن في أي جيم شريك.', 'One pass, train at any partner gym.')),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                      onPressed: credits == 0
                          ? null
                          : () async {
                              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ScanBranchScreen(path: '/me/pass/check-in')));
                              ref.invalidate(passProvider);
                            },
                      icon: const Icon(Icons.qr_code_scanner),
                      label: Text(tr(lang, 'امسح كود الجيم وادخل', 'Scan the gym code to enter')),
                    ),
                  ]),
                ),
              ),
              SectionTitle(tr(lang, 'الباقات', 'Plans')),
              if (plans.isEmpty) Text(tr(lang, 'الباقات هتنزل قريب.', 'Plans are coming soon.')),
              for (final pl in plans)
                Card(
                  child: ListTile(
                    title: Text(tr(lang, pl['nameAr'] as String, pl['nameEn'] as String)),
                    subtitle: Text(tr(lang, '${pl['credits']} كريدت لمدة ${pl['durationDays']} يوم', '${pl['credits']} credits for ${pl['durationDays']} days')),
                    trailing: FilledButton.tonal(
                      onPressed: () async {
                        final o = await buy(context, ref, kind: 'pass', itemId: pl['id'] as String);
                        if (o?.status == 'paid') ref.invalidate(passProvider);
                      },
                      child: Text(egp(pl['price'] as num, lang)),
                    ),
                  ),
                ),
              Text(tr(lang, 'الكريدت مش بيترحّل للشهر اللي بعده. زيارة واحدة في اليوم لكل جيم.', "Credits don't roll over. One visit a day per gym."), style: theme.textTheme.bodySmall),
              SectionTitle(tr(lang, 'الجيمات الشريكة', 'Partner gyms')),
              if (gyms.isEmpty) Text(tr(lang, 'لسه مفيش جيمات شريكة.', 'No partner gyms yet.')),
              for (final g in gyms)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.fitness_center),
                    title: Text(g['name'] as String),
                    subtitle: Text([
                      tr(lang, '${g['city']} · ${g['branches']} فرع', '${g['city']} · ${g['branches']} branches'),
                      if (g['accessFrom'] != null) tr(lang, 'من ${g['accessFrom']} لـ ${g['accessTo']}', '${g['accessFrom']}–${g['accessTo']}'),
                      if (g['closedToday'] == true) tr(lang, 'مقفول النهارده', 'Closed today')
                      else if (g['spotsLeftToday'] == 0) tr(lang, 'الأماكن خلصت النهارده', 'Full today')
                      else if (g['spotsLeftToday'] != null) tr(lang, 'فاضل ${g['spotsLeftToday']} مكان النهارده', '${g['spotsLeftToday']} spots left today'),
                    ].join(' · ')),
                    trailing: Text(tr(lang, '${g['creditsPerVisit']} كريدت', '${g['creditsPerVisit']} credits'), style: theme.textTheme.titleSmall),
                  ),
                ),
              if (visits.isNotEmpty) ...[
                SectionTitle(tr(lang, 'زياراتك', 'Your visits')),
                for (final v in visits)
                  ListTile(
                    dense: true,
                    title: Text('${v['gymName']} · ${v['branchName']}'),
                    subtitle: Text(_when(v['at'], lang)),
                    trailing: Text('−${v['credits']}'),
                  ),
              ],
            ]),
          );
        },
      ),
    );
  }
}

String passStatusName(String s, String lang) => switch (s) {
      'pending' => tr(lang, 'مستني موافقة GymMate', 'Waiting for GymMate'),
      'active' => tr(lang, 'شريك شغال', 'Active partner'),
      'paused' => tr(lang, 'متوقف', 'Paused'),
      'rejected' => tr(lang, 'اترفض', 'Rejected'),
      _ => s,
    };

/// The gym's side: ask to join, pause, and see pass visits and earnings.
class GymPassScreen extends ConsumerWidget {
  const GymPassScreen({super.key, required this.gymId});
  final String gymId;

  Future<void> _apply(BuildContext context, WidgetRef ref, _Json? partner) async {
    final lang = ref.read(langProvider);
    final payout = TextEditingController(text: partner == null ? '' : '${partner['requestedPayout']}');
    final note = TextEditingController(text: partner?['note'] as String? ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'انضم لـ GymMate Pass', 'Join GymMate Pass')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr(lang, 'أعضاء الباس هييجوا يتمرنوا عندك، وGymMate هيدفعلك مبلغ ثابت عن كل زيارة.', 'Pass members train at your gym and GymMate pays you a fixed amount per visit.')),
          TextField(controller: payout, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عايز كام عن الزيارة (جنيه)', 'Payout you want per visit (EGP)'))),
          TextField(controller: note, decoration: InputDecoration(labelText: tr(lang, 'ملاحظات (مواعيد، شروط)', 'Notes (hours, rules)'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'ابعت الطلب', 'Send'))),
        ],
      ),
    );
    final amount = double.tryParse(payout.text.trim());
    if (ok != true || amount == null || !context.mounted) return;
    try {
      await ref.read(apiProvider).put('/gyms/$gymId/pass', {'requestedPayout': amount, 'note': note.text.trim()});
      ref.invalidate(gymPassProvider(gymId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('GymMate Pass')),
      body: AsyncView(
        ref.watch(gymPassProvider(gymId)),
        onRetry: () => ref.invalidate(gymPassProvider(gymId)),
        builder: (r) {
          final partner = r['partner'] as _Json?;
          final status = partner?['status'] as String?;
          final stats = r['stats'] as _Json;
          final visits = _list(r['visits']);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(status == null ? tr(lang, 'مش مشترك', 'Not a partner') : passStatusName(status, lang), style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  if (status == null)
                    Text(tr(lang, 'خلي أعضاء GymMate Pass ييجوا يتمرنوا عندك في الأوقات الفاضية، وخد فلوس عن كل زيارة.', 'Let GymMate Pass members fill your quiet hours, and get paid for every visit.')),
                  if (partner != null && (status == 'active' || status == 'paused'))
                    Text(tr(lang, 'الزيارة بـ ${partner['creditsPerVisit']} كريدت، وليك ${egp(partner['payoutPerVisit'] as num, lang)} عن كل زيارة.',
                        'A visit costs ${partner['creditsPerVisit']} credits; you get ${egp(partner['payoutPerVisit'] as num, lang)} per visit.')),
                  if (partner != null && status == 'pending') Text(tr(lang, 'طلبت ${egp(partner['requestedPayout'] as num, lang)} عن الزيارة.', 'You asked for ${egp(partner['requestedPayout'] as num, lang)} per visit.')),
                  if (partner?['reviewNote'] != null) Text('${partner!['reviewNote']}', style: theme.textTheme.bodySmall),
                  if (r['verified'] != true) Text(tr(lang, 'لازم GymMate يوثّق الجيم الأول.', 'GymMate has to verify the gym first.'), style: TextStyle(color: theme.colorScheme.error)),
                  const SizedBox(height: 10),
                  if (status == 'active' || status == 'paused')
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr(lang, 'استقبل أعضاء الباس', 'Accept pass members')),
                      value: status == 'active',
                      onChanged: (v) async {
                        try {
                          await ref.read(apiProvider).put('/gyms/$gymId/pass', {'paused': !v});
                          ref.invalidate(gymPassProvider(gymId));
                        } catch (e) {
                          if (context.mounted) showError(context, ref, e);
                        }
                      },
                    )
                  else
                    FilledButton(
                      onPressed: r['verified'] == true ? () => _apply(context, ref, partner) : null,
                      child: Text(status == null ? tr(lang, 'اطلب الانضمام', 'Ask to join') : tr(lang, 'عدّل الطلب', 'Change the request')),
                    ),
                ]),
              ),
            ),
            if (partner != null && (status == 'active' || status == 'paused')) _Rules(gymId: gymId, partner: partner, blackouts: _list(r['blackouts'])),
            Row(children: [
              StatTile(tr(lang, 'زيارات النهارده', 'Visits today'), '${stats['visitsToday']}'),
              StatTile(tr(lang, 'زيارات 30 يوم', 'Visits, 30 days'), '${stats['visits30d']}'),
              StatTile(tr(lang, 'أرباح 30 يوم', 'Earned, 30 days'), egp(stats['earned30d'] as num, lang)),
            ]),
            Text(tr(lang, 'الأرباح بتنزل في محفظة الجيم مع مبيعات الأونلاين.', 'Earnings go to the gym wallet with online sales.'), style: theme.textTheme.bodySmall),
            SectionTitle(tr(lang, 'آخر الزيارات بالباس', 'Latest pass visits')),
            if (visits.isEmpty) Text(tr(lang, 'لسه مفيش زيارات.', 'No visits yet.')),
            for (final v in visits)
              ListTile(
                dense: true,
                leading: const Icon(Icons.confirmation_number_outlined),
                title: Text('${v['memberName']} · ${v['branchName']}'),
                subtitle: Text(_when(v['at'], lang)),
                trailing: (v['payout'] as num) > 0 ? Text(egp(v['payout'] as num, lang)) : null,
              ),
          ]);
        },
      ),
    );
  }
}

/// The gym's own pass rules: hours, a daily cap and closed dates.
class _Rules extends ConsumerStatefulWidget {
  const _Rules({required this.gymId, required this.partner, required this.blackouts});
  final String gymId;
  final _Json partner;
  final List<_Json> blackouts;
  @override
  ConsumerState<_Rules> createState() => _RulesState();
}

class _RulesState extends ConsumerState<_Rules> {
  late final _from = TextEditingController(text: widget.partner['accessFrom'] as String? ?? '');
  late final _to = TextEditingController(text: widget.partner['accessTo'] as String? ?? '');
  late final _cap = TextEditingController(text: widget.partner['dailyCapacity']?.toString() ?? '');

  @override
  void dispose() {
    for (final c in [_from, _to, _cap]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _call(Future<void> Function() f, String done) async {
    try {
      await f();
      ref.invalidate(gymPassProvider(widget.gymId));
      if (mounted) toast(context, done);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr(lang, 'قواعد الباس', 'Pass rules'), style: Theme.of(context).textTheme.titleMedium),
          Text(tr(lang, 'حدد الساعات اللي أعضاء الباس يقدروا ييجوا فيها (مثلاً الأوقات الهادية)، وأقصى عدد في اليوم. سيبها فاضية لو مفيش حد.',
              'Set the hours pass members may come (e.g. quiet hours) and the most a day. Leave empty for no limit.'), style: Theme.of(context).textTheme.bodySmall),
          Row(children: [
            Expanded(child: TextField(controller: _from, decoration: InputDecoration(labelText: tr(lang, 'من (HH:MM)', 'From (HH:MM)')))),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: _to, decoration: InputDecoration(labelText: tr(lang, 'لحد (HH:MM)', 'Until (HH:MM)')))),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: _cap, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أقصى عدد في اليوم', 'Most a day')))),
          ]),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () => _call(() => api.put('/gyms/${widget.gymId}/pass', {'rules': {'accessFrom': t(_from), 'accessTo': t(_to), 'dailyCapacity': int.tryParse(_cap.text.trim())}}),
                tr(lang, 'القواعد اتحفظت', 'Rules saved')),
            child: Text(tr(lang, 'حفظ القواعد', 'Save rules')),
          ),
          const Divider(),
          Row(children: [
            Expanded(child: Text(tr(lang, 'أيام مقفولة للباس', 'Days closed to the pass'), style: Theme.of(context).textTheme.titleSmall)),
            TextButton.icon(
              icon: const Icon(Icons.event_busy_outlined),
              label: Text(tr(lang, 'إضافة يوم', 'Add a day')),
              onPressed: () async {
                final now = DateTime.now();
                final d = await showDatePicker(context: context, firstDate: now, lastDate: now.add(const Duration(days: 365)), initialDate: now);
                if (d == null) return;
                await _call(() => api.post('/gyms/${widget.gymId}/pass/blackouts', {'date': d.toIso8601String().substring(0, 10)}), tr(lang, 'اليوم اتقفل', 'Day closed'));
              },
            ),
          ]),
          if (widget.blackouts.isEmpty) Text(tr(lang, 'مفيش.', 'None.')),
          for (final b in widget.blackouts)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${b['date']}${(b['reason'] as String).isEmpty ? '' : ' · ${b['reason']}'}'),
              trailing: IconButton(
                tooltip: tr(lang, 'افتحه', 'Open it'),
                icon: const Icon(Icons.close),
                onPressed: () => _call(() => api.delete('/gyms/${widget.gymId}/pass/blackouts/${b['date']}'), tr(lang, 'اليوم اتفتح', 'Day opened')),
              ),
            ),
        ]),
      ),
    );
  }
}
