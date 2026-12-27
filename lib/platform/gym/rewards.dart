import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../payments/payments.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'reward_flags.dart';

// Member rewards: points for visits and for bringing a friend, spent as a
// discount on renewal. The gym sets the values; the member sees their points
// and shares their code.

final myRewardsProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, memberId) async {
  return await ref.watch(apiProvider).get('/me/gyms/$memberId/rewards') as Map<String, dynamic>;
});
final gymRewardsProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/rewards') as Map<String, dynamic>;
});

String pointsKindName(String k, String lang) => switch (k) {
  'visit' => tr(lang, 'زيارة', 'Visit'),
  'referral' => tr(lang, 'صاحب اشترك', 'Friend joined'),
  'friend_bonus' => tr(lang, 'هدية ترحيب', 'Welcome gift'),
  'redeem' => tr(lang, 'خصم على اشتراك', 'Used on a plan'),
  _ => tr(lang, 'من الجيم', 'From the gym'),
};

class MyRewardsScreen extends ConsumerWidget {
  const MyRewardsScreen({super.key, required this.gym});
  final MyGym gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'نقاطي', 'My points'))),
      body: AsyncView(
        ref.watch(myRewardsProvider(gym.memberId)),
        onRetry: () => ref.invalidate(myRewardsProvider(gym.memberId)),
        builder: (d) {
          if (d['enabled'] != true) {
            return Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, '${d['gymName']} لسه مشغّلش النقاط.', "${d['gymName']} hasn't turned on points yet.")));
          }
          final rules = d['rules'] as Map;
          final friends = d['friends'] as Map;
          final history = (d['history'] as List).cast<Map<String, dynamic>>();
          final code = d['code'] as String;
          final invite = tr(
            lang,
            'تعالى اتمرن معايا في ${d['gymName']}! قول للريسبشن الكود ده: $code وهتاخد ${rules['friendPoints']} نقطة هدية.',
            'Come train with me at ${d['gymName']}! Give the front desk this code: $code and get ${rules['friendPoints']} bonus points.',
          );
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Panel(
                child: Column(
                  children: [
                    Text('${d['balance']}', style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w900)),
                    Text(tr(lang, 'نقطة = ${egp(d['worth'] as num, lang)} خصم على التجديد', 'points = ${egp(d['worth'] as num, lang)} off your renewal')),
                  ],
                ),
              ),
              SectionTitle(tr(lang, 'هات صاحبك', 'Bring a friend')),
              Text(
                tr(
                  lang,
                  'لما صاحبك يشترك بالكود بتاعك، انت تاخد ${rules['referrerPoints']} نقطة وهو ياخد ${rules['friendPoints']}.',
                  'When a friend joins with your code, you get ${rules['referrerPoints']} points and they get ${rules['friendPoints']}.',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(code, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: 4)),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: invite));
                      toast(context, tr(lang, 'اتنسخت الدعوة، ابعتها لصاحبك', 'Invite copied: send it to your friend'));
                    },
                    icon: const Icon(Icons.copy),
                    label: Text(tr(lang, 'انسخ الدعوة', 'Copy invite')),
                  ),
                ],
              ),
              Text(
                tr(lang, '${friends['joined']} اشتركوا · ${friends['waiting']} لسه مدفعوش', '${friends['joined']} joined · ${friends['waiting']} not paid yet'),
                style: const TextStyle(color: GM.muted),
              ),
              SectionTitle(tr(lang, 'بتكسب إزاي', 'How you earn')),
              Text(
                tr(
                  lang,
                  '${rules['pointsPerVisit']} نقطة كل يوم بتتمرن فيه. النقاط تدفع لحد ${rules['maxRedeemPct']}% من سعر الاشتراك، من ${rules['minRedeem']} نقطة.',
                  '${rules['pointsPerVisit']} points for each day you train. Points pay up to ${rules['maxRedeemPct']}% of a plan, from ${rules['minRedeem']} points.',
                ),
              ),
              if (history.isNotEmpty) SectionTitle(tr(lang, 'آخر الحركات', 'Recent')),
              for (final h in history)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(pointsKindName(h['kind'] as String, lang)),
                  subtitle: (h['note'] as String).isEmpty ? null : Text(h['note'] as String),
                  trailing: Text(
                    '${(h['points'] as int) > 0 ? '+' : ''}${h['points']}',
                    style: TextStyle(fontWeight: FontWeight.w800, color: (h['points'] as int) > 0 ? GM.good : GM.warn),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Gym: turn points on and set their values, with the last 30 days.
class RewardsSettingsScreen extends ConsumerStatefulWidget {
  const RewardsSettingsScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<RewardsSettingsScreen> createState() => _RewardsSettingsScreenState();
}

class _RewardsSettingsScreenState extends ConsumerState<RewardsSettingsScreen> {
  static const _fields = [
    ('pointsPerVisit', 'نقاط كل زيارة (مرة في اليوم)', 'Points per visit (once a day)'),
    ('referrerPoints', 'نقاط اللي جاب صاحبه', 'Points for the member who refers'),
    ('friendPoints', 'نقاط الصاحب الجديد', 'Points for the new friend'),
    ('pointValue', 'النقطة بكام جنيه', 'Money one point is worth'),
    ('maxRedeemPct', 'أقصى نسبة من السعر تتدفع بالنقاط %', 'Most of a price points can pay %'),
    ('minRedeem', 'أقل عدد نقاط يتصرف', 'Fewest points to use'),
  ];
  final _c = {for (final f in _fields) f.$1: TextEditingController()};
  bool? _enabled;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/gyms/${widget.gym.id}/rewards', {
        'enabled': _enabled ?? false,
        for (final f in _fields) f.$1: f.$1 == 'pointValue' ? double.tryParse(_c[f.$1]!.text.trim()) ?? 0 : int.tryParse(_c[f.$1]!.text.trim()) ?? 0,
      });
      ref.invalidate(gymRewardsProvider(widget.gym.id));
      if (mounted) toast(context, tr(lang, 'اتحفظ', 'Saved'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'النقاط والإحالات', 'Points and referrals'))),
      body: AsyncView(
        ref.watch(gymRewardsProvider(widget.gym.id)),
        onRetry: () => ref.invalidate(gymRewardsProvider(widget.gym.id)),
        builder: (d) {
          if (_enabled == null) {
            _enabled = d['enabled'] as bool;
            for (final f in _fields) {
              _c[f.$1]!.text = '${d[f.$1]}';
            }
          }
          final l = d['last30d'] as Map;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _enabled!,
                onChanged: (v) => setState(() => _enabled = v),
                title: Text(tr(lang, 'شغّل النقاط للأعضاء', 'Turn on points for members')),
                subtitle: Text(tr(lang, 'الأعضاء يكسبوا من الحضور ومن إنهم يجيبوا أصحابهم، ويصرفوها خصم على التجديد.', 'Members earn by training and by bringing friends, and spend it on renewals.')),
              ),
              for (final f in _fields)
                TextField(
                  controller: _c[f.$1],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: tr(lang, f.$2, f.$3)),
                ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
              SectionTitle(tr(lang, 'آخر 30 يوم', 'Last 30 days')),
              Text(tr(lang, 'أصحاب اشتركوا: ${l['referralsJoined']} · مستنيين: ${l['referralsWaiting']}', 'Friends joined: ${l['referralsJoined']} · waiting: ${l['referralsWaiting']}')),
              Text(tr(lang, 'نقاط اتكسبت: ${l['pointsEarned']} · اتصرفت: ${l['pointsSpent']}', 'Points earned: ${l['pointsEarned']} · spent: ${l['pointsSpent']}')),
              Text(tr(lang, 'خصم بالنقاط: ${egp(l['discountGiven'] as num, lang)}', 'Discount from points: ${egp(l['discountGiven'] as num, lang)}')),
              RewardFlagsSection(gymId: widget.gym.id),
            ],
          );
        },
      ),
    );
  }
}
