import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'gym_dashboard.dart' show money;

/// The gym's own GymMate subscription: priced by how many active members it has.

typedef _Json = Map<String, dynamic>;

final gymBillingProvider = FutureProvider.family<_Json, String>((ref, gymId) async => await ref.watch(apiProvider).get('/gyms/$gymId/billing') as _Json);

String _tierName(_Json t, String lang) => tr(lang, t['nameAr'] as String, t['nameEn'] as String);

String _tierRange(_Json t, String lang) {
  final max = t['maxActiveMembers'];
  return max == null ? tr(lang, 'أي عدد', 'Any size') : tr(lang, 'لحد $max عضو نشط', 'Up to $max active members');
}

int _daysTo(String date) {
  final d = DateTime.parse(date), now = DateTime.now();
  return DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
}

/// Shown on the owner's overview only when something needs them: the trial ending soon, or a bill to pay.
class BillingBanner extends ConsumerWidget {
  const BillingBanner({super.key, required this.gym});
  final GymInfo gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final b = ref.watch(gymBillingProvider(gym.id)).value;
    if (b == null) return const SizedBox.shrink();
    final status = b['status'] as String;
    final trialLeft = _daysTo(b['trialEndsOn'] as String);
    final String? text = switch (status) {
      'overdue' => tr(lang, 'اشتراك GymMate متأخر: ${money(b['unpaid'] as num, 'EGP')}', 'GymMate subscription overdue: ${money(b['unpaid'] as num, 'EGP')}'),
      'due' => tr(lang, 'فاتورة GymMate الشهر ده: ${money(b['unpaid'] as num, 'EGP')}', "This month's GymMate bill: ${money(b['unpaid'] as num, 'EGP')}"),
      'trial' when trialLeft <= 7 => tr(lang, 'الفترة المجانية فاضل فيها $trialLeft يوم', '$trialLeft days left in your free trial'),
      _ => null,
    };
    if (text == null) return const SizedBox.shrink();
    final color = status == 'overdue' ? Theme.of(context).colorScheme.error : GM.accent;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          leading: Icon(status == 'trial' ? Icons.hourglass_bottom : Icons.receipt_long, color: color),
          title: Text(text, style: const TextStyle(fontWeight: FontWeight.w700)),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => BillingScreen(gym: gym))),
        ),
      ),
    );
  }
}

class BillingScreen extends ConsumerWidget {
  const BillingScreen({super.key, required this.gym});
  final GymInfo gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'اشتراك GymMate', 'GymMate subscription'))),
      body: AsyncView(
        ref.watch(gymBillingProvider(gym.id)),
        onRetry: () => ref.invalidate(gymBillingProvider(gym.id)),
        builder: (b) {
          final status = b['status'] as String;
          final tier = b['tier'] as _Json?, next = b['nextTier'] as _Json?;
          final n = b['activeMembers'] as int;
          final invoices = [for (final i in b['invoices'] as List) i as _Json];
          final tiers = [for (final t in b['tiers'] as List) t as _Json];
          final trialLeft = _daysTo(b['trialEndsOn'] as String);
          final (label, color) = switch (status) {
            'trial' => (tr(lang, 'فترة مجانية: فاضل $trialLeft يوم', 'Free trial: $trialLeft days left'), GM.accent),
            'due' => (tr(lang, 'عليك فاتورة', 'You have a bill to pay'), Colors.orange),
            'overdue' => (tr(lang, 'فاتورة متأخرة', 'Overdue bill'), theme.colorScheme.error),
            _ => (tr(lang, 'الاشتراك شغال', 'Subscription active'), Colors.green),
          };
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(gymBillingProvider(gym.id)),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              Panel(
                border: color,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Pill(label, fg: color, bg: color.withValues(alpha: 0.15)),
                  const SizedBox(height: 12),
                  Text(tr(lang, '$n عضو نشط دلوقتي', '$n active members now'), style: theme.textTheme.titleLarge),
                  if (tier != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      tr(lang, 'شريحة ${_tierName(tier, lang)} · ${money(tier['monthlyPrice'] as num, 'EGP')} في الشهر', '${_tierName(tier, lang)} tier · ${money(tier['monthlyPrice'] as num, 'EGP')} a month'),
                      style: theme.textTheme.titleMedium,
                    ),
                    if (tier['maxActiveMembers'] != null) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(value: (n / (tier['maxActiveMembers'] as int)).clamp(0, 1).toDouble(), minHeight: 8, borderRadius: BorderRadius.circular(4)),
                      const SizedBox(height: 6),
                      Text(
                        next == null
                            ? _tierRange(tier, lang)
                            : tr(lang, 'فاضل ${(tier['maxActiveMembers'] as int) - n} عضو وتنتقل لشريحة ${_tierName(next, lang)}',
                                '${(tier['maxActiveMembers'] as int) - n} more members until the ${_tierName(next, lang)} tier'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  Text(
                    tr(lang, 'العضو النشط هو اللي عنده اشتراك شغال أو متجمد. الفاتورة بتطلع أول كل شهر على حسب العدد ساعتها.',
                        'An active member has a running or frozen membership. The bill is made at the start of each month from the count then.'),
                    style: theme.textTheme.bodySmall,
                  ),
                ]),
              ),
              if ((b['unpaid'] as num) > 0) ...[
                const SizedBox(height: 12),
                Panel(
                  child: Text(
                    tr(lang, 'للدفع: كلّم فريق GymMate (InstaPay أو تحويل أو كاش)، وهنسجّل الدفع ويوصلك إشعار.',
                        "To pay: contact the GymMate team (InstaPay, transfer or cash). We'll record it and you'll get a notification."),
                  ),
                ),
              ],
              SectionTitle(tr(lang, 'الفواتير', 'Invoices')),
              if (invoices.isEmpty) Text(tr(lang, 'لسه مفيش فواتير', 'No invoices yet'), style: theme.textTheme.bodyMedium),
              for (final i in invoices)
                Card(
                  child: ListTile(
                    title: Text('${i['month']} · ${money(i['amount'] as num, 'EGP')}'),
                    subtitle: Text(tr(lang, '${i['activeMembers']} عضو · شريحة ${i['tierNameAr']} · آخر ميعاد ${i['dueOn']}',
                        "${i['activeMembers']} members · ${i['tierNameEn']} · due ${i['dueOn']}")),
                    trailing: Builder(builder: (_) {
                      final c = i['status'] == 'paid' ? GM.good : (i['overdue'] == true ? theme.colorScheme.error : Colors.orange);
                      return Pill(
                        i['status'] == 'paid' ? tr(lang, 'اتدفعت', 'Paid') : (i['overdue'] == true ? tr(lang, 'متأخرة', 'Overdue') : tr(lang, 'مستحقة', 'Due')),
                        fg: c,
                        bg: c.withValues(alpha: 0.15),
                      );
                    }),
                  ),
                ),
              SectionTitle(tr(lang, 'الشرايح', 'Tiers')),
              for (final t in tiers)
                ListTile(
                  dense: true,
                  selected: tier != null && t['id'] == tier['id'],
                  leading: Icon(tier != null && t['id'] == tier['id'] ? Icons.radio_button_checked : Icons.radio_button_off),
                  title: Text(_tierName(t, lang)),
                  subtitle: Text(_tierRange(t, lang)),
                  trailing: Text(money(t['monthlyPrice'] as num, 'EGP'), style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
            ]),
          );
        },
      ),
    );
  }
}
