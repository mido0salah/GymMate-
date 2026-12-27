import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../payments/payments.dart' show egp;
import '../screens/coaching_tab.dart' show CoachDetailScreen;
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Coaches that fit the member's goal, each with the reasons it was picked, and
// sponsored coaches, always labelled as ads and kept apart from the matches.

final coachMatchProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  return await ref.watch(apiProvider).get('/coaches/match', query: {'limit': '3'}) as Map<String, dynamic>;
});
final adminFeaturedCoachesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/admin/featured-coaches') as Map;
  return (r['items'] as List).cast<Map<String, dynamic>>();
});

String matchReason(Map<String, dynamic> r, String lang) => switch (r['code']) {
  'goal' => tr(lang, 'متخصص في ${specialtyName(r['specialty'] as String, lang)} وده هدفك', 'Specialises in ${specialtyName(r['specialty'] as String, lang)}, your goal'),
  'beginners' => tr(lang, 'بيشتغل مع المبتدئين', 'Works with beginners'),
  'advanced' => tr(lang, 'خبرة مع المتقدمين', 'Experienced with advanced lifters'),
  'women' => tr(lang, 'متخصص في تدريب السيدات', 'Specialises in training women'),
  'language' => tr(lang, 'بيتكلم لغتك', 'Speaks your language'),
  'city' => tr(lang, 'في ${r['city']}', 'In ${r['city']}'),
  'verified' => tr(lang, 'موثّق من GymMate', 'Verified by GymMate'),
  'rating' => tr(lang, 'تقييمه ${r['value']} من ${r['count']} عميل', 'Rated ${r['value']} by ${r['count']} clients'),
  'experience' => tr(lang, 'خبرة ${r['years']} سنين', '${r['years']} years of experience'),
  'budget' => tr(lang, 'في حدود ميزانيتك', 'Within your budget'),
  _ => '',
};

