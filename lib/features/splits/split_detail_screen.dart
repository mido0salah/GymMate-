import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import 'splits_data.dart';

class SplitDetailScreen extends ConsumerWidget {
  const SplitDetailScreen({super.key, required this.splitId});
  final String splitId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final split = builtInSplits.firstWhere((x) => x.id == splitId);
    return Scaffold(
      appBar: AppBar(title: Text(split.name(s.lang))),
      body: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: split.days.length,
        itemBuilder: (context, i) {
          final day = split.days[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(day.name(s.lang), style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    for (final pe in day.exercises)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: pe.exercise.tracked != null
                            ? Tooltip(message: s.cameraTracked, child: const Icon(Icons.videocam))
                            : const Icon(Icons.fitness_center),
                        title: Text(pe.exercise.name(s.lang)),
                        trailing: Text(s.setsReps(pe.sets, pe.reps)),
                      ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: () => context.push('/split/$splitId/day/$i'),
                      icon: const Icon(Icons.play_arrow),
                      label: Text(s.startWorkout),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
