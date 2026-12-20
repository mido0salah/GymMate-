import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../coach/coach_desk.dart' show coachLibraryProvider, coachRosterProvider, RosterEntry;
import '../../core/services/nutrition_calculator.dart';
import '../api/api_client.dart';
import '../api/models.dart';
import '../platform_app.dart' show toUserProfile;
import '../shop/shop.dart';
import '../state.dart';
import '../ui.dart';

/// Turns AI error codes into plain words.
String aiErrorText(Object e, String lang) {
  if (e is ApiException) {
    switch (e.code) {
      case 'ai_unavailable':
        return tr(lang, 'الذكاء الاصطناعي مش متفعّل على السيرفر ده لسه.', "AI isn't set up on this server yet.");
      case 'ai_limit':
        return tr(lang, 'خلصت محاولات النهارده. جرّب بكرة.', "You've used today's tries. Try again tomorrow.");
      case 'ai_refused':
        return tr(lang, 'مش هنقدر نساعد في الطلب ده. جرّب تكتبه بشكل تاني.', "We can't help with that. Try asking differently.");
      case 'ai_failed':
        return tr(lang, 'الرد ما نفعش. جرّب تاني.', "The answer wasn't usable. Try again.");
    }
  }
  return errorText(e, lang);
}

final latestMealPlanProvider = FutureProvider<Map<String, dynamic>?>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/ai/meal-plans/latest') as Map;
  return r['plan'] as Map<String, dynamic>?;
});

/// A card that leads to the AI meal plan, shown above the nutrition tab.
class AiNutritionCard extends ConsumerWidget {
  const AiNutritionCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: ListTile(
        leading: const Icon(Icons.auto_awesome),
        title: Text(tr(lang, 'خطة أكل بالذكاء الاصطناعي', 'AI meal plan')),
        subtitle: Text(tr(lang, 'أكل مصري على قد أهدافك وميزانيتك', 'Egyptian food that fits your targets and budget')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiMealPlanScreen())),
      ),
    );
  }
}

class AiMealPlanScreen extends ConsumerStatefulWidget {
  const AiMealPlanScreen({super.key});
  @override
  ConsumerState<AiMealPlanScreen> createState() => _AiMealPlanScreenState();
}

class _AiMealPlanScreenState extends ConsumerState<AiMealPlanScreen> {
  int _days = 3;
  int _meals = 4;
  String _budget = 'medium';
  final _avoid = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _avoid.dispose();
    super.dispose();
  }

  Future<void> _make(MacroTargets t) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(apiProvider).post('/me/ai/meal-plan', {
        'calories': t.calories.clamp(1200, 5000), 'proteinG': t.proteinG.clamp(30, 400), 'carbsG': t.carbsG.clamp(0, 800), 'fatG': t.fatG.clamp(20, 250),
        'days': _days, 'mealsPerDay': _meals, 'budget': _budget, 'avoid': _avoid.text.trim(),
      });
      ref.invalidate(latestMealPlanProvider);
    } catch (e) {
      if (mounted) setState(() => _error = aiErrorText(e, ref.read(langProvider)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final profile = toUserProfile(ref.watch(meProvider).value);
    final targets = profile == null ? null : NutritionCalculator.calculate(profile);
    final latest = ref.watch(latestMealPlanProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'خطة أكل بالذكاء الاصطناعي', 'AI meal plan'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (targets == null)
          Text(tr(lang, 'كمّل بياناتك (الطول والوزن والهدف) الأول.', 'Complete your profile (height, weight, goal) first.'))
        else ...[
          Text(tr(lang, 'هدفك اليومي: ${targets.calories} سعر · بروتين ${targets.proteinG}ج · كارب ${targets.carbsG}ج · دهون ${targets.fatG}ج',
              'Daily target: ${targets.calories} kcal · protein ${targets.proteinG} g · carbs ${targets.carbsG} g · fat ${targets.fatG} g')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<int>(
                initialValue: _days,
                decoration: InputDecoration(labelText: tr(lang, 'كام يوم', 'Days')),
                items: [for (final d in [1, 3, 5, 7]) DropdownMenuItem(value: d, child: Text('$d'))],
                onChanged: (v) => setState(() => _days = v!),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<int>(
                initialValue: _meals,
                decoration: InputDecoration(labelText: tr(lang, 'وجبات في اليوم', 'Meals a day')),
                items: [for (final m in [3, 4, 5]) DropdownMenuItem(value: m, child: Text('$m'))],
                onChanged: (v) => setState(() => _meals = v!),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: [
              ButtonSegment(value: 'low', label: Text(tr(lang, 'اقتصادي', 'Budget'))),
              ButtonSegment(value: 'medium', label: Text(tr(lang, 'متوسط', 'Medium'))),
              ButtonSegment(value: 'high', label: Text(tr(lang, 'مفتوح', 'Flexible'))),
            ],
            selected: {_budget},
            onSelectionChanged: (s) => setState(() => _budget = s.first),
          ),
          const SizedBox(height: 12),
          TextField(controller: _avoid, maxLength: 300, decoration: InputDecoration(labelText: tr(lang, 'أكل مش بتحبه أو عندك حساسية منه', 'Foods to avoid or allergies'))),
          FilledButton.icon(
            onPressed: _busy ? null : () => _make(targets),
            icon: _busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
            label: Text(_busy ? tr(lang, 'بنجهّز الخطة… ممكن تاخد دقيقة', 'Making your plan… can take a minute') : tr(lang, 'اعمل الخطة', 'Make my plan')),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: theme.colorScheme.error))),
        ],
        const SizedBox(height: 16),
        AsyncView(
          latest,
          builder: (p) => p == null ? const SizedBox.shrink() : _PlanView(plan: p, lang: lang),
        ),
        const SizedBox(height: 16),
        Text(tr(lang, 'الخطة إرشادية ومش بديل عن أخصائي تغذية، خصوصاً لو عندك مشكلة صحية.', "This is guidance, not a substitute for a dietitian, especially if you have a health condition."),
            style: theme.textTheme.bodySmall),
      ]),
    );
  }
}

