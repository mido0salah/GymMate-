import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';

class PlansTab extends ConsumerWidget {
  const PlansTab({super.key, required this.gym});
  final Gym gym;

  Future<void> _edit(BuildContext context, WidgetRef ref, [MembershipPlan? existing]) async {
    final s = ref.read(stringsProvider);
    final name = TextEditingController(text: existing?.name);
    final days = TextEditingController(text: existing?.durationDays.toString() ?? '30');
    final price = TextEditingController(text: existing?.price.toStringAsFixed(0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.addPlan),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: s.planName)),
          const SizedBox(height: 12),
          TextField(controller: days, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: s.durationDays)),
          const SizedBox(height: 12),
          TextField(
            controller: price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: '${s.price} (${gym.currency})'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.save)),
        ],
      ),
    );
    final d = int.tryParse(days.text);
    final p = double.tryParse(price.text.replaceAll(',', '.'));
    if (ok == true && name.text.trim().isNotEmpty && d != null && d > 0 && p != null && p >= 0) {
      await ref.read(gymRepoProvider).savePlan(
            gym.id,
            MembershipPlan(id: existing?.id ?? '', name: name.text.trim(), durationDays: d, price: p),
          );
    }
    name.dispose();
    days.dispose();
    price.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final plans = ref.watch(plansProvider(gym.id)).value ?? const [];
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'addPlan',
        onPressed: () => _edit(context, ref),
        icon: const Icon(Icons.add),
        label: Text(s.addPlan),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
        for (final p in plans)
          Card(
            child: ListTile(
              title: Text(p.name),
              subtitle: Text('${p.durationDays} d'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${p.price.toStringAsFixed(0)} ${gym.currency}'),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => ref.read(gymRepoProvider).deletePlan(gym.id, p.id),
                ),
              ]),
              onTap: () => _edit(context, ref, p),
            ),
          ),
      ]),
    );
  }
}
