import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/user_profile.dart';
import '../../core/services/food_database.dart';
import '../../core/services/meal_planner.dart';
import '../../core/services/nutrition_calculator.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'coach_desk.dart';

// Coach nutrition: the meal plan builder (targets, meals, foods from the
// Egyptian food list, live totals), the client's nutrition tab, the meal plan
// library, and the member's own plan with daily meal ticks.

// ------------------------------------------------------------------ data
class MealPlanData {
  MealPlanData(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get title => json['title'] as String;
  int get kcal => json['kcal'] as int;
  int get proteinG => json['proteinG'] as int;
  int get carbsG => json['carbsG'] as int;
  int get fatG => json['fatG'] as int;
  double? get waterL => (json['waterL'] as num?)?.toDouble();
  String get notes => json['notes'] as String? ?? '';
  bool get isActive => json['isActive'] as bool? ?? false;
  int get version => json['version'] as int? ?? 1;
  String? get coachName => json['coachName'] as String?;
  List<Map<String, dynamic>> get meals => [for (final m in json['meals'] as List) m as Map<String, dynamic>];
  Map<String, dynamic> get planned => json['planned'] as Map<String, dynamic>;
  int get timesAssigned => json['timesAssigned'] as int? ?? 0;
}

typedef ClientMealPlans = ({List<MealPlanData> items, Map<String, dynamic>? adherence});

final clientMealPlansProvider = FutureProvider.family<ClientMealPlans, String>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('/coach/clients/$clientId/meal-plans') as Map;
  return (items: [for (final x in r['items'] as List) MealPlanData(x as Map<String, dynamic>)], adherence: r['adherence'] as Map<String, dynamic>?);
});

final mealLibraryProvider = FutureProvider<List<MealPlanData>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/meal-library') as Map;
  return [for (final x in r['items'] as List) MealPlanData(x as Map<String, dynamic>)];
});

final myMealPlanProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/me/meal-plan') as Map<String, dynamic>);

String _n(num v) => v % 1 == 0 ? '${v.toInt()}' : v.toStringAsFixed(1);

/// Targets for a client from their profile, with the app's own calculator.
MacroTargets? targetsFromBasics(Map<String, dynamic> b) {
  final sex = b['sex'] as String?;
  final age = b['age'] as int?;
  final h = (b['heightCm'] as num?)?.toDouble();
  final w = (b['weightKg'] as num?)?.toDouble();
  if (sex == null || age == null || h == null || w == null) return null;
  final goal = switch (b['goal']) { 'lose_fat' => Goal.cut, 'build_muscle' => Goal.bulk, _ => Goal.tone };
  final activity = switch (b['activityLevel']) {
    'sedentary' => ActivityLevel.sedentary,
    'light' => ActivityLevel.light,
    'active' => ActivityLevel.active,
    'very_active' => ActivityLevel.veryActive,
    _ => ActivityLevel.moderate,
  };
  return NutritionCalculator.calculate(UserProfile(
      uid: 'client', name: '', sex: sex == 'female' ? Sex.female : Sex.male, age: age, heightCm: h, weightKg: w, goal: goal, level: Level.beginner, activity: activity));
}

/// One coloured bar: planned against the target.
class MacroBar extends StatelessWidget {
  const MacroBar({super.key, required this.label, required this.value, required this.target, required this.color, this.unit = 'g'});
  final String label, unit;
  final num value, target;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final ratio = target <= 0 ? 0.0 : (value / target).toDouble();
    final off = (ratio - 1).abs() > 0.1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12, color: GM.muted))),
          Text('${_n(value)} / ${_n(target)} $unit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: off ? GM.warn : GM.text)),
        ]),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(value: ratio.clamp(0, 1), minHeight: 6, backgroundColor: GM.surfaceHigh, color: color),
        ),
      ]),
    );
  }
}

Widget macroBars(String lang, Map<String, dynamic> planned, MealPlanData p) => Column(children: [
      MacroBar(label: tr(lang, 'سعرات', 'Calories'), value: planned['kcal'] as num, target: p.kcal, color: GM.accent, unit: tr(lang, 'سعر', 'kcal')),
      MacroBar(label: tr(lang, 'بروتين', 'Protein'), value: planned['protein'] as num, target: p.proteinG, color: GM.blue),
      MacroBar(label: tr(lang, 'كارب', 'Carbs'), value: planned['carbs'] as num, target: p.carbsG, color: GM.good),
      MacroBar(label: tr(lang, 'دهون', 'Fat'), value: planned['fat'] as num, target: p.fatG, color: GM.pink),
    ]);