class _PlanView extends StatelessWidget {
  const _PlanView({required this.plan, required this.lang});
  final Map<String, dynamic> plan;
  final String lang;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = plan['plan'] as Map;
    final totals = {for (final t in plan['dayTotals'] as List) (t as Map)['day']: t};
    final tips = (p[lang == 'ar' ? 'tips_ar' : 'tips_en'] as List).cast<String>();
    String n(Map m, String k) => (m[lang == 'ar' ? '${k}_ar' : '${k}_en'] ?? m['${k}_en']) as String;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'خطتك', 'Your plan')),
      for (final d in p['days'] as List)
        Card(
          child: ExpansionTile(
            initiallyExpanded: (d as Map)['day'] == 1,
            title: Text(tr(lang, 'يوم ${d['day']}', 'Day ${d['day']}')),
            subtitle: totals[d['day']] == null ? null : Text('${(totals[d['day']] as Map)['calories']} ${tr(lang, 'سعر', 'kcal')} · ${tr(lang, 'بروتين', 'protein')} ${(totals[d['day']] as Map)['proteinG']}${tr(lang, 'ج', 'g')}'),
            children: [
              for (final m in d['meals'] as List)
                ListTile(
                  title: Text(n(m as Map, 'name')),
                  subtitle: Text([for (final i in m['items'] as List) '${n(i as Map, 'name')} ${(i['grams'] as num).round()}${tr(lang, 'ج', 'g')}'].join(' · ')),
                  trailing: Text('${(m['calories'] as num).round()}', style: theme.textTheme.titleSmall),
                ),
            ],
          ),
        ),
      if (tips.isNotEmpty) ...[
        SectionTitle(tr(lang, 'نصايح', 'Tips')),
        for (final t in tips) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('• $t')),
      ],
    ]);
  }
}

/// Asks the server to build a program from the exercise library.
class AiProgramScreen extends ConsumerStatefulWidget {
  /// With [forCoach], the program goes to the coach's library, optionally fitted to one client.
  const AiProgramScreen({super.key, this.forCoach = false});
  final bool forCoach;
  @override
  ConsumerState<AiProgramScreen> createState() => _AiProgramScreenState();
}

class _AiProgramScreenState extends ConsumerState<AiProgramScreen> {
  int _days = 3;
  int _minutes = 60;
  final Set<String> _equipment = {'bodyweight', 'dumbbell', 'barbell', 'machine', 'cable'};
  String? _goal;
  String? _level;
  String? _clientId;

