import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/providers.dart';
import '../../core/services/meal_planner.dart';
import '../../core/services/nutrition_calculator.dart';

class NutritionScreen extends ConsumerStatefulWidget {
  const NutritionScreen({super.key});
  @override
  ConsumerState<NutritionScreen> createState() => _NutritionScreenState();
}

class _NutritionScreenState extends ConsumerState<NutritionScreen> {
  static const _seedKey = 'mealPlanSeedOffset';
  int _seedOffset = 0;
  int _day = (DateTime.now().weekday - 1);
  bool _loadingAi = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _seedOffset = p.getInt(_seedKey) ?? 0);
    });
  }

  /// Same plan all week (seeded by user + ISO week), until "New plan".
  int _seed(String uid) {
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    return Object.hash(uid, monday.millisecondsSinceEpoch ~/ 86400000, _seedOffset);
  }

  Future<void> _newPlan() async {
    final p = await SharedPreferences.getInstance();
    setState(() => _seedOffset++);
    await p.setInt(_seedKey, _seedOffset);
  }

  Future<void> _generateAi() async {
    setState(() {
      _loadingAi = true;
      _error = null;
    });
    try {
      await ref.read(userRepoProvider).generateMealPlan();
    } catch (_) {
      setState(() => _error = ref.read(stringsProvider).mealPlanError);
    } finally {
      if (mounted) setState(() => _loadingAi = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final profile = ref.watch(profileProvider).value;
    final aiPlan = ref.watch(mealPlanProvider).value;
    if (profile == null) return const Center(child: CircularProgressIndicator());
    final t = NutritionCalculator.calculate(profile);
    final week = MealPlanner(targets: t, seed: _seed(profile.uid)).week();
    final day = week[_day];
    final scheme = Theme.of(context).colorScheme;
    final monday = DateTime.now().subtract(Duration(days: DateTime.now().weekday - 1));
    final dayFmt = DateFormat.E(s.lang);

    Widget tile(String label, String value, Color color) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Column(children: [
                Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: color)),
                const SizedBox(height: 4),
                Text(label),
              ]),
            ),
          ),
        );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _HealthNotice(text: s.healthNotice),
        const SizedBox(height: 12),
        Text(s.dailyTargets, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              Text('${t.calories}', style: Theme.of(context).textTheme.displaySmall?.copyWith(color: scheme.primary)),
              Text(s.calories),
              const SizedBox(height: 4),
              Text(s.macroSplit((t.proteinPct * 100).round(), (t.carbsPct * 100).round(), (t.fatPct * 100).round()),
                  style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          tile(s.protein, '${t.proteinG}${s.grams}', Colors.redAccent),
          const SizedBox(width: 8),
          tile(s.carbs, '${t.carbsG}${s.grams}', Colors.amber),
          const SizedBox(width: 8),
          tile(s.fat, '${t.fatG}${s.grams}', Colors.lightBlueAccent),
        ]),
        const SizedBox(height: 24),
        Row(children: [
          Expanded(child: Text(s.weeklyPlan, style: Theme.of(context).textTheme.titleLarge)),
          TextButton.icon(onPressed: _newPlan, icon: const Icon(Icons.refresh), label: Text(s.newPlan)),
        ]),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (var i = 0; i < 7; i++)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(
                  label: Text(dayFmt.format(monday.add(Duration(days: i)))),
                  selected: _day == i,
                  onSelected: (_) => setState(() => _day = i),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        for (final m in day.meals) _mealCard(m),
        Card(
          color: scheme.primaryContainer.withValues(alpha: 0.3),
          child: ListTile(
            title: Text(s.dayTotal),
            subtitle: Text('${s.protein} ${day.protein.round()}${s.grams} · ${s.carbs} ${day.carbs.round()}${s.grams} · ${s.fat} ${day.fat.round()}${s.grams}'),
            trailing: Text('${day.kcal.round()} kcal'),
          ),
        ),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          onPressed: _loadingAi ? null : _generateAi,
          icon: _loadingAi
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.auto_awesome),
          label: Text(_loadingAi ? s.generating : s.aiPlanOptional),
        ),
        if (_error != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: scheme.error))),
        if (aiPlan != null) ..._aiPlanView(aiPlan),
        const SizedBox(height: 16),
        Text(s.nutritionDisclaimer, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  Widget _mealCard(Meal m) {
    final s = ref.watch(stringsProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(s.mealName(m.type), style: Theme.of(context).textTheme.titleMedium)),
              Text('${m.kcal.round()} kcal'),
            ]),
            const SizedBox(height: 6),
            for (final it in m.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  Expanded(child: Text('• ${it.food.name(s.lang)}')),
                  Text('${it.grams.round()} ${s.grams}', style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            const SizedBox(height: 4),
            Text('P ${m.protein.round()}${s.grams} · C ${m.carbs.round()}${s.grams} · F ${m.fat.round()}${s.grams}',
                style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
      ),
    );
  }

  List<Widget> _aiPlanView(Map<String, dynamic> plan) {
    final meals = (plan['meals'] as List?) ?? const [];
    return [
      const SizedBox(height: 12),
      for (final m in meals.cast<Map>())
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${m['name']}', style: Theme.of(context).textTheme.titleMedium)),
                  Text('${m['calories']} kcal'),
                ]),
                const SizedBox(height: 6),
                for (final item in (m['items'] as List? ?? const [])) Text('• $item'),
              ]),
            ),
          ),
        ),
      if (plan['tips'] is List)
        for (final tip in (plan['tips'] as List)) Padding(padding: const EdgeInsets.only(top: 4), child: Text('💡 $tip')),
    ];
  }
}

class _HealthNotice extends StatelessWidget {
  const _HealthNotice({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(Icons.health_and_safety_outlined, color: cs.onSecondaryContainer),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: cs.onSecondaryContainer))),
      ]),
    );
  }
}