/// Small squares, one per day: how many meals were ticked.
class AdherenceStrip extends StatelessWidget {
  const AdherenceStrip({super.key, required this.adherence, required this.lang});
  final Map<String, dynamic> adherence;
  final String lang;
  @override
  Widget build(BuildContext context) {
    final days = [for (final d in (adherence['days'] as List).reversed) d as Map<String, dynamic>];
    final pct = adherence['pct'] as int?;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(tr(lang, 'الالتزام بالأكل', 'Nutrition adherence'), style: const TextStyle(color: GM.muted, fontSize: 13))),
        Text(pct == null ? '—' : '$pct%', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: pct == null ? GM.muted : pct >= 80 ? GM.good : pct >= 50 ? GM.warn : const Color(0xFFFF7A7A))),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 4, runSpacing: 4, children: [
        for (final d in days)
          Tooltip(
            message: '${d['date']}: ${d['eaten']}/${d['meals']}',
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                color: Color.lerp(GM.surfaceHigh, GM.good, (d['meals'] as int) == 0 ? 0 : (d['eaten'] as int) / (d['meals'] as int)),
              ),
            ),
          ),
      ]),
    ]);
  }
}

// -------------------------------------------------------------- editor
class _Item {
  _Item(this.food, this.grams);
  final Food food;
  double grams;
  double get kcal => food.kcal * grams / 100;
  double get protein => food.protein * grams / 100;
  double get carbs => food.carbs * grams / 100;
  double get fat => food.fat * grams / 100;
  Map<String, dynamic> toJson() => {
        'foodId': food.id, 'nameEn': food.nameEn, 'nameAr': food.nameAr, 'grams': grams,
        'kcal': double.parse(kcal.toStringAsFixed(1)), 'protein': double.parse(protein.toStringAsFixed(1)),
        'carbs': double.parse(carbs.toStringAsFixed(1)), 'fat': double.parse(fat.toStringAsFixed(1)),
      };
}

class _Meal {
  _Meal(this.name, this.items, {this.time, this.note = ''});
  String name;
  String? time;
  String note;
  final List<_Item> items;
}

/// Write or edit a meal plan: targets (or calculate them from the client),
/// meals with foods and grams, and live totals against the targets.
class MealPlanEditor extends ConsumerStatefulWidget {
  const MealPlanEditor({super.key, this.initial, this.clientId, required this.onSave, this.forLibrary = false});
  final MealPlanData? initial;
  final String? clientId;
  final Future<dynamic> Function(Map<String, dynamic> body) onSave;
  final bool forLibrary;
  @override
  ConsumerState<MealPlanEditor> createState() => _MealPlanEditorState();
}

class _MealPlanEditorState extends ConsumerState<MealPlanEditor> {
  late final _title = TextEditingController(text: widget.initial?.title ?? '');
  late final _kcal = TextEditingController(text: '${widget.initial?.kcal ?? 2000}');
  late final _p = TextEditingController(text: '${widget.initial?.proteinG ?? 150}');
  late final _c = TextEditingController(text: '${widget.initial?.carbsG ?? 200}');
  late final _f = TextEditingController(text: '${widget.initial?.fatG ?? 67}');
  late final _water = TextEditingController(text: widget.initial?.waterL == null ? '3' : _n(widget.initial!.waterL!));
  late final _notes = TextEditingController(text: widget.initial?.notes ?? '');
  late final List<_Meal> _meals = [
    for (final m in widget.initial?.meals ?? const <Map<String, dynamic>>[])
      _Meal(m['name'] as String, [
        for (final i in m['items'] as List)
          if (foods.where((f) => f.id == (i as Map)['foodId']).firstOrNull case final f?) _Item(f, ((i as Map)['grams'] as num).toDouble()),
      ], time: m['time'] as String?, note: m['note'] as String? ?? ''),
  ];
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_title, _kcal, _p, _c, _f, _water, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  int _int(TextEditingController c) => int.tryParse(c.text.trim()) ?? 0;

