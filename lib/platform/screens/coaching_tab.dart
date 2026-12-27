import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../coach/coach_brand.dart' show CoachReputation, MyTransformationsSection, myTransformationsProvider, rateCoach, starsRow;
import '../coach/coach_business.dart' show IntakeFormScreen;
import '../coach/coach_partners.dart';
import '../coach/coach_match.dart' show CoachMatchSection, coachMatchProvider;
import '../state.dart';
import '../ui.dart';
import 'chat_screen.dart';
import 'checkin_screen.dart';
import '../payments/payments.dart';

/// Member side of coaching: my coach, invites, and finding a coach.
class CoachingTab extends ConsumerStatefulWidget {
  const CoachingTab({super.key});
  @override
  ConsumerState<CoachingTab> createState() => _CoachingTabState();
}

class _CoachingTabState extends ConsumerState<CoachingTab> {
  String? _specialty;
  final _compare = <String>[];

  Future<void> _refresh() async {
    ref.invalidate(myCoachesProvider);
    ref.invalidate(coachSearchProvider);
    ref.invalidate(conversationsProvider);
    ref.invalidate(myTransformationsProvider);
    ref.invalidate(recommendedCoachesProvider);
    ref.invalidate(coachMatchProvider);
    await ref.read(myCoachesProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(tr(lang, 'الكوتش', 'Coaching'), style: Theme.of(context).textTheme.headlineSmall),
          AsyncView(
            ref.watch(myCoachesProvider),
            onRetry: _refresh,
            builder: (links) => Column(children: [for (final l in links) _LinkCard(link: l)]),
          ),
          const MyTransformationsSection(),
          const CoachMatchSection(),
          const RecommendedCoachesSection(),
          SectionTitle(tr(lang, 'دوّر على كوتش', 'Find a coach')),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(label: Text(tr(lang, 'الكل', 'All')), selected: _specialty == null, onSelected: (_) => setState(() => _specialty = null)),
              ),
              for (final s in specialtyCodes)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: ChoiceChip(label: Text(specialtyName(s, lang)), selected: _specialty == s, onSelected: (_) => setState(() => _specialty = s)),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          Text(
            _compare.length < 2
                ? tr(lang, 'علّم على 2 لـ 4 كوتشات عشان تقارن بينهم', 'Tick 2 to 4 coaches to compare them')
                : tr(lang, 'مختار ${_compare.length} كوتشات', '${_compare.length} coaches picked'),
            style: const TextStyle(fontSize: 13),
          ),
          if (_compare.length >= 2)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: FilledButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachCompareScreen(ids: [..._compare]))),
                icon: const Icon(Icons.compare_arrows),
                label: Text(tr(lang, 'قارن (${_compare.length})', 'Compare (${_compare.length})')),
              ),
            ),
          AsyncView(
            ref.watch(coachSearchProvider(_specialty)),
            onRetry: () => ref.invalidate(coachSearchProvider(_specialty)),
            builder: (coaches) => coaches.isEmpty
                ? Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'مفيش كوتشز بالتخصص ده دلوقتي.', 'No coaches with this specialty yet.')))
                : Column(children: [
                    for (final c in coaches)
                      Card(
                        child: ListTile(
                          leading: CircleAvatar(child: Text(c.displayName.characters.first)),
                          title: Row(children: [
                            Flexible(child: Text(c.displayName)),
                            if (c.verified) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.verified, size: 16)),
                          ]),
                          subtitle: Text(c.headline.isNotEmpty ? c.headline : c.specialties.map((s) => specialtyName(s, lang)).join(' · '), maxLines: 2),
                          trailing: Checkbox(
                            value: _compare.contains(c.userId),
                            onChanged: (v) => setState(() {
                              if (v == true && _compare.length < 4) {
                                _compare.add(c.userId);
                              } else {
                                _compare.remove(c.userId);
                              }
                            }),
                          ),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CoachDetailScreen(coach: c))),
                        ),
                      ),
                  ]),
          ),
        ],
      ),
    );
  }
}

class _LinkCard extends ConsumerWidget {
  const _LinkCard({required this.link});
  final CoachLink link;

