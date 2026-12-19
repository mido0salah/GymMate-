import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/services/diary_math.dart';
import '../../core/services/food_database.dart';
import '../../core/services/nutrition_calculator.dart';
import '../ai/ai_screens.dart' show aiErrorText;
import '../platform_app.dart' show toUserProfile;
import '../state.dart';
import '../ui.dart';

// The member's food diary and water: what they actually ate against their
// targets. Foods come from the Egyptian list, from a description in their own
// words (AI), or typed in by hand.

String _ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
const _meals = ['breakfast', 'lunch', 'dinner', 'snack'];
String mealName(String m, String lang) => switch (m) {
      'breakfast' => tr(lang, 'فطار', 'Breakfast'),
      'lunch' => tr(lang, 'غدا', 'Lunch'),
      'dinner' => tr(lang, 'عشا', 'Dinner'),
      _ => tr(lang, 'سناك', 'Snack'),
    };

/// A reasonable meal for the time of day, so adding is one tap less.
String mealNow([DateTime? at]) {
  final h = (at ?? DateTime.now()).hour;
  if (h < 11) return 'breakfast';
  if (h < 17) return 'lunch';
  if (h < 22) return 'dinner';
  return 'snack';
}

class DiaryEntry {
  DiaryEntry(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get meal => json['meal'] as String;
  String get name => json['name'] as String;
  double? get grams => (json['grams'] as num?)?.toDouble();
  double get calories => (json['calories'] as num).toDouble();
  double get proteinG => (json['proteinG'] as num).toDouble();
  double get carbsG => (json['carbsG'] as num).toDouble();
  double get fatG => (json['fatG'] as num).toDouble();
  String get source => json['source'] as String;
}

class DiaryDay {
  DiaryDay(this.json);
  final Map<String, dynamic> json;
  List<DiaryEntry> get entries => [for (final e in json['entries'] as List) DiaryEntry(e as Map<String, dynamic>)];
  Map<String, dynamic> get _t => json['totals'] as Map<String, dynamic>;
  double get calories => (_t['calories'] as num).toDouble();
  double get proteinG => (_t['proteinG'] as num).toDouble();
  double get carbsG => (_t['carbsG'] as num).toDouble();
  double get fatG => (_t['fatG'] as num).toDouble();
  int get waterMl => json['waterMl'] as int;
}

final foodDiaryProvider = FutureProvider.family<DiaryDay, String>((ref, date) async {
  final res = await ref.watch(apiProvider).get('/me/food-log', query: {'date': date});
  return DiaryDay(res as Map<String, dynamic>);
});

MacroTargets? _targets(WidgetRef ref) {
  final p = toUserProfile(ref.watch(meProvider).value);
  return p == null ? null : NutritionCalculator.calculate(p);
}

int _waterGoal(WidgetRef ref) => waterTargetMl(toUserProfile(ref.watch(meProvider).value)?.weightKg);

/// Today's diary at a glance, on the nutrition tab.
class FoodDiaryCard extends ConsumerWidget {
  const FoodDiaryCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final today = _ymd(DateTime.now());
    final day = ref.watch(foodDiaryProvider(today)).value;
    final t = _targets(ref);
    final eaten = day?.calories.round() ?? 0;
    final goal = t?.calories;
    final water = day?.waterMl ?? 0;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ListTile(
        leading: const Icon(Icons.restaurant_menu, size: 32),
        title: Text(tr(lang, 'يومياتك النهارده', "Today's food diary")),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(goal == null ? tr(lang, '$eaten سعر', '$eaten kcal') : tr(lang, '$eaten من $goal سعر · 💧 ${water ~/ 250} كوباية', '$eaten of $goal kcal · 💧 ${water ~/ 250} glasses')),
          if (goal != null) Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(value: (eaten / goal).clamp(0, 1).toDouble())),
        ]),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FoodDiaryScreen())),
      ),
    );
  }
}

class FoodDiaryScreen extends ConsumerStatefulWidget {
  const FoodDiaryScreen({super.key});
  @override
  ConsumerState<FoodDiaryScreen> createState() => _FoodDiaryScreenState();
}

class _FoodDiaryScreenState extends ConsumerState<FoodDiaryScreen> {
  DateTime _date = DateTime.now();
  bool _busy = false;