  MacroTargets get _targets => MacroTargets(
      bmr: 0, tdee: 0, calories: _int(_kcal), proteinG: _int(_p), carbsG: _int(_c), fatG: _int(_f), proteinPct: 0, carbsPct: 0, fatPct: 0);

  Future<void> _fromClient() async {
    final lang = ref.read(langProvider);
    try {
      final b = await ref.read(apiProvider).get('/coach/clients/${widget.clientId}/basics') as Map<String, dynamic>;
      final t = targetsFromBasics(b);
      if (!mounted) return;
      if (t == null) {
        toast(context, tr(lang, 'العميل لسه مكملش النوع والسن والطول والوزن في بروفايله', "The client's profile is missing sex, age, height or weight"));
        return;
      }
      setState(() {
        _kcal.text = '${t.calories}';
        _p.text = '${t.proteinG}';
        _c.text = '${t.carbsG}';
        _f.text = '${t.fatG}';
      });
      toast(context, tr(lang, 'اتحسبت من بيانات العميل (${t.tdee} سعر حرق يومي)', 'Calculated from the client (${t.tdee} kcal burned a day)'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  void _suggest() {
    final lang = ref.read(langProvider);
    if (_int(_kcal) < 800) return;
    final day = MealPlanner(targets: _targets, seed: DateTime.now().millisecondsSinceEpoch).week().first;
    String name(MealType t) => switch (t) {
          MealType.breakfast => tr(lang, 'فطار', 'Breakfast'),
          MealType.lunch => tr(lang, 'غدا', 'Lunch'),
          MealType.snack => tr(lang, 'سناك', 'Snack'),
          MealType.dinner => tr(lang, 'عشا', 'Dinner'),
        };
    String time(MealType t) => switch (t) { MealType.breakfast => '09:00', MealType.lunch => '15:00', MealType.snack => '18:00', MealType.dinner => '21:00' };
    setState(() {
      _meals
        ..clear()
        ..addAll([for (final m in day.meals) _Meal(name(m.type), [for (final i in m.items) _Item(i.food, i.grams)], time: time(m.type))]);
    });
  }

  Future<void> _addFood(_Meal meal) async {
    final lang = ref.read(langProvider);
    final picked = await showModalBottomSheet<Food>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        var q = '';
        return StatefulBuilder(
          builder: (ctx, setLocal) => DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.75,
            builder: (ctx, scroll) {
              final list = foods.where((f) => q.isEmpty || f.nameAr.contains(q) || f.nameEn.toLowerCase().contains(q.toLowerCase())).toList();
              return Column(children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    autofocus: true,
                    decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'دوّر على أكلة', 'Search foods'), isDense: true),
                    onChanged: (v) => setLocal(() => q = v.trim()),
                  ),
                ),
                Expanded(
                  child: ListView(controller: scroll, children: [
                    for (final f in list)
                      ListTile(
                        title: Text(f.name(lang)),
                        subtitle: Text(tr(lang, 'لكل ١٠٠ جم: ${f.kcal.round()} سعر · ب ${_n(f.protein)} · ك ${_n(f.carbs)} · د ${_n(f.fat)}',
                            'Per 100 g: ${f.kcal.round()} kcal · P ${_n(f.protein)} · C ${_n(f.carbs)} · F ${_n(f.fat)}')),
                        onTap: () => Navigator.pop(ctx, f),
                      ),
                  ]),
                ),
              ]);
            },
          ),
        );
      },
    );
    if (picked == null) return;
    setState(() => meal.items.add(_Item(picked, (picked.minG + picked.maxG) / 2 ~/ picked.step * picked.step)));
  }

  Future<void> _editGrams(_Item i) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController(text: _n(i.grams));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(i.food.name(lang)),
        content: TextField(controller: ctl, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(suffixText: tr(lang, 'جم', 'g'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(ctl.text.replaceAll(',', '.'))), child: Text(tr(lang, 'تمام', 'OK'))),
        ],
      ),
    );
    ctl.dispose();
    if (v != null && v > 0 && v <= 2000) setState(() => i.grams = v);
  }

  Future<void> _editMeal(_Meal m) async {
    final lang = ref.read(langProvider);
    final name = TextEditingController(text: m.name);
    final time = TextEditingController(text: m.time ?? '');
    final note = TextEditingController(text: m.note);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'الوجبة', 'Meal')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'))),
          TextField(controller: time, decoration: InputDecoration(labelText: tr(lang, 'الميعاد (مثلاً 14:30)', 'Time (e.g. 14:30)'))),
          TextField(controller: note, maxLength: 300, decoration: InputDecoration(labelText: tr(lang, 'ملاحظة أو بدائل', 'Note or swaps'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'تمام', 'OK'))),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        if (name.text.trim().isNotEmpty) m.name = name.text.trim();
        final t = time.text.trim();
        m.time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t) ? t : null;
        m.note = note.text.trim();
      });
    }
    for (final c in [name, time, note]) {
      c.dispose();
    }
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    if (_title.text.trim().length < 2) return toast(context, tr(lang, 'اكتب اسم للنظام', 'Name the plan'));
    if (_int(_kcal) < 800 || _int(_kcal) > 8000) return toast(context, tr(lang, 'السعرات لازم تبقى بين 800 و 8000', 'Calories must be 800 to 8000'));
    if (_meals.isEmpty || _meals.any((m) => m.items.isEmpty)) return toast(context, tr(lang, 'كل وجبة لازم يبقى فيها أكلة واحدة على الأقل', 'Each meal needs at least one food'));
    setState(() => _busy = true);
    try {
      await widget.onSave({
        'title': _title.text.trim(), 'kcal': _int(_kcal), 'proteinG': _int(_p), 'carbsG': _int(_c), 'fatG': _int(_f),
        'waterL': double.tryParse(_water.text.replaceAll(',', '.')), 'notes': _notes.text.trim(),
        'meals': [
          for (final m in _meals) {'name': m.name, 'time': m.time, 'note': m.note, 'items': [for (final i in m.items) i.toJson()]},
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
    double sum(double Function(_Item) f) => _meals.fold(0.0, (a, m) => a + m.items.fold(0.0, (b, i) => b + f(i)));
    final planned = {'kcal': sum((i) => i.kcal).round(), 'protein': sum((i) => i.protein), 'carbs': sum((i) => i.carbs), 'fat': sum((i) => i.fat)};
    final target = MealPlanData({'kcal': _int(_kcal), 'proteinG': _int(_p), 'carbsG': _int(_c), 'fatG': _int(_f)});
    Widget num(TextEditingController c, String label) => Expanded(
          child: TextField(controller: c, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: label, isDense: true)),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(lang, 'نظام الأكل', 'Meal plan')),
        actions: [TextButton(onPressed: _busy ? null : _save, child: Text(widget.forLibrary ? tr(lang, 'حفظ في المكتبة', 'Save to library') : tr(lang, 'حفظ وإرسال', 'Save & send')))],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        TextField(controller: _title, decoration: InputDecoration(labelText: tr(lang, 'اسم النظام', 'Plan name'), hintText: tr(lang, 'تنشيف 1800 سعر', 'Cut 1800 kcal'))),
        SectionTitle(tr(lang, 'الأهداف اليومية', 'Daily targets'),
            trailing: widget.clientId == null
                ? null
                : TextButton.icon(onPressed: _fromClient, icon: const Icon(Icons.calculate_outlined, size: 18), label: Text(tr(lang, 'احسبها للعميل', 'Calculate')))),
        Row(children: [
          num(_kcal, tr(lang, 'سعرات', 'kcal')),
          const SizedBox(width: 8),
          num(_p, tr(lang, 'بروتين جم', 'Protein g')),
          const SizedBox(width: 8),
          num(_c, tr(lang, 'كارب جم', 'Carbs g')),
          const SizedBox(width: 8),
          num(_f, tr(lang, 'دهون جم', 'Fat g')),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          SizedBox(width: 110, child: TextField(controller: _water, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'مية (لتر)', 'Water (L)'), isDense: true))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: _notes, maxLines: 2, decoration: InputDecoration(labelText: tr(lang, 'تعليمات عامة', 'General notes'), isDense: true))),
        ]),
        const SizedBox(height: 12),
        Panel(border: GM.border, child: macroBars(lang, planned, target)),
        SectionTitle(tr(lang, 'الوجبات', 'Meals'),
            trailing: TextButton.icon(onPressed: _suggest, icon: const Icon(Icons.auto_awesome, size: 18), label: Text(tr(lang, 'اقترح نظام', 'Suggest a plan')))),
        if (_meals.isEmpty)
          Text(tr(lang, 'ضيف وجبات بنفسك، أو دوس "اقترح نظام" يعملك يوم كامل من الأكل المصري على قد الأهداف وانت تعدّل عليه.',
                  'Add meals yourself, or tap "Suggest a plan" for a full day of Egyptian food that fits the targets, then adjust it.'),
              style: const TextStyle(color: GM.muted)),
        for (final m in _meals)
          Card(
            margin: const EdgeInsets.only(top: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ListTile(
                title: Text('${m.name}${m.time == null ? '' : ' · ${m.time}'}', style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text('${m.items.fold(0.0, (a, i) => a + i.kcal).round()} ${tr(lang, 'سعر', 'kcal')} · ${tr(lang, 'ب', 'P')} ${_n(m.items.fold(0.0, (a, i) => a + i.protein).roundToDouble())}'
                    '${m.note.isEmpty ? '' : '\n${m.note}'}'),
                onTap: () => _editMeal(m),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) => v == 'edit' ? _editMeal(m) : setState(() => _meals.remove(m)),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text(tr(lang, 'الاسم والميعاد', 'Name and time'))),
                    PopupMenuItem(value: 'remove', child: Text(tr(lang, 'امسح الوجبة', 'Remove meal'))),
                  ],
                ),
              ),
              for (final i in m.items)
                ListTile(
                  dense: true,
                  title: Text(i.food.name(lang)),
                  subtitle: Text('${_n(i.grams)} ${tr(lang, 'جم', 'g')} · ${i.kcal.round()} ${tr(lang, 'سعر', 'kcal')} · ${tr(lang, 'ب', 'P')} ${_n(double.parse(i.protein.toStringAsFixed(1)))}'),
                  onTap: () => _editGrams(i),
                  trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => setState(() => m.items.remove(i))),
                ),
              TextButton.icon(onPressed: () => _addFood(m), icon: const Icon(Icons.add), label: Text(tr(lang, 'ضيف أكلة', 'Add food'))),
            ]),
          ),
        if (_meals.length < 12) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => setState(() => _meals.add(_Meal(tr(lang, 'وجبة ${_meals.length + 1}', 'Meal ${_meals.length + 1}'), []))),
            icon: const Icon(Icons.add),
            label: Text(tr(lang, 'ضيف وجبة', 'Add a meal')),
          ),
        ],
      ]),
    );
  }
}

