import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../challenges/challenges.dart' show OwnerChallengesScreen;
import '../payments/payments.dart' show egp;
import '../state.dart';
import '../theme.dart' show Pill;
import '../ui.dart';

/// Corporate wellness: a company pays GymMate Pass seats for its employees.
/// Employees accept an invitation; managers invite people and see totals only;
/// GymMate admins set up the company, its contract and invoices.

typedef _Json = Map<String, dynamic>;

final myCorporateProvider = FutureProvider.autoDispose<_Json>((ref) async => await ref.watch(apiProvider).get('/me/corporate') as _Json);
final companyProvider = FutureProvider.autoDispose.family<_Json, String>((ref, id) async => await ref.watch(apiProvider).get('/corporate/$id') as _Json);
final adminCompaniesProvider = FutureProvider.autoDispose<_Json>((ref) async => await ref.watch(apiProvider).get('/admin/corporate') as _Json);

List<_Json> _list(Object? v) => [for (final x in (v as List? ?? const [])) x as _Json];

Future<bool> _run(BuildContext context, WidgetRef ref, Future<void> Function() f, String done) async {
  try {
    await f();
    if (context.mounted) toast(context, done);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

String _status(String s, String lang) => switch (s) {
  'invited' => tr(lang, 'مستني يقبل', 'Invited'),
  'active' => tr(lang, 'مفعّل', 'Active'),
  'due' => tr(lang, 'مستحقة', 'Due'),
  'paid' => tr(lang, 'مدفوعة', 'Paid'),
  'paused' => tr(lang, 'متوقفة', 'Paused'),
  'ended' => tr(lang, 'منتهية', 'Ended'),
  'cancelled' => tr(lang, 'ملغي', 'Cancelled'),
  _ => s,
};

/// Company invitations, shown on the pass screen. Nothing when there are none.
class CorporateInvitations extends ConsumerWidget {
  const CorporateInvitations({super.key, this.onChanged});
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final invites = _list(ref.watch(myCorporateProvider).value?['invitations']);
    if (invites.isEmpty) return const SizedBox.shrink();
    Future<void> answer(_Json i, bool accept) async {
      final ok = await _run(
        context,
        ref,
        () => ref.read(apiProvider).post('/me/corporate/invitations/${i['id']}', {'accept': accept}),
        accept ? tr(lang, 'اتضافت كريدت الشركة', 'Company credits added') : tr(lang, 'اترفضت الدعوة', 'Invitation declined'),
      );
      if (ok) {
        ref.invalidate(myCorporateProvider);
        onChanged?.call();
      }
    }

    return Column(
      children: [
        for (final i in invites)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(lang, '${i['companyName']} دعتك على GymMate Pass', '${i['companyName']} invited you to GymMate Pass'), style: Theme.of(context).textTheme.titleSmall),
                  if (i['creditsPerPeriod'] != null)
                    Text(tr(lang, '${i['creditsPerPeriod']} كريدت كل ${i['periodDays']} يوم على حساب الشركة', '${i['creditsPerPeriod']} credits every ${i['periodDays']} days, paid by your company')),
                  Text(tr(lang, 'الشركة بتشوف أرقام إجمالية بس، مش زياراتك.', 'Your company sees totals only, never your visits.'), style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      FilledButton(onPressed: () => answer(i, true), child: Text(tr(lang, 'قبول', 'Accept'))),
                      const SizedBox(width: 8),
                      TextButton(onPressed: () => answer(i, false), child: Text(tr(lang, 'رفض', 'Decline'))),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Links to the companies the user manages, for the profile tab.
class CorporateManagerLinks extends ConsumerWidget {
  const CorporateManagerLinks({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final manages = _list(ref.watch(myCorporateProvider).value?['manages']);
    return Column(
      children: [
        for (final c in manages)
          Card(
            child: ListTile(
              leading: const Icon(Icons.apartment_outlined),
              title: Text(c['name'] as String),
              subtitle: Text(tr(lang, 'باقة الشركة: الموظفين والتقارير', 'Company pass: employees and reports')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CorporateScreen(id: c['id'] as String))),
            ),
          ),
      ],
    );
  }
}

/// A company's seats, totals, employees and invoices. Admin actions show when [admin] is true.
class CorporateScreen extends ConsumerWidget {
  const CorporateScreen({super.key, required this.id, this.admin = false});
  final String id;
  final bool admin;

  Future<void> _invite(BuildContext context, WidgetRef ref, String lang) async {
    final name = TextEditingController(), contact = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'دعوة موظف', 'Invite an employee')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name')),
            ),
            TextField(
              controller: contact,
              decoration: InputDecoration(labelText: tr(lang, 'الإيميل أو الموبايل (+20…)', 'Email or phone (+20…)')),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'دعوة', 'Invite'))),
        ],
      ),
    );
    final n = name.text.trim(), v = contact.text.trim();
    if (ok != true || !context.mounted) return;
    final e = {'fullName': n, if (v.contains('@')) 'email': v else 'phone': v};
    _Json? r;
    final done = await _run(
      context,
      ref,
      () async => r = await ref.read(apiProvider).post('/corporate/$id/employees', {
        'employees': [e],
      }) as _Json,
      tr(lang, 'اتبعتت الدعوة', 'Invitation sent'),
    );
    if (done && context.mounted) {
      final skipped = _list(r?['skipped']);
      if (skipped.isNotEmpty) toast(context, skipped.first['reason'] as String);
      ref.invalidate(companyProvider(id));
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, String lang, _Json e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'تشيل ${e['fullName']}؟', 'Remove ${e['fullName']}?')),
        content: Text(tr(lang, 'كريدت الشركة اللي فاضلاله هتقف من النهارده.', 'Their remaining company credits stop today.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'شيل', 'Remove'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    if (await _run(context, ref, () => ref.read(apiProvider).post('/corporate/$id/employees/${e['id']}/remove'), tr(lang, 'اتشال', 'Removed'))) {
      ref.invalidate(companyProvider(id));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return AsyncView(
      ref.watch(companyProvider(id)),
      onRetry: () => ref.invalidate(companyProvider(id)),
      builder: (c) {
        final account = c['account'] as _Json;
        final seats = c['seats'] as _Json, emp = c['employees'] as _Json, usage = c['usage'] as _Json;
        final contracts = _list(c['contracts']), invoices = _list(c['invoices']), people = _list(emp['items']);
        final hasContract = contracts.any((x) => x['current'] == true);
        return Scaffold(
          appBar: AppBar(title: Text(account['name'] as String)),
          floatingActionButton: !admin && hasContract && (seats['taken'] as num) < (seats['total'] as num)
              ? FloatingActionButton.extended(onPressed: () => _invite(context, ref, lang), icon: const Icon(Icons.person_add_alt), label: Text(tr(lang, 'دعوة موظف', 'Invite')))
              : null,
          body: RefreshIndicator(
            onRefresh: () async => ref.invalidate(companyProvider(id)),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tr(lang, 'المقاعد', 'Seats'), style: theme.textTheme.titleSmall),
                        Text('${seats['taken']} / ${seats['total']}', style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
                        Text(tr(lang, '${emp['active']} مفعّل · ${emp['invited']} مستني', '${emp['active']} active · ${emp['invited']} invited')),
                        if (!hasContract) Text(tr(lang, 'مفيش عقد شغال النهارده.', 'No contract is running today.'), style: TextStyle(color: theme.colorScheme.error)),
                      ],
                    ),
                  ),
                ),
                SectionTitle(tr(lang, 'الاستخدام', 'Usage')),
                if (usage['hidden'] == true)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.lock_outline),
                      title: Text(tr(lang, 'الأرقام بتظهر لما يبقى فيه 5 موظفين مفعّلين أو أكتر', 'Numbers show once 5 or more employees are active')),
                      subtitle: Text(tr(lang, 'عشان محدش يتعرف من زياراته.', "So no one's visits can be picked out.")),
                    ),
                  )
                else
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (usage['periodStart'] != null) Text(tr(lang, 'الفترة: ${usage['periodStart']} لـ ${usage['periodEnd']}', 'Period: ${usage['periodStart']} to ${usage['periodEnd']}')),
                          Text(tr(lang, 'زيارات الفترة: ${usage['visits'] ?? 0}', 'Visits this period: ${usage['visits'] ?? 0}')),
                          Text(tr(lang, 'موظفين اتمرنوا: ${usage['employeesVisited'] ?? 0}', 'Employees who trained: ${usage['employeesVisited'] ?? 0}')),
                          Text(tr(lang, 'الكريدت: ${usage['creditsUsed'] ?? 0} من ${usage['creditsGiven'] ?? 0}', 'Credits: ${usage['creditsUsed'] ?? 0} of ${usage['creditsGiven'] ?? 0}')),
                          Text(tr(lang, 'كل الزيارات: ${usage['allTimeVisits'] ?? 0}', 'All visits: ${usage['allTimeVisits'] ?? 0}')),
                          for (final g in _list(usage['byGym'])) Text('· ${g['gymName']}: ${g['visits']}'),
                        ],
                      ),
                    ),
                  ),
                if (!admin)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.emoji_events_outlined),
                    title: Text(tr(lang, 'تحديات الشركة', 'Company challenges')),
                    subtitle: Text(tr(lang, 'نافسوا مع بعض بالزيارات أو التمارين', 'Compete on visits or workouts')),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OwnerChallengesScreen(basePath: '/corporate/$id/challenges', forGym: false, forCompany: true))),
                  ),
                ),
              SectionTitle(tr(lang, 'الموظفين', 'Employees')),
                if (people.isEmpty) Text(tr(lang, 'لسه مفيش حد.', 'No one yet.')),
                for (final e in people)
                  Card(
                    child: ListTile(
                      title: Text(e['fullName'] as String),
                      subtitle: Text('${e['email'] ?? e['phone']} · ${_status(e['status'] as String, lang)}'),
                      trailing: IconButton(tooltip: tr(lang, 'شيل', 'Remove'), icon: const Icon(Icons.person_remove_outlined), onPressed: () => _remove(context, ref, lang, e)),
                    ),
                  ),
                SectionTitle(tr(lang, 'العقود', 'Contracts')),
                for (final k in contracts)
                  Card(
                    child: ListTile(
                      title: Text('${tr(lang, k['planNameAr'] as String, k['planNameEn'] as String)} · ${k['seats']} ${tr(lang, 'مقعد', 'seats')}'),
                      subtitle: Text(
                        tr(
                          lang,
                          '${k['startsOn']} لـ ${k['endsOn']} · ${k['creditsPerPeriod']} كريدت كل ${k['periodDays']} يوم · ${egp(k['pricePerSeat'] as num, lang)} للمقعد',
                          '${k['startsOn']} to ${k['endsOn']} · ${k['creditsPerPeriod']} credits every ${k['periodDays']} days · ${egp(k['pricePerSeat'] as num, lang)} a seat',
                        ),
                      ),
                      trailing: admin && k['status'] == 'active'
                          ? IconButton(
                              tooltip: tr(lang, 'فاتورة الفترة', 'Invoice this period'),
                              icon: const Icon(Icons.request_quote_outlined),
                              onPressed: () async {
                                if (await _run(
                                  context,
                                  ref,
                                  () => ref.read(apiProvider).post('/admin/corporate/contracts/${k['id']}/invoices', <String, dynamic>{}),
                                  tr(lang, 'الفاتورة اتعملت', 'Invoice issued'),
                                )) {
                                  ref.invalidate(companyProvider(id));
                                }
                              },
                            )
                          : Pill(_status(k['status'] as String, lang)),
                    ),
                  ),
                if (admin) _AdminActions(id: id, account: account),
                SectionTitle(tr(lang, 'الفواتير', 'Invoices')),
                if (invoices.isEmpty) Text(tr(lang, 'مفيش فواتير.', 'No invoices.')),
                for (final i in invoices)
                  Card(
                    child: ListTile(
                      title: Text('${egp(i['amount'] as num, lang)} · ${_status(i['status'] as String, lang)}'),
                      subtitle: Text(tr(lang, '${i['periodStart']} لـ ${i['periodEnd']} · الاستحقاق ${i['dueOn']}', '${i['periodStart']} to ${i['periodEnd']} · due ${i['dueOn']}')),
                      trailing: admin && i['status'] == 'due'
                          ? TextButton(
                              onPressed: () async {
                                if (await _run(
                                  context,
                                  ref,
                                  () => ref.read(apiProvider).post('/admin/corporate/invoices/${i['id']}/pay', {'method': 'bank_transfer'}),
                                  tr(lang, 'اتسجل الدفع', 'Payment recorded'),
                                )) {
                                  ref.invalidate(companyProvider(id));
                                }
                              },
                              child: Text(tr(lang, 'اتدفعت', 'Mark paid')),
                            )
                          : i['overdue'] == true
                          ? Pill(tr(lang, 'متأخرة', 'Overdue'))
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// GymMate admin: add a manager or contract, pause or end the company.
class _AdminActions extends ConsumerWidget {
  const _AdminActions({required this.id, required this.account});
  final String id;
  final _Json account;

  Future<void> _manager(BuildContext context, WidgetRef ref, String lang) async {
    final ctl = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'مسؤول من الشركة', 'Company manager')),
        content: TextField(
          controller: ctl,
          decoration: InputDecoration(labelText: tr(lang, 'إيميل أو موبايل حسابه على GymMate', 'Their GymMate email or phone')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(tr(lang, 'إضافة', 'Add'))),
        ],
      ),
    );
    if (v == null || v.isEmpty || !context.mounted) return;
    if (await _run(context, ref, () => ref.read(apiProvider).post('/admin/corporate/$id/managers', {if (v.contains('@')) 'email': v else 'phone': v}), tr(lang, 'اتضاف', 'Added'))) {
      ref.invalidate(companyProvider(id));
    }
  }

  Future<void> _contract(BuildContext context, WidgetRef ref, String lang) async {
    final plans = [
      for (final p in _list((await ref.read(apiProvider).get('/admin/pass') as _Json)['plans']))
        if (p['status'] == 'active') p,
    ];
    if (!context.mounted) return;
    if (plans.isEmpty) return toast(context, tr(lang, 'ضيف باقة باس الأول', 'Add a pass plan first'));
    var planId = plans.first['id'] as String;
    final today = DateTime.now();
    String d(DateTime x) => x.toIso8601String().substring(0, 10);
    final seats = TextEditingController(), price = TextEditingController(), starts = TextEditingController(text: d(today)), ends = TextEditingController(text: d(today.add(const Duration(days: 364))));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(tr(lang, 'عقد جديد', 'New contract')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: planId,
                  items: [for (final p in plans) DropdownMenuItem(value: p['id'] as String, child: Text('${tr(lang, p['nameAr'] as String, p['nameEn'] as String)} · ${p['credits']}'))],
                  onChanged: (v) => set(() => planId = v ?? planId),
                ),
                TextField(
                  controller: seats,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr(lang, 'عدد المقاعد', 'Seats')),
                ),
                TextField(
                  controller: price,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr(lang, 'سعر المقعد للفترة (ج.م)', 'Price per seat per period (EGP)')),
                ),
                TextField(
                  controller: starts,
                  decoration: InputDecoration(labelText: tr(lang, 'من (YYYY-MM-DD)', 'From (YYYY-MM-DD)')),
                ),
                TextField(
                  controller: ends,
                  decoration: InputDecoration(labelText: tr(lang, 'لحد (YYYY-MM-DD)', 'Until (YYYY-MM-DD)')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    final body = {
      'passPlanId': planId,
      'seats': int.tryParse(seats.text.trim()) ?? 0,
      'pricePerSeat': double.tryParse(price.text.trim()) ?? -1,
      'startsOn': starts.text.trim(),
      'endsOn': ends.text.trim(),
    };
    if (ok != true || !context.mounted) return;
    if (await _run(context, ref, () => ref.read(apiProvider).post('/admin/corporate/$id/contracts', body), tr(lang, 'العقد اتضاف', 'Contract added'))) {
      ref.invalidate(companyProvider(id));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final status = account['status'] as String;
    Future<void> setStatus(String s) async {
      if (await _run(context, ref, () => ref.read(apiProvider).patch('/admin/corporate/$id', {'status': s}), tr(lang, 'اتحدث', 'Updated'))) {
        ref.invalidate(companyProvider(id));
        ref.invalidate(adminCompaniesProvider);
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(onPressed: () => _manager(context, ref, lang), icon: const Icon(Icons.manage_accounts_outlined), label: Text(tr(lang, 'مسؤول', 'Manager'))),
          OutlinedButton.icon(onPressed: () => _contract(context, ref, lang), icon: const Icon(Icons.post_add), label: Text(tr(lang, 'عقد', 'Contract'))),
          if (status == 'active') OutlinedButton(onPressed: () => setStatus('paused'), child: Text(tr(lang, 'إيقاف', 'Pause'))),
          if (status == 'paused') OutlinedButton(onPressed: () => setStatus('active'), child: Text(tr(lang, 'تشغيل', 'Resume'))),
          if (status != 'ended') OutlinedButton(onPressed: () => setStatus('ended'), child: Text(tr(lang, 'إنهاء', 'End'))),
        ],
      ),
    );
  }
}

