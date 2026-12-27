import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../payments/payments.dart';
import '../screens/coaching_tab.dart' show CoachDetailScreen;
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Comparing online coaches side by side, and gyms recommending coaches to
// their members (the gym earns a share of GymMate's commission when one of
// its members subscribes; the coach's payout doesn't change).

final recommendedCoachesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/recommended-coaches') as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});
final coachCompareProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, ids) async {
  final r = await ref.watch(apiProvider).get('/coaches/compare', query: {'ids': ids}) as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});
final gymCoachPartnersProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/coach-partners') as Map<String, dynamic>;
});
final myGymPartnersProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/gym-partners') as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});

/// Member: coaches their gym recommends, shown above the coach search.
class RecommendedCoachesSection extends ConsumerWidget {
  const RecommendedCoachesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final items = ref.watch(recommendedCoachesProvider).value ?? const [];
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(tr(lang, 'كوتشات جيمك بيرشّحهم', 'Coaches your gym recommends')),
        for (final r in items)
          Card(
            child: ListTile(
              leading: const Icon(Icons.verified_user_outlined, color: GM.good),
              title: Text((r['coach'] as Map)['displayName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(
                [
                  tr(lang, 'ترشيح ${r['gymName']}', 'Recommended by ${r['gymName']}'),
                  if ((r['note'] as String).isNotEmpty) r['note'] as String,
                  if (r['fromPrice'] != null) tr(lang, 'من ${egp(r['fromPrice'] as num, lang)}', 'From ${egp(r['fromPrice'] as num, lang)}'),
                ].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachDetailScreen(coach: CoachProfile(r['coach'] as Map<String, dynamic>)))),
            ),
          ),
      ],
    );
  }
}

/// Two to four coaches side by side: price per month, rating, experience, spots left.
class CoachCompareScreen extends ConsumerWidget {
  const CoachCompareScreen({super.key, required this.ids});
  final List<String> ids;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final key = ids.join(',');
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'قارن الكوتشات', 'Compare coaches'))),
      body: AsyncView(
        ref.watch(coachCompareProvider(key)),
        onRetry: () => ref.invalidate(coachCompareProvider(key)),
        builder: (items) {
          String? best(String k, {bool low = true}) {
            final vals = [
              for (final c in items)
                if (c[k] != null) c[k] as num,
            ];
            if (vals.length < 2) return null;
            final v = low ? vals.reduce((a, b) => a < b ? a : b) : vals.reduce((a, b) => a > b ? a : b);
            return items.firstWhere((c) => c[k] == v)['userId'] as String;
          }

          final cheapest = best('monthlyFrom'), topRated = best('ratingAvg', low: false), mostExp = best('yearsExperience', low: false);
          final rows = <(String, String Function(Map<String, dynamic>), String?)>[
            (tr(lang, 'السعر في الشهر', 'Per month'), (c) => c['monthlyFrom'] == null ? '-' : egp(c['monthlyFrom'] as num, lang), cheapest),
            (tr(lang, 'أرخص باقة', 'Cheapest package'), (c) => c['fromPrice'] == null ? '-' : egp(c['fromPrice'] as num, lang), null),
            (tr(lang, 'التقييم', 'Rating'), (c) => (c['ratingCount'] as int) == 0 ? tr(lang, 'لسه', 'None yet') : '${(c['ratingAvg'] as num).toStringAsFixed(1)} ★ (${c['ratingCount']})', topRated),
            (tr(lang, 'سنين الخبرة', 'Experience'), (c) => tr(lang, '${c['yearsExperience']} سنة', '${c['yearsExperience']} yrs'), mostExp),
            (tr(lang, 'شهادات معتمدة', 'Approved certificates'), (c) => '${(c['certifications'] as List).length}', null),
            (tr(lang, 'نتايج عملاء منشورة', 'Client results'), (c) => '${c['transformations']}', null),
            (tr(lang, 'أماكن فاضية', 'Spots left'), (c) => '${c['spotsLeft']}', null),
            (tr(lang, 'التخصص', 'Specialties'), (c) => (c['specialties'] as List).map((s) => specialtyName(s as String, lang)).join('، '), null),
            (tr(lang, 'اللغة', 'Languages'), (c) => (c['languages'] as List).join(', '), null),
          ];
          return SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final c in items)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Column(
                            children: [
                              CircleAvatar(radius: 24, child: Text((c['displayName'] as String).characters.first)),
                              const SizedBox(height: 4),
                              Text(
                                c['displayName'] as String,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontWeight: FontWeight.w800),
                              ),
                              if (c['verified'] == true) const Icon(Icons.verified, size: 16),
                              if (c['recommendedBy'] != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Pill(tr(lang, 'جيمك بيرشّحه', 'Your gym recommends'), fg: GM.good, bg: GM.goodBg),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final (label, value, winner) in rows) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: Text(
                      label,
                      style: const TextStyle(color: GM.muted, fontWeight: FontWeight.w700),
                    ),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final c in items)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              value(c),
                              textAlign: TextAlign.center,
                              style: TextStyle(fontWeight: winner == c['userId'] ? FontWeight.w900 : FontWeight.w500, color: winner == c['userId'] ? GM.good : null),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const Divider(height: 12),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final c in items)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: FilledButton(
                            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachDetailScreen(coach: CoachProfile(c)))),
                            child: Text(tr(lang, 'افتح', 'Open')),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Gym: online coaches we recommend to our members, and what it brought in.
