import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Alerts on referral and points patterns worth a second look. Nothing is
// blocked or taken back: a manager checks each one and marks it fine or fraud.

final gymRewardFlagsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/rewards/flags') as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});
final adminRewardFlagsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/admin/rewards/flags') as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});

String rewardFlagText(Map<String, dynamic> f, String lang) {
  final names = (f['members'] as List).map((m) => (m as Map)['name'] as String).toList();
  final first = names.isNotEmpty ? names.first : '';
  final second = names.length > 1 ? names[1] : '';
  final staff = (f['staff'] as Map?)?['name'] as String? ?? '';
  return switch (f['kind']) {
    'same_contact' => tr(lang, '$first جاب $second وليهم نفس رقم التليفون أو الرقم القومي', '$first referred $second, and they share a phone or national ID'),
    'mutual' => tr(lang, '$first و$second جابوا بعض', '$first and $second referred each other'),
    'burst' => tr(lang, '$first جاب ${f['count']} أصحاب في أسبوع واحد', '$first referred ${f['count']} friends in one week'),
    'ghost_friend' => tr(lang, '$first خد نقاط على $second، و$second ما جاش الجيم ولا مرة', '$first got points for $second, who has never come in'),
    'self_adjust' => tr(lang, '$staff ضاف ${f['points']} نقطة لعضويته هو', '$staff added ${f['points']} points to their own membership'),
    'self_referral' => tr(lang, '$staff سجّل نفسه إنه جاب $second', '$staff recorded themselves as the one who referred $second'),
    'staff_adjust' => tr(lang, '$staff ضاف ${f['points']} نقطة بإيده في شهر (${f['count']} مرة)', '$staff added ${f['points']} points by hand in a month (${f['count']} times)'),
    _ => '',
  };
}

class _FlagCard extends StatelessWidget {
  const _FlagCard({required this.f, required this.lang, required this.onReview, this.gymName});
  final Map<String, dynamic> f;
  final String lang;
  final String? gymName;
  final void Function(String outcome) onReview;

  @override
  Widget build(BuildContext context) {
    final review = f['review'] as Map?;
    final high = f['severity'] == 'high';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: high ? Theme.of(context).colorScheme.error : GM.warn, size: 20),
                const SizedBox(width: 6),
                Pill(high ? tr(lang, 'مهم', 'High') : tr(lang, 'متوسط', 'Medium')),
                if (gymName != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(gymName!, style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Text(rewardFlagText(f, lang)),
            const SizedBox(height: 6),
            if (review != null)
              Text(review['outcome'] == 'fraud' ? tr(lang, 'اتراجع: احتيال', 'Checked: fraud') : tr(lang, 'اتراجع: تمام', 'Checked: fine'), style: const TextStyle(fontSize: 13, color: GM.muted))
            else
              Row(
                children: [
                  OutlinedButton(onPressed: () => onReview('ok'), child: Text(tr(lang, 'تمام', 'Fine'))),
                  const SizedBox(width: 8),
                  TextButton(onPressed: () => onReview('fraud'), child: Text(tr(lang, 'احتيال', 'Fraud'))),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Gym managers: shown on the points settings screen.
class RewardFlagsSection extends ConsumerWidget {
  const RewardFlagsSection({super.key, required this.gymId});
  final String gymId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final items = ref.watch(gymRewardFlagsProvider(gymId)).value ?? const [];
    final open = items.where((f) => f['review'] == null).length;
    Future<void> review(Map<String, dynamic> f, String outcome) async {
      try {
        await ref.read(apiProvider).post('/gyms/$gymId/rewards/flags/review', {'key': f['key'], 'outcome': outcome});
        ref.invalidate(gymRewardFlagsProvider(gymId));
      } catch (e) {
        if (context.mounted) showError(context, ref, e);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(tr(lang, 'تنبيهات ($open)', 'Alerts ($open)')),
        Text(
          tr(lang, 'حاجات تستاهل تتراجع في الإحالات والنقاط. مفيش حاجة بتتوقف أو تتشال لوحدها.', 'Patterns in referrals and points worth checking. Nothing is blocked or taken back on its own.'),
          style: const TextStyle(fontSize: 13, color: GM.muted),
        ),
        if (items.isEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(tr(lang, 'مفيش تنبيهات.', 'No alerts.'))),
        for (final f in items) _FlagCard(f: f, lang: lang, onReview: (o) => review(f, o)),
      ],
    );
  }
}

/// GymMate staff: open alerts across every gym.
class AdminRewardFlags extends ConsumerWidget {
  const AdminRewardFlags({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(adminRewardFlagsProvider),
      onRetry: () => ref.invalidate(adminRewardFlagsProvider),
      builder: (items) => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SectionTitle(tr(lang, 'تنبيهات النقاط والإحالات', 'Points and referral alerts')),
          if (items.isEmpty) Text(tr(lang, 'مفيش تنبيهات مفتوحة.', 'No open alerts.')),
          for (final f in items)
            _FlagCard(
              f: f,
              lang: lang,
              gymName: f['gymName'] as String?,
              onReview: (o) async {
                try {
                  await ref.read(apiProvider).post('/admin/rewards/flags/review', {'gymId': f['gymId'], 'key': f['key'], 'outcome': o});
                  ref.invalidate(adminRewardFlagsProvider);
                } catch (e) {
                  if (context.mounted) showError(context, ref, e);
                }
              },
            ),
        ],
      ),
    );
  }
}