  String get _key => _ymd(_date);
  bool get _isToday => _key == _ymd(DateTime.now());

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
      ref.invalidate(foodDiaryProvider(_key));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _water(int ml) => _run(() => ref.read(apiProvider).put('/me/water', {'date': _key, 'ml': ml.clamp(0, 15000)}));

  Future<void> _add(String meal) async {
    final added = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AddFoodSheet(meal: meal),
    );
    if (added == null || added.isEmpty) return;
    await _run(() async {
      for (final a in added) {
        await ref.read(apiProvider).post('/me/food-log', {'clientId': newId(), 'date': _key, ...a});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final day = ref.watch(foodDiaryProvider(_key));
    final t = _targets(ref);
    final waterGoal = _waterGoal(ref);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'يوميات الأكل', 'Food diary'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : () => _add(mealNow()),
        icon: const Icon(Icons.add),
        label: Text(tr(lang, 'سجّل أكل', 'Log food')),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
        Row(children: [
          IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => setState(() => _date = _date.subtract(const Duration(days: 1)))),
          Expanded(
            child: Text(
              _isToday ? tr(lang, 'النهارده', 'Today') : DateFormat.MMMEd(lang).format(_date),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ),
          IconButton(icon: const Icon(Icons.chevron_right), onPressed: _isToday ? null : () => setState(() => _date = _date.add(const Duration(days: 1)))),
        ]),
        AsyncView(
          day,
          onRetry: () => ref.invalidate(foodDiaryProvider(_key)),
          builder: (d) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _Totals(day: d, targets: t, lang: lang),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  const Text('💧', style: TextStyle(fontSize: 28)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(lang, 'المية: ${d.waterMl} من $waterGoal مل', 'Water: ${d.waterMl} of $waterGoal ml')),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: (d.waterMl / waterGoal).clamp(0, 1).toDouble()),
                    ]),
                  ),
                  IconButton(tooltip: tr(lang, 'شيل كوباية', 'Remove a glass'), onPressed: _busy || d.waterMl == 0 ? null : () => _water(d.waterMl - 250), icon: const Icon(Icons.remove_circle_outline)),
                  IconButton.filledTonal(tooltip: tr(lang, 'كوباية 250 مل', 'Glass, 250 ml'), onPressed: _busy ? null : () => _water(d.waterMl + 250), icon: const Icon(Icons.add)),
                ]),
              ),
            ),
            for (final m in _meals) _mealCard(m, d.entries.where((e) => e.meal == m).toList(), lang),
          ]),
        ),
      ]),
    );
  }

  Widget _mealCard(String meal, List<DiaryEntry> entries, String lang) {
    final kcal = entries.fold<double>(0, (a, e) => a + e.calories).round();
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          title: Text(mealName(meal, lang), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: entries.isEmpty ? null : Text(tr(lang, '$kcal سعر', '$kcal kcal')),
          trailing: IconButton(tooltip: tr(lang, 'إضافة', 'Add'), icon: const Icon(Icons.add_circle_outline), onPressed: _busy ? null : () => _add(meal)),
        ),
        for (final e in entries)
          ListTile(
            dense: true,
            leading: Icon(e.source == 'ai' ? Icons.auto_awesome : e.source == 'list' ? Icons.restaurant : Icons.edit_note, size: 20),
            title: Text(e.grams == null ? e.name : '${e.name} · ${fmtKg(e.grams!)} ${tr(lang, 'ج', 'g')}'),
            subtitle: Text(tr(lang, '${e.calories.round()} سعر · بروتين ${fmtKg(e.proteinG)} · كارب ${fmtKg(e.carbsG)} · دهون ${fmtKg(e.fatG)}',
                '${e.calories.round()} kcal · P ${fmtKg(e.proteinG)} · C ${fmtKg(e.carbsG)} · F ${fmtKg(e.fatG)}')),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: _busy ? null : () => _run(() => ref.read(apiProvider).delete('/me/food-log/${e.id}')),
            ),
          ),
      ]),
    );
  }
}

