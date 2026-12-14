import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import 'gym_dashboard.dart';
import 'my_gym_screen.dart';

/// One member at the desk: membership actions, history, visits and payments.
class MemberDetail extends ConsumerWidget {
  const MemberDetail({super.key, required this.gym, required this.memberId});
  final GymInfo gym;
  final String memberId;

  ({String gymId, String memberId}) get _key => (gymId: gym.id, memberId: memberId);

  Future<void> _run(BuildContext context, WidgetRef ref, Future<void> Function() f) async {
    try {
      await f();
      ref.invalidate(gymMemberProvider(_key));
      ref.invalidate(gymMembersProvider);
      ref.invalidate(gymReportProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<String?> _ask(BuildContext context, String lang, String title, {String? hint, TextInputType? type, String initial = ''}) async {
    final ctl = TextEditingController(text: initial);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, autofocus: true, keyboardType: type, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'تأكيد', 'Confirm'))),
        ],
      ),
    );
    ctl.dispose();
    return v;
  }

  Future<void> _sell(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final plans = await ref.read(plansProvider(gym.id).future);
    if (!context.mounted) return;
    final plan = await showModalBottomSheet<Plan>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(tr(lang, 'اختار الباقة', 'Choose a plan'), style: Theme.of(ctx).textTheme.titleMedium)),
          for (final p in plans)
            ListTile(title: Text(p.name(lang)), subtitle: Text(tr(lang, '${p.durationDays} يوم', '${p.durationDays} days')), trailing: Text(money(p.price, gym.currency)), onTap: () => Navigator.pop(ctx, p)),
        ]),
      ),
    );
    if (plan == null || !context.mounted) return;
    final paid = await _ask(context, lang, tr(lang, 'المدفوع (كاش)', 'Paid now (cash)'), type: TextInputType.number, initial: plan.price.toStringAsFixed(0));
    if (paid == null) return;
    if (!context.mounted) return;
    await _run(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/members/$memberId/memberships', {
          'planId': plan.id,
          'amountPaid': double.tryParse(paid) ?? 0,
          'method': 'cash',
        }));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    final base = '/gyms/${gym.id}/memberships';
    final dt = DateFormat.yMMMd(lang).add_Hm();
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'العضو', 'Member'))),
      body: AsyncView(
        ref.watch(gymMemberProvider(_key)),
        onRetry: () => ref.invalidate(gymMemberProvider(_key)),
        builder: (m) {
          final cur = m.current;
          final theme = Theme.of(context);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(m.fullName, style: theme.textTheme.headlineSmall),
            if (m.phone != null) Text(m.phone!, textDirection: TextDirection.ltr),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.vpn_key_outlined),
                title: Text(m.joinCode, style: theme.textTheme.titleLarge?.copyWith(letterSpacing: 3)),
                subtitle: Text(m.linked
                    ? tr(lang, 'مربوط بالأبلكيشن ✔', 'Linked to the app ✔')
                    : tr(lang, 'العضو يكتب الكود ده في الأبلكيشن عشان يربط اشتراكه', 'The member types this code in the app to link their membership')),
                trailing: IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: m.joinCode));
                    toast(context, tr(lang, 'اتنسخ', 'Copied'));
                  },
                ),
              ),
            ),
            SectionTitle(tr(lang, 'الاشتراك', 'Membership')),
            if (cur == null)
              Text(tr(lang, 'مفيش اشتراك', 'No membership'))
            else
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(cur.planName(lang), style: theme.textTheme.titleMedium)),
                      Chip(label: Text(membershipStatusName(cur.status, lang)), backgroundColor: membershipStatusColor(cur.status, theme.colorScheme).withValues(alpha: 0.2)),
                    ]),
                    Text('${cur.startsOn} → ${cur.endsOn}'),
                    if (cur.status == 'active') Text(tr(lang, 'فاضل ${cur.daysLeft} يوم', '${cur.daysLeft} days left')),
                    if (cur.visitLimit != null) Text(tr(lang, 'زيارات ${cur.visitsUsed}/${cur.visitLimit}', 'Visits ${cur.visitsUsed}/${cur.visitLimit}')),
                    if (cur.due > 0) Text(tr(lang, 'باقي عليه ${money(cur.due, gym.currency)}', 'Still owes ${money(cur.due, gym.currency)}'), style: TextStyle(color: theme.colorScheme.error)),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      if (cur.due > 0 && !['cancelled', 'expired'].contains(cur.status))
                        FilledButton.tonal(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'دفع', 'Payment'), type: TextInputType.number, initial: cur.due.toStringAsFixed(0));
                            if (v != null && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/payments', {'amount': double.tryParse(v) ?? 0, 'method': 'cash'}));
                          },
                          child: Text(tr(lang, 'تسجيل دفع', 'Record payment')),
                        ),
                      if (cur.status == 'active' && cur.freezeDaysLeft > 0)
                        OutlinedButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'تجميد كام يوم؟ (متاح ${cur.freezeDaysLeft})', 'Freeze for how many days? (${cur.freezeDaysLeft} left)'), type: TextInputType.number);
                            if (v != null && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/freeze', {'days': int.tryParse(v) ?? 0}));
                          },
                          child: Text(tr(lang, 'تجميد', 'Freeze')),
                        ),
                      if (cur.status == 'frozen')
                        OutlinedButton(onPressed: () => _run(context, ref, () => api.post('$base/${cur.id}/unfreeze')), child: Text(tr(lang, 'فك التجميد', 'Unfreeze'))),
                      if (cur.status == 'suspended')
                        OutlinedButton(onPressed: () => _run(context, ref, () => api.post('$base/${cur.id}/reactivate', {'reason': ''})), child: Text(tr(lang, 'إعادة تفعيل', 'Reactivate'))),
                      if (['active', 'frozen'].contains(cur.status))
                        OutlinedButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'سبب الإيقاف', 'Reason for suspending'));
                            if (v != null && v.length >= 3 && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/suspend', {'reason': v}));
                          },
                          child: Text(tr(lang, 'إيقاف', 'Suspend')),
                        ),
                      if (['pending', 'active', 'frozen', 'suspended'].contains(cur.status))
                        TextButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'سبب الإلغاء', 'Reason for cancelling'));
                            if (v != null && v.length >= 3 && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/cancel', {'reason': v}));
                          },
                          child: Text(tr(lang, 'إلغاء الاشتراك', 'Cancel membership')),
                        ),
                    ]),
                  ]),
                ),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(onPressed: () => _sell(context, ref), icon: const Icon(Icons.autorenew), label: Text(cur == null ? tr(lang, 'بيع باقة', 'Sell a plan') : tr(lang, 'تجديد', 'Renew'))),
            if (m.memberships.length > 1) ...[
              SectionTitle(tr(lang, 'الاشتراكات السابقة', 'History')),
              for (final x in m.memberships.where((x) => x.id != cur?.id))
                ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(x.planName(lang)), subtitle: Text('${x.startsOn} → ${x.endsOn}'), trailing: Text(membershipStatusName(x.status, lang))),
            ],
            SectionTitle(tr(lang, 'آخر زيارات', 'Recent visits')),
            if (m.checkIns.isEmpty) Text(tr(lang, 'مفيش زيارات', 'No visits')),
            for (final c in m.checkIns.take(10))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(c['result'] == 'ok' ? Icons.check_circle_outline : Icons.block, size: 18),
                title: Text(dt.format(DateTime.parse(c['at'] as String).toLocal())),
                trailing: Text(checkInResultText(c['result'] as String, lang), style: theme.textTheme.bodySmall),
              ),
            if (m.payments != null) ...[
              SectionTitle(tr(lang, 'المدفوعات', 'Payments')),
              for (final p in m.payments!)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(money(p['amount'] as num, gym.currency)),
                  subtitle: Text(dt.format(DateTime.parse(p['at'] as String).toLocal())),
                  trailing: Text(p['method'] as String),
                ),
            ],
          ]);
        },
      ),
    );
  }
}