  Future<void> _act(BuildContext context, WidgetRef ref, Future<void> Function() f) async {
    try {
      await f();
      ref.invalidate(myCoachesProvider);
      ref.invalidate(conversationsProvider);
      ref.invalidate(programsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    final unread = (ref.watch(conversationsProvider).value ?? const []).where((c) => c.coachClientId == link.id).fold(0, (a, c) => a + c.unread);
    final mode = link.mode == 'online' ? tr(lang, 'أونلاين', 'Online') : tr(lang, 'في الجيم', 'In the gym');
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.sports),
            const SizedBox(width: 8),
            Expanded(child: Text(link.otherName, style: Theme.of(context).textTheme.titleMedium)),
            Text(mode),
          ]),
          const SizedBox(height: 8),
          if (link.status == 'pending' && link.source == 'invite') ...[
            Text(tr(lang, 'الكوتش ده عايز يدربك. هيشوف تمارينك وتقدّمك طول ما التدريب شغال.', 'This coach wants to train you. They will see your workouts and progress while coaching is active.')),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _act(context, ref, () => api.post('/me/coaches/${link.id}/respond', {'accept': false})),
                  child: Text(tr(lang, 'رفض', 'Decline')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  onPressed: () => _act(context, ref, () => api.post('/me/coaches/${link.id}/respond', {'accept': true})),
                  child: Text(tr(lang, 'موافق', 'Accept')),
                ),
              ),
            ]),
          ] else if (link.status == 'pending')
            Text(tr(lang, 'طلبك اتبعت. مستني رد الكوتش.', 'Request sent. Waiting for the coach.'))
          else ...[
            if (link.status == 'paused') Text(tr(lang, 'التدريب متوقف مؤقتاً.', 'Coaching is paused.')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: () => openChatForLink(context, ref, link.id, link.otherName),
                icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.chat_bubble_outline)),
                label: Text(tr(lang, 'شات', 'Chat')),
              ),
              if (link.status == 'active')
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CheckinScreen(link: link))),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text(tr(lang, 'متابعة الأسبوع', 'Weekly check-in')),
                ),
              if (link.status == 'active')
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => IntakeFormScreen(linkId: link.id, coachName: link.otherName))),
                  icon: const Icon(Icons.assignment_outlined),
                  label: Text(tr(lang, 'فورم البيانات', 'Intake form')),
                ),
              if (link.status == 'active' || link.status == 'paused')
                OutlinedButton.icon(
                  onPressed: () => rateCoach(context, ref, link.id, link.otherName),
                  icon: const Icon(Icons.star_outline_rounded),
                  label: Text(tr(lang, 'قيّم الكوتش', 'Rate coach')),
                ),
              TextButton(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      content: Text(tr(lang, 'توقف التدريب مع ${link.otherName}؟ مش هيقدر يشوف بياناتك تاني.', 'Stop training with ${link.otherName}? They will lose access to your data.')),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'لأ', 'No'))),
                        TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'أيوه، وقّف', 'Yes, stop'))),
                      ],
                    ),
                  );
                  if (ok == true && context.mounted) await _act(context, ref, () => api.post('/me/coaches/${link.id}/end'));
                },
                child: Text(tr(lang, 'إنهاء التدريب', 'End coaching')),
              ),
            ]),
          ],
        ]),
      ),
    );
  }
}

class CoachDetailScreen extends ConsumerStatefulWidget {
  const CoachDetailScreen({super.key, required this.coach});
  final CoachProfile coach;
  @override
  ConsumerState<CoachDetailScreen> createState() => _CoachDetailScreenState();
}

class _CoachDetailScreenState extends ConsumerState<CoachDetailScreen> {
  bool _busy = false;

  Future<void> _request(String mode) async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/coaches/${widget.coach.userId}/request', {'mode': mode});
      ref.invalidate(myCoachesProvider);
      if (!mounted) return;
      toast(context, tr(ref.read(langProvider), 'الطلب اتبعت للكوتش', 'Request sent to the coach'));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final c = widget.coach;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(c.displayName)),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Row(children: [
          CircleAvatar(radius: 32, child: Text(c.displayName.characters.first, style: theme.textTheme.headlineSmall)),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(c.displayName, style: theme.textTheme.titleLarge)),
                if (c.verified) const Padding(padding: EdgeInsetsDirectional.only(start: 6), child: Icon(Icons.verified, size: 18)),
              ]),
              Text(c.headline),
              Text(tr(lang, '${c.years} سنين خبرة · ${c.city}', '${c.years} years · ${c.city}'), style: theme.textTheme.bodySmall),
              if (c.ratingCount > 0)
                Row(children: [starsRow(c.rating), const SizedBox(width: 6), Text(tr(lang, '${c.rating.toStringAsFixed(1)} من ${c.ratingCount} تقييم', '${c.rating.toStringAsFixed(1)} from ${c.ratingCount} reviews'), style: theme.textTheme.bodySmall)]),
            ]),
          ),
        ]),
        const SizedBox(height: 16),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final s in c.specialties) Chip(label: Text(specialtyName(s, lang)))]),
        const SizedBox(height: 16),
        Text(c.bio),
        CoachPackagesSection(coachId: c.userId),
        CoachReputation(coachId: c.userId),
        const SizedBox(height: 24),
        for (final m in c.modes)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: FilledButton(
              onPressed: _busy ? null : () => _request(m),
              child: Text(m == 'online' ? tr(lang, 'اطلب تدريب أونلاين', 'Request online coaching') : tr(lang, 'اطلب تدريب في الجيم', 'Request in-gym coaching')),
            ),
          ),
        Text(
          tr(lang, 'لما الكوتش يوافق هيقدر يشوف تمارينك وتقدّمك ويعملك برنامج. تقدر توقف ده في أي وقت.',
              'Once the coach accepts, they can see your workouts and progress and set your program. You can stop this any time.'),
          style: theme.textTheme.bodySmall,
        ),
      ]),
    );
  }
}