class GymCoachPartnersScreen extends ConsumerWidget {
  const GymCoachPartnersScreen({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final picked = await showModalBottomSheet<CoachProfile>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.75,
        child: Consumer(
          builder: (ctx, ref, _) => AsyncView(
            ref.watch(coachSearchProvider(null)),
            builder: (coaches) => ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Text(tr(lang, 'اختار كوتش أونلاين ترشّحه لأعضائك', 'Pick an online coach to recommend'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                for (final c in coaches.where((c) => c.modes.contains('online')))
                  ListTile(
                    title: Text(c.displayName),
                    subtitle: Text(c.headline.isNotEmpty ? c.headline : c.specialties.map((s) => specialtyName(s, lang)).join(' · ')),
                    trailing: c.verified ? const Icon(Icons.verified, size: 16) : null,
                    onTap: () => Navigator.pop(ctx, c),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked == null || !context.mounted) return;
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'ترشيح ${picked.displayName}', 'Recommend ${picked.displayName}')),
        content: TextField(
          controller: note,
          maxLength: 200,
          decoration: InputDecoration(labelText: tr(lang, 'كلمة للأعضاء (اختياري)', 'A word for members (optional)')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'رشّح', 'Recommend'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(apiProvider).put('/gyms/${gym.id}/coach-partners/${picked.userId}', {'note': note.text.trim()});
      ref.invalidate(gymCoachPartnersProvider(gym.id));
      if (context.mounted) toast(context, tr(lang, 'اترشّح', 'Recommended'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, String coachId) async {
    try {
      await ref.read(apiProvider).delete('/gyms/${gym.id}/coach-partners/$coachId');
      ref.invalidate(gymCoachPartnersProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'كوتشات أونلاين بنرشّحهم', 'Coaches we recommend'))),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _add(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'رشّح كوتش', 'Recommend a coach'))),
      body: AsyncView(
        ref.watch(gymCoachPartnersProvider(gym.id)),
        onRetry: () => ref.invalidate(gymCoachPartnersProvider(gym.id)),
        builder: (d) {
          final items = (d['items'] as List).cast<Map<String, dynamic>>();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              Panel(
                child: Text(
                  tr(
                    lang,
                    'أعضاء الجيم بيشوفوا الكوتشات دول كترشيح منكم. لما عضو يشترك أونلاين مع واحد منهم، الجيم بياخد ${d['sharePercent']}% من قيمة الاشتراك من عمولة GymMate، والكوتش بياخد حقه كامل زي ما هو.',
                    'Your members see these coaches as your picks. When a member subscribes online with one of them, the gym gets ${d['sharePercent']}% of the price out of GymMate\'s commission; the coach is paid in full as usual.',
                  ),
                ),
              ),
              if (d['verified'] != true)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(tr(lang, 'الترشيحات بتظهر للأعضاء بعد ما GymMate توثّق الجيم.', 'Members see your picks once GymMate verifies the gym.'), style: const TextStyle(color: GM.warn)),
                ),
              const SizedBox(height: 8),
              if (items.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'لسه مرشّحتش حد.', 'No coaches recommended yet.'))),
              for (final p in items)
                Card(
                  child: ListTile(
                    title: Text((p['coach'] as Map)['displayName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      [
                        tr(lang, '${p['membersReferred']} عضو اشترك', '${p['membersReferred']} members subscribed'),
                        if (p['earned'] != null) tr(lang, 'نصيب الجيم ${egp(p['earned'] as num, lang)}', 'Gym share ${egp(p['earned'] as num, lang)}'),
                        if (p['fromPrice'] != null) tr(lang, 'من ${egp(p['fromPrice'] as num, lang)}', 'From ${egp(p['fromPrice'] as num, lang)}'),
                        if ((p['note'] as String).isNotEmpty) p['note'] as String,
                      ].join(' · '),
                    ),
                    trailing: IconButton(
                      tooltip: tr(lang, 'وقف الترشيح', 'Stop recommending'),
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: () => _remove(context, ref, (p['coach'] as Map)['userId'] as String),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Coach: gyms that recommend me, the members they sent, and opting out.
class GymPartnersCard extends ConsumerWidget {
  const GymPartnersCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final items = ref.watch(myGymPartnersProvider).value ?? const [];
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr(lang, 'جيمات بترشّحك لأعضائها', 'Gyms recommending you'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            for (final g in items)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(g['gymName'] as String),
                subtitle: Text(tr(lang, '${g['clients']} عميل جالك من هناك', '${g['clients']} clients from there')),
                trailing: TextButton(
                  onPressed: () async {
                    try {
                      await ref.read(apiProvider).post('/coach/gym-partners/${g['gymId']}/leave');
                      ref.invalidate(myGymPartnersProvider);
                    } catch (e) {
                      if (context.mounted) showError(context, ref, e);
                    }
                  },
                  child: Text(tr(lang, 'إلغاء', 'Opt out')),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