class _Totals extends StatelessWidget {
  const _Totals({required this.day, required this.targets, required this.lang});
  final DiaryDay day;
  final MacroTargets? targets;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final t = targets;
    final theme = Theme.of(context);
    Widget bar(String label, double v, int? goal, Color c) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(goal == null ? '$label ${fmtKg(v)}' : '$label ${fmtKg(v)} / $goal'),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: goal == null || goal == 0 ? 0 : (v / goal).clamp(0, 1).toDouble(), color: c),
          ]),
        );
    final left = t == null ? null : t.calories - day.calories.round();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${day.calories.round()}${t == null ? '' : ' / ${t.calories}'} ${tr(lang, 'سعر', 'kcal')}', style: theme.textTheme.headlineSmall),
          if (left != null)
            Text(left >= 0 ? tr(lang, 'فاضلك $left سعر', '$left kcal left') : tr(lang, 'زوّدت ${-left} سعر عن هدفك', '${-left} kcal over your target'),
                style: TextStyle(color: left >= 0 ? theme.colorScheme.primary : theme.colorScheme.error)),
          bar(tr(lang, 'بروتين (ج)', 'Protein (g)'), day.proteinG, t?.proteinG, Colors.redAccent),
          bar(tr(lang, 'كارب (ج)', 'Carbs (g)'), day.carbsG, t?.carbsG, Colors.amber),
          bar(tr(lang, 'دهون (ج)', 'Fat (g)'), day.fatG, t?.fatG, Colors.blueAccent),
        ]),
      ),
    );
  }
}

/// Add foods to a meal: from the Egyptian list, by describing it (AI), or by hand.
class _AddFoodSheet extends ConsumerStatefulWidget {
  const _AddFoodSheet({required this.meal});
  final String meal;
  @override
  ConsumerState<_AddFoodSheet> createState() => _AddFoodSheetState();
}

class _AddFoodSheetState extends ConsumerState<_AddFoodSheet> {
  late String _meal = widget.meal;
  int _tab = 0;
  final _search = TextEditingController();
  final _describe = TextEditingController();
  final _name = TextEditingController();
  final _kcal = TextEditingController();
  final _p = TextEditingController();
  final _c = TextEditingController();
  final _f = TextEditingController();
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>>? _estimate;