/// Member: the three coaches that fit them best, and up to three ads.
class CoachMatchSection extends ConsumerWidget {
  const CoachMatchSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final r = ref.watch(coachMatchProvider).value;
    if (r == null) return const SizedBox.shrink();
    final items = (r['items'] as List).cast<Map<String, dynamic>>();
    final sponsored = (r['sponsored'] as List).cast<Map<String, dynamic>>();
    final missing = (r['missing'] as List).cast<String>();
    if (items.isEmpty && sponsored.isEmpty) return const SizedBox.shrink();
    void open(Map<String, dynamic> c) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachDetailScreen(coach: CoachProfile(c))));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (items.isNotEmpty) SectionTitle(tr(lang, 'كوتشات مناسبين ليك', 'Coaches that fit you')),
        if (missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              tr(lang, 'كمّل هدفك ومستواك في البروفايل عشان الترشيح يبقى أدق.', 'Add your goal and level to your profile for better matches.'),
              style: const TextStyle(fontSize: 13, color: GM.muted),
            ),
          ),
        for (final m in items)
          Card(
            child: ListTile(
              leading: CircleAvatar(child: Text('${m['score']}')),
              title: Row(
                children: [
                  Flexible(
                    child: Text((m['coach'] as Map)['displayName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  if ((m['coach'] as Map)['verified'] == true) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.verified, size: 16)),
                ],
              ),
              subtitle: Text(
                [
                  ...((m['reasons'] as List).cast<Map<String, dynamic>>().take(3).map((x) => matchReason(x, lang))),
                  if (m['fromPrice'] != null) tr(lang, 'من ${egp(m['fromPrice'] as num, lang)}', 'From ${egp(m['fromPrice'] as num, lang)}'),
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(m['coach'] as Map<String, dynamic>),
            ),
          ),
        for (final s in sponsored)
          Card(
            child: ListTile(
              leading: const Icon(Icons.campaign_outlined),
              title: Row(
                children: [
                  Flexible(child: Text((s['coach'] as Map)['displayName'] as String)),
                  const SizedBox(width: 6),
                  Pill(tr(lang, 'إعلان', 'Ad')),
                ],
              ),
              subtitle: Text(
                [
                  (s['coach'] as Map)['headline'] as String,
                  if (s['fromPrice'] != null) tr(lang, 'من ${egp(s['fromPrice'] as num, lang)}', 'From ${egp(s['fromPrice'] as num, lang)}'),
                ].where((x) => x.isNotEmpty).join(' · '),
                maxLines: 2,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(s['coach'] as Map<String, dynamic>),
            ),
          ),
      ],
    );
  }
}

String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Admin: sell and end sponsored coach listings.
class AdminFeaturedCoaches extends ConsumerWidget {
  const AdminFeaturedCoaches({super.key});

  Future<void> _add(BuildContext context, WidgetRef ref, String lang) async {
    final body = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _NewListingDialog(lang: lang),
    );
    if (body == null || !context.mounted) return;
    try {
      await ref.read(apiProvider).post('/admin/featured-coaches', body);
      ref.invalidate(adminFeaturedCoachesProvider);
      if (context.mounted) toast(context, tr(lang, 'الإعلان اتضاف', 'Listing added'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _end(BuildContext context, WidgetRef ref, String lang, String id) async {
    try {
      await ref.read(apiProvider).post('/admin/featured-coaches/$id/end');
      ref.invalidate(adminFeaturedCoachesProvider);
      if (context.mounted) toast(context, tr(lang, 'الإعلان اتقفل', 'Listing ended'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(adminFeaturedCoachesProvider),
      onRetry: () => ref.invalidate(adminFeaturedCoachesProvider),
      builder: (items) => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SectionTitle(
            tr(lang, 'إعلانات الكوتشات', 'Sponsored coaches'),
            trailing: TextButton.icon(onPressed: () => _add(context, ref, lang), icon: const Icon(Icons.add), label: Text(tr(lang, 'إعلان', 'Listing'))),
          ),
          Text(
            tr(lang, 'الإعلان بيظهر للأعضاء مكتوب عليه "إعلان"، ومش بيغيّر ترتيب الترشيحات.', 'Ads show to members labelled "Ad" and never change the order of matches.'),
            style: const TextStyle(fontSize: 13, color: GM.muted),
          ),
          const SizedBox(height: 8),
          if (items.isEmpty) Text(tr(lang, 'مفيش إعلانات.', 'No listings yet.')),
          for (final l in items)
            Card(
              child: ListTile(
                title: Text(l['coachName'] as String),
                subtitle: Text('${l['startsOn']} → ${l['endsOn']} · ${egp(l['amount'] as num, lang)}${(l['note'] as String).isNotEmpty ? ' · ${l['note']}' : ''}'),
                trailing: l['status'] == 'active'
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (l['live'] == true) Pill(tr(lang, 'شغال', 'Live'), fg: GM.good),
                          TextButton(onPressed: () => _end(context, ref, lang, l['id'] as String), child: Text(tr(lang, 'إيقاف', 'End'))),
                        ],
                      )
                    : Pill(tr(lang, 'خلص', 'Ended')),
              ),
            ),
        ],
      ),
    );
  }
}

class _NewListingDialog extends ConsumerStatefulWidget {
  const _NewListingDialog({required this.lang});
  final String lang;
  @override
  ConsumerState<_NewListingDialog> createState() => _NewListingDialogState();
}

class _NewListingDialogState extends ConsumerState<_NewListingDialog> {
  final _q = TextEditingController(), _days = TextEditingController(text: '30'), _amount = TextEditingController(), _note = TextEditingController();
  List<Map<String, dynamic>> _found = const [];
  Map<String, dynamic>? _coach;

  @override
  void dispose() {
    for (final c in [_q, _days, _amount, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _search() async {
    try {
      final r = await ref.read(apiProvider).get('/coaches', query: {'q': _q.text.trim(), 'limit': '10'}) as Map;
      setState(() => _found = (r['items'] as List).cast<Map<String, dynamic>>());
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = widget.lang;
    final days = int.tryParse(_days.text.trim());
    final amount = num.tryParse(_amount.text.trim());
    final ok = _coach != null && days != null && days >= 1 && days <= 366 && amount != null && amount >= 0;
    final start = DateTime.now();
    return AlertDialog(
      title: Text(tr(lang, 'إعلان جديد لكوتش', 'New sponsored listing')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _q,
                    decoration: InputDecoration(labelText: tr(lang, 'اسم الكوتش', 'Coach name')),
                  ),
                ),
                IconButton(onPressed: _search, icon: const Icon(Icons.search), tooltip: tr(lang, 'بحث', 'Search')),
              ],
            ),
            for (final c in _found)
              ListTile(
                dense: true,
                selected: _coach?['userId'] == c['userId'],
                leading: Icon(_coach?['userId'] == c['userId'] ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(c['displayName'] as String),
                onTap: () => setState(() => _coach = c),
              ),
            TextField(
              controller: _days,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr(lang, 'المدة بالأيام (من النهارده)', 'Days, starting today')),
            ),
            TextField(
              controller: _amount,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr(lang, 'المبلغ المدفوع', 'Amount paid')),
            ),
            TextField(
              controller: _note,
              decoration: InputDecoration(labelText: tr(lang, 'ملاحظة', 'Note')),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
        FilledButton(
          onPressed: ok
              ? () => Navigator.pop(context, {
                  'coachUserId': _coach!['userId'],
                  'startsOn': _ymd(start),
                  'endsOn': _ymd(start.add(Duration(days: days - 1))),
                  'amount': amount,
                  'note': _note.text.trim(),
                })
              : null,
          child: Text(tr(lang, 'حفظ', 'Save')),
        ),
      ],
    );
  }
}