// --------------------------------------------------- client nutrition tab
/// The coach's view of a client's nutrition: adherence, the current plan,
/// and older ones.
class ClientNutrition extends ConsumerWidget {
  const ClientNutrition({super.key, required this.clientId});
  final String clientId;

  Future<void> _new(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final library = await ref.read(mealLibraryProvider.future).catchError((_) => <MealPlanData>[]);
    if (!context.mounted) return;
    MealPlanData? start;
    if (library.isNotEmpty) {
      final picked = await showModalBottomSheet<(MealPlanData?,)>(
        context: context,
        builder: (ctx) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            ListTile(leading: const Icon(Icons.edit_note), title: Text(tr(lang, 'نظام جديد من الأول', 'A new plan from scratch')), onTap: () => Navigator.pop(ctx, (null,))),
            ListTile(title: Text(tr(lang, 'من مكتبتي', 'From my library'), style: Theme.of(ctx).textTheme.titleMedium)),
            for (final p in library) ListTile(title: Text(p.title), subtitle: Text('${p.kcal} ${tr(lang, 'سعر', 'kcal')} · ${p.meals.length} ${tr(lang, 'وجبات', 'meals')}'), onTap: () => Navigator.pop(ctx, (p,))),
          ]),
        ),
      );
      if (picked == null || !context.mounted) return;
      start = picked.$1;
    }
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => MealPlanEditor(initial: start, clientId: clientId, onSave: (body) => ref.read(apiProvider).post('/coach/clients/$clientId/meal-plans', body)),
    ));
    if (saved == true) {
      ref.invalidate(clientMealPlansProvider(clientId));
      refreshCoachDesk(ref);
    }
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, MealPlanData p) async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => MealPlanEditor(initial: p, clientId: clientId, onSave: (body) => ref.read(apiProvider).put('/coach/clients/$clientId/meal-plans/${p.id}', body)),
    ));
    if (saved == true) ref.invalidate(clientMealPlansProvider(clientId));
  }

  Future<void> _saveToLibrary(BuildContext context, WidgetRef ref, MealPlanData p) async {
    final lang = ref.read(langProvider);
    try {
      await ref.read(apiProvider).post('/coach/clients/$clientId/meal-plans/${p.id}/save-to-library');
      ref.invalidate(mealLibraryProvider);
      if (context.mounted) toast(context, tr(lang, 'اتحفظ في مكتبتك', 'Saved to your library'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(clientMealPlansProvider(clientId)),
      onRetry: () => ref.invalidate(clientMealPlansProvider(clientId)),
      builder: (data) {
        final active = data.items.where((p) => p.isActive).firstOrNull;
        final older = data.items.where((p) => !p.isActive).toList();
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(clientMealPlansProvider(clientId)),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            FilledButton.icon(onPressed: () => _new(context, ref), icon: const Icon(Icons.restaurant_menu), label: Text(tr(lang, 'اعمل نظام أكل للعميل', 'Write a meal plan for this client'))),
            if (data.adherence != null) ...[const SizedBox(height: 12), Panel(child: AdherenceStrip(adherence: data.adherence!, lang: lang))],
            if (active == null) ...[
              const SizedBox(height: 12),
              Text(tr(lang, 'العميل لسه معندوش نظام أكل منك.', "This client doesn't have a meal plan from you yet."), style: const TextStyle(color: GM.muted)),
            ],
            if (active != null) ...[
              SectionTitle(tr(lang, 'النظام الحالي', 'Current plan'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(tooltip: tr(lang, 'احفظ في مكتبتي', 'Save to my library'), icon: const Icon(Icons.bookmark_add_outlined), onPressed: () => _saveToLibrary(context, ref, active)),
                    IconButton(tooltip: tr(lang, 'عدّل', 'Edit'), icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(context, ref, active)),
                  ])),
              MealPlanView(plan: active),
            ],
            if (older.isNotEmpty) SectionTitle(tr(lang, 'أنظمة قديمة', 'Older plans')),
            for (final p in older) Card(child: ListTile(title: Text(p.title), subtitle: Text('${p.kcal} ${tr(lang, 'سعر', 'kcal')} · v${p.version}'))),
          ]),
        );
      },
    );
  }
}