  @override
  void dispose() {
    for (final c in [_search, _describe, _name, _kcal, _p, _c, _f]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickFood(Food f) async {
    final lang = ref.read(langProvider);
    var grams = ((f.minG + f.maxG) / 2 / f.step).round() * f.step;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        final p = portionOf(f, grams);
        return AlertDialog(
          title: Text(f.name(lang)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('${fmtKg(grams)} ${tr(lang, 'جرام', 'g')}', style: Theme.of(ctx).textTheme.headlineSmall),
            Slider(
              value: grams.clamp(f.step, f.maxG * 2),
              min: f.step,
              max: f.maxG * 2,
              divisions: ((f.maxG * 2 - f.step) / f.step).round().clamp(1, 400),
              onChanged: (v) => setLocal(() => grams = (v / f.step).round() * f.step),
            ),
            Text(tr(lang, '${p.calories.round()} سعر · بروتين ${fmtKg(p.protein)} · كارب ${fmtKg(p.carbs)} · دهون ${fmtKg(p.fat)}',
                '${p.calories.round()} kcal · P ${fmtKg(p.protein)} · C ${fmtKg(p.carbs)} · F ${fmtKg(p.fat)}')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'إضافة', 'Add'))),
          ],
        );
      }),
    );
    if (ok != true || !mounted) return;
    final p = portionOf(f, grams);
    Navigator.pop(context, [
      {
        'meal': _meal, 'name': f.name(lang), 'foodId': f.id, 'grams': grams, 'calories': p.calories, 'proteinG': p.protein, 'carbsG': p.carbs, 'fatG': p.fat,
        'source': 'list',
      },
    ]);
  }

  Future<void> _estimateFood() async {
    final text = _describe.text.trim();
    if (text.length < 2) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await ref.read(apiProvider).post('/me/ai/food-estimate', {'text': text}) as Map<String, dynamic>;
      setState(() => _estimate = [for (final i in res['items'] as List) i as Map<String, dynamic>]);
    } catch (e) {
      setState(() => _error = aiErrorText(e, ref.read(langProvider)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _photo(ImageSource source) async {
    final lang = ref.read(langProvider);
    final XFile? img;
    try {
      img = await ImagePicker().pickImage(source: source, maxWidth: 1024, maxHeight: 1024, imageQuality: 70);
    } catch (_) {
      setState(() => _error = tr(lang, 'مش قادرين نفتح الكاميرا', "Couldn't open the camera"));
      return;
    }
    if (img == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await img.readAsBytes();
      final type = const {'image/png', 'image/webp'}.contains(img.mimeType) ? img.mimeType! : 'image/jpeg';
      final res = await ref.read(apiProvider).post('/me/ai/food-photo', {'mediaType': type, 'imageBase64': base64Encode(bytes), 'note': _describe.text.trim()}) as Map<String, dynamic>;
      setState(() => _estimate = [for (final i in res['items'] as List) i as Map<String, dynamic>]);
    } catch (e) {
      setState(() => _error = aiErrorText(e, lang));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _saveEstimate() {
    final lang = ref.read(langProvider);
    final items = (_estimate ?? const []).where((i) => (i['calories'] as num) > 0).toList();
    if (items.isEmpty) return;
    Navigator.pop(context, [
      for (final i in items)
        {
          'meal': _meal, 'name': (lang == 'ar' ? i['nameAr'] : i['nameEn']) as String, 'grams': i['grams'], 'calories': i['calories'],
          'proteinG': i['proteinG'], 'carbsG': i['carbsG'], 'fatG': i['fatG'], 'source': 'ai',
        },
    ]);
  }

  void _saveManual() {
    double n(TextEditingController c) => double.tryParse(c.text.replaceAll(',', '.')) ?? 0;
    final name = _name.text.trim();
    final kcal = n(_kcal);
    if (name.isEmpty || kcal <= 0 || kcal > 10000) {
      setState(() => _error = tr(ref.read(langProvider), 'اكتب الاسم والسعرات', 'Enter a name and calories'));
      return;
    }
    Navigator.pop(context, [
      {'meal': _meal, 'name': name, 'calories': kcal, 'proteinG': n(_p).clamp(0, 1000), 'carbsG': n(_c).clamp(0, 1500), 'fatG': n(_f).clamp(0, 1000), 'source': 'manual'},
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final results = searchFoods(_search.text);
    return Padding(
      padding: EdgeInsets.only(left: 16, right: 16, bottom: MediaQuery.of(context).viewInsets.bottom + 16),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 6, children: [
            for (final m in _meals) ChoiceChip(label: Text(mealName(m, lang)), selected: _meal == m, onSelected: (_) => setState(() => _meal = m)),
          ]),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: [
              ButtonSegment(value: 0, icon: const Icon(Icons.list), label: Text(tr(lang, 'من القايمة', 'From list'))),
              ButtonSegment(value: 1, icon: const Icon(Icons.auto_awesome), label: Text(tr(lang, 'اوصف أكلك', 'Describe it'))),
              ButtonSegment(value: 2, icon: const Icon(Icons.edit), label: Text(tr(lang, 'يدوي', 'Manual'))),
            ],
            selected: {_tab},
            onSelectionChanged: (s) => setState(() {
              _tab = s.first;
              _error = null;
            }),
          ),
          const SizedBox(height: 12),
          if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: theme.colorScheme.error))),
          Expanded(
            child: switch (_tab) {
              0 => Column(children: [
                  TextField(
                    controller: _search,
                    decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'دوّر: فراخ، رز، فول...', 'Search: chicken, rice, ful...')),
                    onChanged: (_) => setState(() {}),
                  ),
                  Expanded(
                    child: ListView(children: [
                      for (final f in results)
                        ListTile(
                          title: Text(f.name(lang)),
                          subtitle: Text(tr(lang, '${f.kcal.round()} سعر لكل 100 ج · بروتين ${fmtKg(f.protein)}', '${f.kcal.round()} kcal per 100 g · protein ${fmtKg(f.protein)}')),
                          onTap: () => _pickFood(f),
                        ),
                    ]),
                  ),
                ]),
              1 => ListView(children: [
                  Text(tr(lang, 'صوّر طبقك أو اكتب اللي كلته بالعامية، وإحنا نحسب السعرات', 'Snap your plate or write what you ate, and we will estimate it')),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _describe,
                    maxLines: 3,
                    maxLength: 400,
                    decoration: InputDecoration(hintText: tr(lang, 'مثلاً: طبق كشري صغير وكوباية عصير قصب', 'e.g. a small plate of koshari and a sugarcane juice')),
                  ),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : () => _photo(ImageSource.camera),
                        icon: const Icon(Icons.photo_camera_outlined),
                        label: Text(tr(lang, 'صوّر الأكل', 'Snap a photo')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.outlined(
                      tooltip: tr(lang, 'صورة من المعرض', 'From gallery'),
                      onPressed: _busy ? null : () => _photo(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _busy ? null : _estimateFood,
                    icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
                    label: Text(tr(lang, 'احسب', 'Estimate')),
                  ),
                  if (_estimate != null) ...[
                    const SizedBox(height: 12),
                    for (final i in _estimate!)
                      ListTile(
                        dense: true,
                        title: Text('${lang == 'ar' ? i['nameAr'] : i['nameEn']} · ${i['grams']} ${tr(lang, 'ج', 'g')}'),
                        subtitle: Text(tr(lang, '${i['calories']} سعر · بروتين ${i['proteinG']} · كارب ${i['carbsG']} · دهون ${i['fatG']}',
                            '${i['calories']} kcal · P ${i['proteinG']} · C ${i['carbsG']} · F ${i['fatG']}')),
                        trailing: IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => _estimate!.remove(i))),
                      ),
                    Text(tr(lang, 'ده تقدير تقريبي. شيل أي حاجة مش صح.', "It's an estimate. Remove anything that's wrong."), style: theme.textTheme.bodySmall),
                    const SizedBox(height: 8),
                    FilledButton(onPressed: _estimate!.isEmpty ? null : _saveEstimate, child: Text(tr(lang, 'سجّل', 'Log it'))),
                  ],
                ]),
              _ => ListView(children: [
                  TextField(controller: _name, decoration: InputDecoration(labelText: tr(lang, 'الأكلة', 'Food'))),
                  TextField(controller: _kcal, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'السعرات', 'Calories'))),
                  Row(children: [
                    for (final (c, l) in [(_p, tr(lang, 'بروتين', 'Protein')), (_c, tr(lang, 'كارب', 'Carbs')), (_f, tr(lang, 'دهون', 'Fat'))])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: TextField(controller: c, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: '$l (${tr(lang, 'ج', 'g')})')),
                        ),
                      ),
                  ]),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _saveManual, child: Text(tr(lang, 'سجّل', 'Log it'))),
                ]),
            },
          ),
        ]),
      ),
    );
  }
}