  /// Build with the equipment of this gym membership's gym.
  String? _gymMemberId;
  final _notes = TextEditingController();
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final me = ref.read(meProvider).value;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.forCoach) {
        final r = await ref.read(apiProvider).post('/coach/ai/program', {
          'daysPerWeek': _days, 'minutesPerSession': _minutes, 'equipment': _equipment.toList(),
          'goal': _goal ?? 'build_muscle', 'level': _level ?? 'beginner', 'notes': _notes.text.trim(), 'clientId': _clientId,
        }) as Map<String, dynamic>;
        ref.invalidate(coachLibraryProvider);
        if (!mounted) return;
        final lang = ref.read(langProvider);
        toast(context, tr(lang, 'اتحفظ في مكتبتك: ${r['titleAr']}. راجعه وعدّل قبل ما تبعته.', 'Saved to your library: ${r['titleEn']}. Review it before sending.'));
        Navigator.of(context).pop(true);
        return;
      }
      final r = await ref.read(apiProvider).post('/me/ai/program', {
        'daysPerWeek': _days, 'minutesPerSession': _minutes, 'equipment': _gymMemberId == null ? _equipment.toList() : <String>[],
        if (_gymMemberId != null) 'gymMemberId': _gymMemberId,
        'goal': _goal ?? me?.profile['goal'] ?? 'maintain', 'level': _level ?? me?.profile['experience'] ?? 'beginner', 'notes': _notes.text.trim(),
      }) as Map<String, dynamic>;
      ref.invalidate(programsProvider);
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) setState(() => _error = aiErrorText(e, ref.read(langProvider)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _activate(String id) async {
    try {
      await ref.read(apiProvider).post('/me/programs/$id/activate');
      ref.invalidate(programsProvider);
      ref.invalidate(activeProgramProvider);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    const equipment = {
      'bodyweight': ('وزن الجسم', 'Bodyweight'), 'dumbbell': ('دمبلز', 'Dumbbells'), 'barbell': ('بار', 'Barbell'), 'machine': ('أجهزة', 'Machines'),
      'cable': ('كابل', 'Cable'), 'kettlebell': ('كيتل بل', 'Kettlebell'), 'band': ('أستك مقاومة', 'Bands'),
    };
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'برنامج بالذكاء الاصطناعي', 'AI program'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (r == null) ...[
          if (widget.forCoach) ...[
            Text(tr(lang, 'لعميل معيّن؟ (هنراعي بياناته)', "For a client? (we'll use their profile)"), style: theme.textTheme.titleSmall),
            DropdownButton<String?>(
              isExpanded: true,
              value: _clientId,
              items: [
                DropdownMenuItem(value: null, child: Text(tr(lang, 'برنامج عام للمكتبة', 'A general library program'))),
                for (final c in (ref.watch(coachRosterProvider).value?.items ?? const <RosterEntry>[]).where((c) => c.status == 'active'))
                  DropdownMenuItem(value: c.clientUserId, child: Text(c.name)),
              ],
              onChanged: (v) => setState(() => _clientId = v),
            ),
            const SizedBox(height: 12),
            Text(tr(lang, 'الهدف', 'Goal'), style: theme.textTheme.titleSmall),
            Wrap(spacing: 8, children: [
              for (final g in const {'build_muscle': ('عضل', 'Muscle'), 'lose_fat': ('تنشيف', 'Fat loss'), 'tone': ('شد', 'Tone'), 'maintain': ('ثبات', 'Maintain')}.entries)
                ChoiceChip(label: Text(tr(lang, g.value.$1, g.value.$2)), selected: (_goal ?? 'build_muscle') == g.key, onSelected: (_) => setState(() => _goal = g.key)),
            ]),
            const SizedBox(height: 12),
            Text(tr(lang, 'المستوى', 'Level'), style: theme.textTheme.titleSmall),
            Wrap(spacing: 8, children: [
              for (final l in const {'beginner': ('مبتدئ', 'Beginner'), 'intermediate': ('متوسط', 'Intermediate'), 'advanced': ('متقدم', 'Advanced')}.entries)
                ChoiceChip(label: Text(tr(lang, l.value.$1, l.value.$2)), selected: (_level ?? 'beginner') == l.key, onSelected: (_) => setState(() => _level = l.key)),
            ]),
            const SizedBox(height: 12),
          ],
          Text(tr(lang, 'كام يوم في الأسبوع؟', 'Days per week'), style: theme.textTheme.titleSmall),
          Wrap(spacing: 8, children: [
            for (final d in [2, 3, 4, 5, 6]) ChoiceChip(label: Text('$d'), selected: _days == d, onSelected: (_) => setState(() => _days = d)),
          ]),
          const SizedBox(height: 12),
          Text(tr(lang, 'مدة التمرين', 'Session length'), style: theme.textTheme.titleSmall),
          Wrap(spacing: 8, children: [
            for (final m in [30, 45, 60, 90]) ChoiceChip(label: Text(tr(lang, '$m دقيقة', '$m min')), selected: _minutes == m, onSelected: (_) => setState(() => _minutes = m)),
          ]),
          const SizedBox(height: 12),
          Text(tr(lang, 'المتاح عندك', 'Equipment you have'), style: theme.textTheme.titleSmall),
          if (!widget.forCoach)
            for (final g in ref.watch(myGymsProvider).value ?? const <MyGym>[])
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _gymMemberId == g.memberId,
                onChanged: (v) => setState(() => _gymMemberId = v == true ? g.memberId : null),
                title: Text(tr(lang, 'استخدم أجهزة ${g.gymName}', "Use ${g.gymName}'s equipment")),
                subtitle: Text(tr(lang, 'البرنامج هيتعمل على الأجهزة الشغالة في جيمك', 'Built with the machines working at your gym')),
              ),
          if (_gymMemberId == null)
            Wrap(spacing: 8, children: [
              for (final e in equipment.entries)
                FilterChip(
                  label: Text(tr(lang, e.value.$1, e.value.$2)),
                  selected: _equipment.contains(e.key),
                  onSelected: (on) => setState(() => on ? _equipment.add(e.key) : _equipment.remove(e.key)),
                ),
            ]),
          const SizedBox(height: 12),
          TextField(controller: _notes, maxLength: 300, decoration: InputDecoration(labelText: tr(lang, 'إصابات أو حاجة نراعيها', 'Injuries or anything to consider'))),
          FilledButton.icon(
            onPressed: _busy || (_equipment.isEmpty && _gymMemberId == null) ? null : _make,
            icon: _busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
            label: Text(_busy ? tr(lang, 'بنجهّز برنامجك…', 'Building your program…') : tr(lang, 'اعمل البرنامج', 'Build my program')),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: theme.colorScheme.error))),
        ] else ...[
          Text(lang == 'ar' ? r['titleAr'] as String : r['titleEn'] as String, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(lang == 'ar' ? r['whyAr'] as String : r['whyEn'] as String),
          for (final d in Program(r).days)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(d.title(lang), style: theme.textTheme.titleMedium),
                  for (final e in d.exercises) Text('• ${e.name(lang)}: ${e.sets} × ${e.repsLabel}'),
                ]),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => _activate(r['id'] as String), child: Text(tr(lang, 'ابدأ البرنامج ده', 'Start this program'))),
          TextButton(onPressed: () => setState(() => _result = null), child: Text(tr(lang, 'جرّب تاني', 'Try again'))),
        ],
      ]),
    );
  }
}

