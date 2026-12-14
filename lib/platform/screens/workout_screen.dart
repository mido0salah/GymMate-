import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/split.dart';
import '../../features/workout/camera_tracker_screen.dart';
import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import '../community/community.dart';

class _LoggedSet {
  _LoggedSet({required this.exerciseId, required this.reps, required this.weightKg, this.ai, this.isWarmup = false});
  final String exerciseId;
  final int reps;
  final double? weightKg;
  final TrackerResult? ai;
  final bool isWarmup;
  final DateTime at = DateTime.now().toUtc();
}

/// Logs one day of a program. The workout is saved locally first and sent to
/// the server with a fixed id, so a bad connection never loses or doubles it.
class WorkoutScreen extends ConsumerStatefulWidget {
  const WorkoutScreen({super.key, required this.program, required this.day});
  final Program program;
  final ProgramDay day;
  @override
  ConsumerState<WorkoutScreen> createState() => _WorkoutScreenState();
}

class _WorkoutScreenState extends ConsumerState<WorkoutScreen> {
  final _clientId = newId();
  final _started = DateTime.now().toUtc();
  final List<_LoggedSet> _sets = [];
  bool _saving = false;

  Future<void> _logSet(ProgramExercise pe, {TrackerResult? ai}) async {
    final lang = ref.read(langProvider);
    final last = _sets.where((x) => x.exerciseId == pe.exerciseId).lastOrNull;
    final repsCtl = TextEditingController(text: ai?.reps.toString() ?? '');
    final weightCtl = TextEditingController(text: fmtKg(last?.weightKg ?? pe.weightKg ?? 0).replaceAll(RegExp(r'^0$'), ''));
    var warmup = false;
    final result = await showDialog<_LoggedSet>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(pe.name(lang)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (ai != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(tr(lang, 'الكاميرا عدّت ${ai.reps} · أداء ${ai.formScore}%', 'Camera counted ${ai.reps} · form ${ai.formScore}%')),
              ),
            TextField(controller: repsCtl, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'العدّات', 'Reps'))),
            const SizedBox(height: 12),
            TextField(
              controller: weightCtl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'الوزن (كجم) · فاضي لو وزن جسم', 'Weight (kg) · empty for bodyweight')),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: warmup,
              onChanged: (v) => setLocal(() => warmup = v ?? false),
              title: Text(tr(lang, 'سِت تسخين', 'Warm-up set')),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(
              onPressed: () {
                final r = int.tryParse(repsCtl.text);
                if (r == null || r <= 0 || r > 500) return;
                final w = double.tryParse(weightCtl.text.replaceAll(',', '.'));
                Navigator.pop(ctx, _LoggedSet(exerciseId: pe.exerciseId, reps: r, weightKg: (w == null || w <= 0) ? null : w, ai: ai, isWarmup: warmup));
              },
              child: Text(tr(lang, 'حفظ', 'Save')),
            ),
          ],
        ),
      ),
    );
    repsCtl.dispose();
    weightCtl.dispose();
    if (result != null) setState(() => _sets.add(result));
  }

  Future<void> _camera(ProgramExercise pe) async {
    final movement = TrackedMovement.values.where((m) => m.name == pe.trackedMovement).firstOrNull;
    if (movement == null) return;
    final ex = Exercise(id: pe.slug, nameEn: pe.name('en'), nameAr: pe.name('ar'), muscle: '', tracked: movement);
    final res = await Navigator.of(context).push<TrackerResult>(MaterialPageRoute(builder: (_) => CameraTrackerScreen(exercise: ex)));
    if (res != null && res.reps > 0) {
      // History of camera checks (best effort; the set itself carries the numbers too).
      unawaited(ref.read(apiProvider).post('/me/form-sessions', {
        'clientId': newId(), 'exerciseId': pe.exerciseId, 'movement': movement.name, 'reps': res.reps, 'badReps': res.badReps.clamp(0, res.reps),
        'avgConfidence': double.parse(res.confidence.clamp(0, 1).toStringAsFixed(3)), 'model': TrackerResult.model,
      }).catchError((_) => null));
    }
    if (res != null && res.reps > 0 && mounted) await _logSet(pe, ai: res);
  }

  Map<String, dynamic> _body() {
    final index = <String, int>{};
    return {
      'programId': widget.program.id,
      'dayId': widget.day.id,
      'startedAt': _started.toIso8601String(),
      'endedAt': DateTime.now().toUtc().toIso8601String(),
      'sets': [
        for (final s in _sets)
          {
            'exerciseId': s.exerciseId,
            'setIndex': index.update(s.exerciseId, (v) => v + 1, ifAbsent: () => 0),
            'reps': s.reps,
            'weightKg': s.weightKg,
            'isWarmup': s.isWarmup,
            'completedAt': s.at.toIso8601String(),
            if (s.ai != null)
              'ai': {
                'reps': s.ai!.reps,
                'badReps': s.ai!.badReps,
                'formScore': s.ai!.formScore,
                'confidence': double.parse(s.ai!.confidence.toStringAsFixed(2)),
                'model': TrackerResult.model,
              },
          },
      ],
    };
  }

  Future<void> _finish() async {
    final lang = ref.read(langProvider);
    if (_sets.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await Outbox.send(ref.read(apiProvider), _clientId, _body());
      ref.invalidate(workoutsProvider);
      ref.invalidate(summaryProvider);
      ref.invalidate(recordsProvider);
      if (!mounted) return;
      if (res == null) {
        toast(context, tr(lang, 'اتحفظ على الموبايل وهيترفع أول ما النت يرجع', "Saved on the phone; it'll upload when you're back online"));
        Navigator.of(context).pop();
        return;
      }
      final records = [for (final r in res['newRecords'] as List) NewRecord(r as Map<String, dynamic>)].where((r) => r.previous != null).toList();
      final names = {for (final d in widget.program.days) for (final e in d.exercises) e.exerciseId: e.name(lang)};
      final canShare = await ref.read(communityStatusProvider.future).then((s) => s.open, onError: (_) => false);
      if (!mounted) return;
      final share = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(records.isNotEmpty ? tr(lang, '🏆 أرقام قياسية جديدة!', '🏆 New personal records!') : tr(lang, 'التمرين اتسجل 💪', 'Workout saved 💪')),
          content: records.isEmpty
              ? null
              : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final r in records)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('${names[r.exerciseId] ?? ''}: ${recordKindName(r.kind, lang)} ${fmtKg(r.value)} (${tr(lang, 'كان', 'was')} ${fmtKg(r.previous!)})'),
                    ),
                ]),
          actions: [
            if (canShare) TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'شارك مع المجتمع', 'Share with the community'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'تمام', 'Nice'))),
          ],
        ),
      );
      if (share == true && mounted) {
        final work = _sets.where((x) => !x.isWarmup).toList();
        final volume = work.fold<double>(0, (a, x) => a + x.reps * (x.weightKg ?? 0));
        final summary = <String, dynamic>{
          'title': widget.day.title(lang),
          'durationMin': DateTime.now().toUtc().difference(_started).inMinutes.clamp(0, 600),
          'exercises': work.map((x) => x.exerciseId).toSet().length,
          'sets': work.length,
          if (volume > 0) 'volumeKg': double.parse(volume.toStringAsFixed(1)),
        };
        final text = [for (final r in records) '🏆 ${names[r.exerciseId] ?? ''}: ${recordKindName(r.kind, lang)} ${fmtKg(r.value)}'].join('\n');
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ComposePostScreen(kind: 'workout', attachment: summary, initialText: text)));
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _confirmLeave() async {
    if (_sets.isEmpty) return true;
    final lang = ref.read(langProvider);
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(tr(lang, 'تخرج من غير ما تحفظ التمرين؟', 'Leave without saving this workout?')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'لأ', 'No'))),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'اخرج', 'Leave'))),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return PopScope(
      canPop: _sets.isEmpty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.day.title(lang))),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          children: [for (final pe in widget.day.exercises) _card(pe, lang)],
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        floatingActionButton: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FilledButton.icon(
            onPressed: _saving ? null : _finish,
            icon: const Icon(Icons.check),
            label: Text(tr(lang, 'خلّصت التمرين', 'Finish workout')),
          ),
        ),
      ),
    );
  }

  Widget _card(ProgramExercise pe, String lang) {
    final done = _sets.where((x) => x.exerciseId == pe.exerciseId).toList();
    final working = done.where((s) => !s.isWarmup).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(pe.name(lang), style: Theme.of(context).textTheme.titleMedium)),
              Text('$working/${pe.sets} · ${pe.repsLabel}${pe.weightKg != null ? ' · ${fmtKg(pe.weightKg!)} kg' : ''}'),
            ]),
            for (var i = 0; i < done.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      '${done[i].isWarmup ? tr(lang, 'تسخين', 'warm-up') : '#${i + 1}'}: ${done[i].reps} × ${done[i].weightKg == null ? tr(lang, 'وزن جسم', 'bodyweight') : '${fmtKg(done[i].weightKg!)} kg'}'
                      '${done[i].ai != null ? '  ·  📷 ${done[i].ai!.formScore}%' : ''}',
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _sets.remove(done[i])),
                  ),
                ]),
              ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: () => _logSet(pe), icon: const Icon(Icons.add), label: Text(tr(lang, 'سجّل سِت', 'Log set')))),
              if (pe.trackedMovement != null && !kIsWeb) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: () => _camera(pe),
                    icon: const Icon(Icons.videocam),
                    label: Text(tr(lang, 'بالكاميرا', 'Use camera')),
                  ),
                ),
              ],
            ]),
          ]),
        ),
      ),
    );
  }
}