/// The last 7 days of a client's food diary, for their coach.
final clientDiaryProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, clientId) async {
  final res = await ref.watch(apiProvider).get('/coach/clients/$clientId/food-log/summary', query: {'days': '7'}) as Map<String, dynamic>;
  return [for (final d in res['items'] as List) d as Map<String, dynamic>];
});

class ClientDiaryCard extends ConsumerWidget {
  const ClientDiaryCard({super.key, required this.clientId});
  final String clientId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final days = ref.watch(clientDiaryProvider(clientId)).value;
    if (days == null) return const SizedBox.shrink();
    final logged = days.where((d) => (d['entries'] as int) > 0).toList();
    final avg = logged.isEmpty ? 0 : logged.fold<num>(0, (a, d) => a + (d['calories'] as num)) ~/ logged.length;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ExpansionTile(
        leading: const Icon(Icons.restaurant_menu),
        title: Text(tr(lang, 'يوميات أكل العميل (آخر 7 أيام)', "Client's food diary (last 7 days)")),
        subtitle: Text(logged.isEmpty
            ? tr(lang, 'مسجّلش أكل الأسبوع ده', 'Nothing logged this week')
            : tr(lang, '${logged.length} يوم متسجل · متوسط $avg سعر', '${logged.length} days logged · avg $avg kcal')),
        children: [
          for (final d in days.reversed)
            ListTile(
              dense: true,
              title: Text(d['date'] as String),
              subtitle: (d['entries'] as int) == 0
                  ? Text(tr(lang, 'مفيش تسجيل', 'Not logged'))
                  : Text(tr(lang, '${d['calories']} سعر · بروتين ${d['proteinG']} · كارب ${d['carbsG']} · دهون ${d['fatG']}',
                      '${d['calories']} kcal · P ${d['proteinG']} · C ${d['carbsG']} · F ${d['fatG']}')),
              trailing: Text('💧 ${d['waterMl']}'),
            ),
        ],
      ),
    );
  }
}
