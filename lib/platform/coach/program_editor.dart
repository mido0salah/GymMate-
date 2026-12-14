import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';

final exerciseLibraryProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/exercises') as Map;
  return [for (final e in r['items'] as List) e as Map<String, dynamic>];
});

class _Ex {
  _Ex({required this.id, required this.nameEn, required this.nameAr, required this.sets, required this.repsMin, required this.repsMax, this.weightKg});
  final String id, nameEn, nameAr;
  int sets, repsMin, repsMax;
  double? weightKg;
}

class _Day {
  _Day(this.titleEn, this.titleAr, this.exercises);
  String titleEn, titleAr;
  final List<_Ex> exercises;
}

/// Edit a program's days and targets, then save it with [onSave].
class ProgramEditor extends ConsumerStatefulWidget {
  const ProgramEditor({super.key, required this.initial, required this.onSave});
  final Program initial;
  final Future<dynamic> Function(Map<String, dynamic> body) onSave;
  @override
  ConsumerState<ProgramEditor> createState() => _ProgramEditorState();
}

class _ProgramEditorState extends ConsumerState<ProgramEditor> {
  late final _titleEn = TextEditingController(text: widget.initial.title('en'));
  late final _titleAr = TextEditingController(text: widget.initial.title('ar'));
  late final List<_Day> _days = [
    for (final d in widget.initial.days)
      _Day(d.title('en'), d.title('ar'), [
        for (final e in d.exercises)
          _Ex(id: e.exerciseId, nameEn: e.name('en'), nameAr: e.name('ar'), sets: e.sets, repsMin: e.repsMin, repsMax: e.repsMax, weightKg: e.weightKg),
      ]),
  ];
  bool _busy = false;

  @override
  void dispose() {
    _titleEn.dispose();
    _titleAr.dispose();
    super.dispose();
  }

  Future<void> _addExercise(_Day day) async {
    final lang = ref.read(langProvider);
    final lib = await ref.read(exerciseLibraryProvider.future);
    if (!mounted) return;
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (ctx, scroll) => ListView(controller: scroll, children: [
          for (final e in lib)
            ListTile(
              title: Text((lang == 'ar' ? e['nameAr'] : e['nameEn']) as String),
              subtitle: Text('${e['primaryMuscle']}${e['trackedMovement'] != null ? ' · 📷' : ''}'),
              onTap: () => Navigator.pop(ctx, e),
            ),
        ]),
      ),
    );
    if (picked == null) return;
    setState(() => day.exercises.add(_Ex(id: picked['id'] as String, nameEn: picked['nameEn'] as String, nameAr: picked['nameAr'] as String, sets: 3, repsMin: 8, repsMax: 12)));
  }

  Future<void> _editExercise(_Ex e) async {
    final lang = ref.read(langProvider);
    final sets = TextEditingController(text: '${e.sets}');
    final min = TextEditingController(text: '${e.repsMin}');
    final max = TextEditingController(text: '${e.repsMax}');
    final w = TextEditingController(text: e.weightKg == null ? '' : fmtKg(e.weightKg!));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lang == 'ar' ? e.nameAr : e.nameEn),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: sets, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد السِتات', 'Sets'))),
          Row(children: [
            Expanded(child: TextField(controller: min, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدّات من', 'Reps from')))),
            const SizedBox(width: 12),
            Expanded(child: TextField(controller: max, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'إلى', 'to')))),
          ]),
          TextField(controller: w, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'الوزن المستهدف (كجم)', 'Target weight (kg)'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'تمام', 'OK'))),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        e.sets = (int.tryParse(sets.text) ?? e.sets).clamp(1, 20);
        e.repsMin = (int.tryParse(min.text) ?? e.repsMin).clamp(1, 100);
        e.repsMax = (int.tryParse(max.text) ?? e.repsMax).clamp(e.repsMin, 100);
        final wv = double.tryParse(w.text.replaceAll(',', '.'));
        e.weightKg = (wv == null || wv <= 0) ? null : wv;
      });
    }
    for (final c in [sets, min, max, w]) {
      c.dispose();
    }
  }

  Future<void> _save() async {
    if (_days.any((d) => d.exercises.isEmpty)) {
      toast(context, tr(ref.read(langProvider), 'كل يوم لازم يكون فيه تمرين واحد على الأقل', 'Each day needs at least one exercise'));
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.onSave({
        'titleEn': _titleEn.text.trim(),
        'titleAr': _titleAr.text.trim(),
        'level': widget.initial.level.isEmpty ? null : widget.initial.level,
        'goal': widget.initial.json['goal'],
        'days': [
          for (final d in _days)
            {
              'titleEn': d.titleEn,
              'titleAr': d.titleAr,
              'exercises': [
                for (final e in d.exercises) {'exerciseId': e.id, 'sets': e.sets, 'repsMin': e.repsMin, 'repsMax': e.repsMax, 'weightKg': e.weightKg},
              ],
            },
        ],
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(lang, 'البرنامج', 'Program')),
        actions: [TextButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ وإرسال', 'Save & send')))],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _titleAr, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic title'), border: const OutlineInputBorder())),
        const SizedBox(height: 8),
        TextField(controller: _titleEn, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English title'), border: const OutlineInputBorder())),
        for (final d in _days)
          Card(
            margin: const EdgeInsets.only(top: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ListTile(title: Text(lang == 'ar' ? d.titleAr : d.titleEn, style: Theme.of(context).textTheme.titleMedium)),
              for (final e in d.exercises)
                ListTile(
                  dense: true,
                  title: Text(lang == 'ar' ? e.nameAr : e.nameEn),
                  subtitle: Text('${e.sets} × ${e.repsMin == e.repsMax ? e.repsMin : '${e.repsMin}–${e.repsMax}'}${e.weightKg != null ? ' · ${fmtKg(e.weightKg!)} kg' : ''}'),
                  onTap: () => _editExercise(e),
                  trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => setState(() => d.exercises.remove(e))),
                ),
              TextButton.icon(onPressed: () => _addExercise(d), icon: const Icon(Icons.add), label: Text(tr(lang, 'ضيف تمرين', 'Add exercise'))),
            ]),
          ),
        const SizedBox(height: 12),
        Text(tr(lang, 'العميل هيستلم البرنامج فوراً ومش هيقدر يعدّله غير بيك.', 'The client gets this right away and only you can change it.'), style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }
}