/// Short training and nutrition questions.
class AiAskScreen extends ConsumerStatefulWidget {
  const AiAskScreen({super.key});
  @override
  ConsumerState<AiAskScreen> createState() => _AiAskScreenState();
}

class _AiAskScreenState extends ConsumerState<AiAskScreen> {
  final _q = TextEditingController();
  final List<(String, String, bool)> _thread = [];
  bool _busy = false;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final q = _q.text.trim();
    if (q.length < 3) return;
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/me/ai/ask', {'question': q, 'lang': lang}) as Map;
      setState(() {
        _thread.add((q, r['answer'] as String, r['seeProfessional'] as bool));
        _q.clear();
      });
    } catch (e) {
      if (mounted) toast(context, aiErrorText(e, lang));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'اسأل GymMate', 'Ask GymMate'))),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (_thread.isEmpty)
              Text(tr(lang, 'اسأل عن التمرين أو الأكل. مثلاً: "أعمل إيه لو ركبتي بتوجعني في السكوات؟"', 'Ask about training or food. For example: "What should I do if my knee hurts on squats?"'),
                  style: theme.textTheme.bodyMedium),
            for (final (q, a, pro) in _thread) ...[
              Align(alignment: AlignmentDirectional.centerEnd, child: Card(color: theme.colorScheme.primaryContainer, child: Padding(padding: const EdgeInsets.all(12), child: Text(q)))),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a),
                    if (pro) ...[
                      const SizedBox(height: 8),
                      Row(children: [
                        Icon(Icons.local_hospital, size: 18, color: theme.colorScheme.error),
                        const SizedBox(width: 6),
                        Expanded(child: Text(tr(lang, 'يُفضّل تستشير دكتور أو أخصائي.', 'Best to check with a doctor or specialist.'), style: theme.textTheme.bodySmall)),
                      ]),
                    ],
                  ]),
                ),
              ),
            ],
          ]),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              Expanded(child: TextField(controller: _q, maxLength: 1000, minLines: 1, maxLines: 4, decoration: InputDecoration(hintText: tr(lang, 'اكتب سؤالك', 'Type your question'), counterText: ''))),
              IconButton.filled(onPressed: _busy ? null : _ask, icon: _busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send)),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Entry points on the Train tab.
class AiShortcuts extends ConsumerWidget {
  const AiShortcuts({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        ActionChip(
          avatar: const Icon(Icons.auto_awesome, size: 18),
          label: Text(tr(lang, 'برنامج بالذكاء الاصطناعي', 'AI program')),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiProgramScreen())),
        ),
        ActionChip(
          avatar: const Icon(Icons.question_answer_outlined, size: 18),
          label: Text(tr(lang, 'اسأل GymMate', 'Ask GymMate')),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiAskScreen())),
        ),
        ActionChip(
          avatar: const Icon(Icons.shopping_bag_outlined, size: 18),
          label: Text(tr(lang, 'المتجر', 'Shop')),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ShopScreen())),
        ),
      ]),
    );
  }
}