/// GymMate admin: every company with seats and what it owes.
class AdminCompanies extends ConsumerWidget {
  const AdminCompanies({super.key});

  Future<void> _add(BuildContext context, WidgetRef ref, String lang) async {
    final name = TextEditingController(), contact = TextEditingController(), email = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr(lang, 'شركة جديدة', 'New company')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: InputDecoration(labelText: tr(lang, 'اسم الشركة', 'Company name')),
            ),
            TextField(
              controller: contact,
              decoration: InputDecoration(labelText: tr(lang, 'اسم المسؤول', 'Contact name')),
            ),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(labelText: tr(lang, 'إيميل المسؤول', 'Contact email')),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    final body = {'name': name.text.trim(), 'contactName': contact.text.trim(), if (email.text.trim().isNotEmpty) 'contactEmail': email.text.trim()};
    if (ok != true || !context.mounted) return;
    if (await _run(context, ref, () => ref.read(apiProvider).post('/admin/corporate', body), tr(lang, 'الشركة اتضافت', 'Company added'))) ref.invalidate(adminCompaniesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(adminCompaniesProvider),
      onRetry: () => ref.invalidate(adminCompaniesProvider),
      builder: (r) {
        final items = _list(r['items']);
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            SectionTitle(
              tr(lang, 'الشركات', 'Companies'),
              trailing: TextButton.icon(onPressed: () => _add(context, ref, lang), icon: const Icon(Icons.add), label: Text(tr(lang, 'شركة', 'Company'))),
            ),
            if (items.isEmpty) Text(tr(lang, 'لسه مفيش شركات.', 'No companies yet.')),
            for (final c in items)
              Card(
                child: ListTile(
                  title: Text(c['name'] as String),
                  subtitle: Text(
                    tr(
                      lang,
                      '${c['activeEmployees']} مفعّل من ${c['seats']} مقعد · عليها ${egp(c['unpaid'] as num, lang)}',
                      '${c['activeEmployees']} active of ${c['seats']} seats · owes ${egp(c['unpaid'] as num, lang)}',
                    ),
                  ),
                  trailing: c['overdue'] == true ? Pill(tr(lang, 'متأخرة', 'Overdue')) : Pill(_status(c['status'] as String, lang)),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CorporateScreen(id: c['id'] as String, admin: true))),
                ),
              ),
          ],
        );
      },
    );
  }
}