/// A plan as both sides read it. With [eaten] and [onToggle], each meal can
/// be ticked.
class MealPlanView extends ConsumerWidget {
  const MealPlanView({super.key, required this.plan, this.eaten, this.onToggle});
  final MealPlanData plan;
  final Set<int>? eaten;
  final void Function(int index, bool eaten)? onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Panel(
        border: GM.border,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(plan.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            Pill('${plan.kcal} ${tr(lang, 'سعر', 'kcal')}', fg: GM.accent),
            Pill('${tr(lang, 'بروتين', 'Protein')} ${plan.proteinG}${tr(lang, 'جم', 'g')}', fg: GM.blue),
            Pill('${tr(lang, 'كارب', 'Carbs')} ${plan.carbsG}${tr(lang, 'جم', 'g')}', fg: GM.good),
            Pill('${tr(lang, 'دهون', 'Fat')} ${plan.fatG}${tr(lang, 'جم', 'g')}', fg: GM.pink),
            if (plan.waterL != null) Pill('💧 ${_n(plan.waterL!)} ${tr(lang, 'لتر', 'L')}'),
          ]),
          if (plan.notes.isNotEmpty) ...[const SizedBox(height: 8), Text(plan.notes, style: const TextStyle(color: GM.muted, height: 1.4))],
        ]),
      ),
      for (final (i, m) in plan.meals.indexed)
        Card(
          margin: const EdgeInsets.only(top: 8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(
                  child: Text('${m['name']}${m['time'] == null ? '' : ' · ${m['time']}'}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                ),
                Text('${(m['items'] as List).fold<num>(0, (a, x) => a + ((x as Map)['kcal'] as num)).round()} ${tr(lang, 'سعر', 'kcal')}', style: const TextStyle(color: GM.muted, fontSize: 12)),
                if (onToggle != null)
                  Checkbox(value: eaten?.contains(i) ?? false, onChanged: (v) => onToggle!(i, v ?? false)),
              ]),
              for (final x in m['items'] as List)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('• ${lang == 'ar' ? (x as Map)['nameAr'] : (x as Map)['nameEn']} — ${_n(x['grams'] as num)} ${tr(lang, 'جم', 'g')}', style: const TextStyle(height: 1.5)),
                ),
              if ((m['note'] as String? ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(m['note'] as String, style: const TextStyle(color: GM.muted, fontSize: 12))),
            ]),
          ),
        ),
    ]);
  }
}

