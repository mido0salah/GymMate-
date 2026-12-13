import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/services/nutrition_calculator.dart';

class NutritionScreen extends ConsumerStatefulWidget {
  const NutritionScreen({super.key});
  @override
  ConsumerState<NutritionScreen> createState() => _NutritionScreenState();
}

class _NutritionScreenState extends ConsumerState<NutritionScreen> {
  bool _loading = false;
  String? _error;

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // The function saves the plan to Firestore; mealPlanProvider picks it up.
      await ref.read(userRepoProvider).generateMealPlan();
    } catch (_) {
      setState(() => _error = ref.read(stringsProvider).mealPlanError);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final profile = ref.watch(profileProvider).value;
    final plan = ref.watch(mealPlanProvider).value;
    if (profile == null) return const Center(child: CircularProgressIndicator());
    final t = NutritionCalculator.calculate(profile);
    final scheme = Theme.of(context).colorScheme;

    Widget tile(String label, String value, Color color) => Expanded(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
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
        Text(s.dailyTargets, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              Text('${t.calories}', style: Theme.of(context).textTheme.displaySmall?.copyWith(color: scheme.primary)),
              Text(s.calories),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          tile(s.protein, '${t.proteinG}g', Colors.redAccent),
          const SizedBox(width: 8),
          tile(s.carbs, '${t.carbsG}g', Colors.amber),
          const SizedBox(width: 8),
          tile(s.fat, '${t.fatG}g', Colors.lightBlueAccent),
        ]),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _loading ? null : _generate,
          icon: _loading
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.auto_awesome),
          label: Text(_loading ? s.generating : s.generateMealPlan),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
        if (plan != null) ..._planView(plan),
        const SizedBox(height: 16),
        Text(s.nutritionDisclaimer, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  List<Widget> _planView(Map<String, dynamic> plan) {
    final meals = (plan['meals'] as List?) ?? const [];
    return [
      const SizedBox(height: 16),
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
                const SizedBox(height: 6),
                Text('P ${m['proteinG']}g · C ${m['carbsG']}g · F ${m['fatG']}g',
                    style: Theme.of(context).textTheme.bodySmall),
              ]),
            ),
          ),
        ),
      if (plan['tips'] is List)
        for (final tip in (plan['tips'] as List)) Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('💡 $tip'),
        ),
    ];
  }
}
