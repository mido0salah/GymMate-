import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/user_profile.dart';
import 'splits_data.dart';

class SplitsScreen extends ConsumerWidget {
  const SplitsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final profile = ref.watch(profileProvider).value;
    final lang = s.lang;
    final splits = [...builtInSplits]
      ..sort((a, b) => (a.level == profile?.level ? 0 : 1).compareTo(b.level == profile?.level ? 0 : 1));

    String levelName(Level l) => switch (l) {
          Level.beginner => s.beginner,
          Level.intermediate => s.intermediate,
          Level.advanced => s.advanced,
        };

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (profile != null)
          Text('👋 ${profile.name}', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(s.readySplits, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        for (final split in splits)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              child: ListTile(
                contentPadding: const EdgeInsets.all(16),
                title: Text(split.name(lang)),
                subtitle: Text('${levelName(split.level)} · ${s.daysPerWeek(split.daysPerWeek)}'),
                trailing: split.level == profile?.level
                    ? Icon(Icons.star, color: Theme.of(context).colorScheme.primary)
                    : const Icon(Icons.chevron_right),
                onTap: () => context.push('/split/${split.id}'),
              ),
            ),
          ),
      ],
    );
  }
}