// ------------------------------------------------------------- library
Future<void> assignMealLibrary(BuildContext context, WidgetRef ref, MealPlanData lib) async {
  final lang = ref.read(langProvider);
  final roster = await ref.read(coachRosterProvider.future);
  final active = roster.items.where((r) => r.status == 'active').toList();
  if (!context.mounted) return;
  if (active.isEmpty) return toast(context, tr(lang, 'معندكش عملاء نشطين', 'You have no active clients'));
  final picked = <String>{};
  final ids = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (ctx, scroll) => Column(children: [
          ListTile(
            title: Text(tr(lang, 'ابعت "${lib.title}" لـ', 'Send "${lib.title}" to'), style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(tr(lang, 'هيبقى نظام الأكل الحالي لكل عميل تختاره', "It becomes each client's current meal plan")),
            trailing: TextButton(
              onPressed: () => setLocal(() => picked.length == active.length ? picked.clear() : picked.addAll(active.map((r) => r.clientUserId))),
              child: Text(tr(lang, 'الكل', 'All')),
            ),
          ),
          Expanded(
            child: ListView(controller: scroll, children: [
              for (final r in active)
                CheckboxListTile(
                  value: picked.contains(r.clientUserId),
                  title: Text(r.name),
                  subtitle: Text(r.json['mealPlanTitle'] as String? ?? tr(lang, 'من غير نظام أكل', 'No meal plan')),
                  onChanged: (v) => setLocal(() => v == true ? picked.add(r.clientUserId) : picked.remove(r.clientUserId)),
                ),
            ]),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, picked.toList()), child: Text(tr(lang, 'ابعت لـ ${picked.length}', 'Send to ${picked.length}'))),
              ),
            ),
          ),
        ]),
      ),
    ),
  );
  if (ids == null || ids.isEmpty) return;
  try {
    final r = await ref.read(apiProvider).post('/coach/meal-library/${lib.id}/assign', {'clientIds': ids}) as Map;
    ref.invalidate(mealLibraryProvider);
    refreshCoachDesk(ref);
    for (final id in ids) {
      ref.invalidate(clientMealPlansProvider(id));
    }
    if (context.mounted) toast(context, tr(lang, 'النظام اتبعت لـ ${(r['assigned'] as List).length} عميل', 'Sent to ${(r['assigned'] as List).length} client(s)'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

class MealLibraryScreen extends ConsumerWidget {
  const MealLibraryScreen({super.key});

  Future<void> _open(BuildContext context, WidgetRef ref, [MealPlanData? p]) async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => MealPlanEditor(
        initial: p,
        forLibrary: true,
        onSave: (body) => p == null ? ref.read(apiProvider).post('/coach/meal-library', body) : ref.read(apiProvider).put('/coach/meal-library/${p.id}', body),
      ),
    ));
    if (saved == true) ref.invalidate(mealLibraryProvider);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, MealPlanData p) async {
    try {
      await ref.read(apiProvider).delete('/coach/meal-library/${p.id}');
      ref.invalidate(mealLibraryProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'أنظمة الأكل', 'Meal plans'))),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _open(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'نظام جديد', 'New plan'))),
      body: AsyncView(
        ref.watch(mealLibraryProvider),
        onRetry: () => ref.invalidate(mealLibraryProvider),
        builder: (items) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
          Text(tr(lang, 'اعمل أنظمة جاهزة (تنشيف، تضخيم، نباتي...) وابعتها لكذا عميل مرة واحدة.', 'Keep ready plans (cut, bulk, vegetarian...) and send them to many clients at once.'),
              style: const TextStyle(color: GM.muted)),
          const SizedBox(height: 12),
          if (items.isEmpty) Panel(child: Text(tr(lang, 'لسه معندكش أنظمة محفوظة.', 'No saved plans yet.'))),
          for (final p in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Panel(
                onTap: () => _open(context, ref, p),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(p.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(tr(lang, '${p.kcal} سعر · ${p.meals.length} وجبات · اتبعت ${p.timesAssigned} مرة', '${p.kcal} kcal · ${p.meals.length} meals · sent ${p.timesAssigned} times'),
                          style: const TextStyle(color: GM.muted, fontSize: 12)),
                    ]),
                  ),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                    onPressed: () => assignMealLibrary(context, ref, p),
                    child: Text(tr(lang, 'ابعت', 'Send')),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) => v == 'edit' ? _open(context, ref, p) : _delete(context, ref, p),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(tr(lang, 'عدّل', 'Edit'))),
                      PopupMenuItem(value: 'delete', child: Text(tr(lang, 'امسح', 'Delete'))),
                    ],
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------ member side
/// On the member's nutrition tab: their coach's plan and today's ticks.
class CoachMealPlanCard extends ConsumerWidget {
  const CoachMealPlanCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final d = ref.watch(myMealPlanProvider).value;
    final plan = d?['plan'] as Map<String, dynamic>?;
    if (plan == null) return const SizedBox.shrink();
    final p = MealPlanData(plan);
    final eaten = (d!['eatenToday'] as List).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Panel(
        border: GM.accent,
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyMealPlanScreen())),
        child: Row(children: [
          const Icon(Icons.restaurant_menu, color: GM.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(lang, 'نظام الأكل من ${p.coachName ?? 'الكوتش'}', 'Meal plan from ${p.coachName ?? 'your coach'}'), style: const TextStyle(color: GM.muted, fontSize: 12)),
              Text(p.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              Text(tr(lang, 'النهارده: $eaten من ${p.meals.length} وجبات', 'Today: $eaten of ${p.meals.length} meals'), style: const TextStyle(fontSize: 12)),
            ]),
          ),
          const Icon(Icons.chevron_left, color: GM.faint),
        ]),
      ),
    );
  }
}

