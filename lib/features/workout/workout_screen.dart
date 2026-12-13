import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/split.dart';
import '../../core/models/workout_session.dart';
import '../splits/splits_data.dart';
import 'camera_tracker_screen.dart';

class WorkoutScreen extends ConsumerStatefulWidget {
  const WorkoutScreen({super.key, required this.splitId, required this.dayIndex});
  final String splitId;
  final int dayIndex;

  @override
  ConsumerState<WorkoutScreen> createState() => _WorkoutScreenState();
}

class _WorkoutScreenState extends ConsumerState<WorkoutScreen> {
  late final SplitDay _day =
      builtInSplits.firstWhere((x) => x.id == widget.splitId).days[widget.dayIndex];
  final _started = DateTime.now();
  final List<ExerciseSet> _sets = [];
  bool _saving = false;

  Future<void> _logSet(PlannedExercise pe, {int? reps, int? formScore}) async {
    final s = ref.read(stringsProvider);
    final repsCtl = TextEditingController(text: reps?.toString() ?? '');
    final last = _sets.where((x) => x.exerciseId == pe.exercise.id).lastOrNull;
    final weightCtl = TextEditingController(text: last?.weightKg.toString() ?? '');
    final result = await showDialog<ExerciseSet>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(pe.exercise.name(s.lang)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: repsCtl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: s.reps),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: weightCtl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: '${s.weightKg} (kg)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s.cancel)),
          FilledButton(
            onPressed: () {
              final r = int.tryParse(repsCtl.text);
              if (r == null || r <= 0) return;
              Navigator.pop(
                ctx,
                ExerciseSet(
                  exerciseId: pe.exercise.id,
                  reps: r,
                  weightKg: double.tryParse(weightCtl.text.replaceAll(',', '.')) ?? 0,
                  formScore: formScore,
                ),
              );
            },
            child: Text(s.save),
          ),
        ],
      ),
    );
    repsCtl.dispose();
    weightCtl.dispose();
    if (result != null) setState(() => _sets.add(result));
  }

  Future<void> _trackWithCamera(PlannedExercise pe) async {
    final res = await Navigator.of(context).push<TrackerResult>(
      MaterialPageRoute(builder: (_) => CameraTrackerScreen(exercise: pe.exercise)),
    );
    if (res != null && res.reps > 0 && mounted) {
      await _logSet(pe, reps: res.reps, formScore: res.formScore);
    }
  }

  Future<void> _finish() async {
    final s = ref.read(stringsProvider);
    if (_sets.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = true);
    final uid = ref.read(authRepoProvider).currentUser!.uid;
    await ref.read(userRepoProvider).addSession(
          uid,
          WorkoutSession(
            date: DateTime.now(),
            dayName: _day.nameEn,
            sets: _sets,
            durationSec: DateTime.now().difference(_started).inSeconds,
          ),
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.workoutSaved)));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(_day.name(s.lang))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
        children: [
          for (final pe in _day.exercises) _exerciseCard(pe),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.icon(
          onPressed: _saving ? null : _finish,
          icon: const Icon(Icons.check),
          label: Text(s.finishWorkout),
        ),
      ),
    );
  }

  Widget _exerciseCard(PlannedExercise pe) {
    final s = ref.watch(stringsProvider);
    final done = _sets.where((x) => x.exerciseId == pe.exercise.id).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(child: Text(pe.exercise.name(s.lang), style: Theme.of(context).textTheme.titleMedium)),
                Text('${done.length}/${pe.sets}  ·  ${pe.reps}'),
              ]),
              for (var i = 0; i < done.length; i++)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '#${i + 1}: ${done[i].reps} × ${done[i].weightKg} kg'
                    '${done[i].formScore != null ? '  ·  ${s.formScore} ${done[i].formScore}%' : ''}',
                  ),
                ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _logSet(pe),
                    icon: const Icon(Icons.add),
                    label: Text(s.logSet),
                  ),
                ),
                if (pe.exercise.tracked != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _trackWithCamera(pe),
                      icon: const Icon(Icons.videocam),
                      label: Text(s.useCamera),
                    ),
                  ),
                ],
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