class MyMealPlanScreen extends ConsumerStatefulWidget {
  const MyMealPlanScreen({super.key});
  @override
  ConsumerState<MyMealPlanScreen> createState() => _MyMealPlanScreenState();
}

class _MyMealPlanScreenState extends ConsumerState<MyMealPlanScreen> {
  Set<int>? _eaten;

  Future<void> _toggle(String today, int i, bool v) async {
    final before = _eaten ?? {};
    setState(() => _eaten = {...before}..removeWhere((x) => x == i)..addAll(v ? [i] : []));
    try {
      final r = await ref.read(apiProvider).put('/me/meal-plan/checks/$today', {'mealIndex': i, 'eaten': v}) as Map;
      if (mounted) setState(() => _eaten = {for (final x in r['eaten'] as List) x as int});
      ref.invalidate(myMealPlanProvider);
    } catch (e) {
      if (mounted) {
        setState(() => _eaten = before);
        showError(context, ref, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'نظام الأكل', 'Meal plan'))),
      body: AsyncView(
        ref.watch(myMealPlanProvider),
        onRetry: () => ref.invalidate(myMealPlanProvider),
        builder: (d) {
          final plan = d['plan'] as Map<String, dynamic>?;
          if (plan == null) return Center(child: Text(tr(lang, 'مفيش نظام أكل من كوتش دلوقتي.', 'No meal plan from a coach right now.')));
          final eaten = _eaten ?? {for (final x in d['eatenToday'] as List) x as int};
          final today = d['today'] as String;
          return RefreshIndicator(
            onRefresh: () async {
              setState(() => _eaten = null);
              ref.invalidate(myMealPlanProvider);
            },
            child: ListView(padding: const EdgeInsets.all(16), children: [
              if (d['adherence'] != null) Panel(child: AdherenceStrip(adherence: d['adherence'] as Map<String, dynamic>, lang: lang)),
              const SizedBox(height: 8),
              Text(tr(lang, 'علّم على كل وجبة كلتها، الكوتش بيشوف التزامك.', 'Tick each meal you ate; your coach sees how you are doing.'), style: const TextStyle(color: GM.muted, fontSize: 12)),
              const SizedBox(height: 8),
              MealPlanView(plan: MealPlanData(plan), eaten: eaten, onToggle: (i, v) => _toggle(today, i, v)),
            ]),
          );
        },
      ),
    );
  }
}
