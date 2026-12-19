import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Coach part 4: daily habits the coach sets and the client ticks, and the
// coach's automatic messages.

final clientHabitsProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, clientId) async => await ref.watch(apiProvider).get('/coach/clients/$clientId/habits') as Map<String, dynamic>);
final myHabitsProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/me/habits') as Map<String, dynamic>);
final automationsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/automations') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

String _num(num v) => v % 1 == 0 ? '${v.toInt()}' : v.toStringAsFixed(1);

/// "8 cups" for a count habit, nothing for a yes/no one.
String habitTarget(Map<String, dynamic> h) => h['kind'] == 'count' ? '${_num(h['target'] as num)} ${h['unit']}'.trim() : '';

// ------------------------------------------------------------ presets
typedef _Preset = ({String ar, String en, String kind, num target, String unitAr, String unitEn, IconData icon});
const List<_Preset> _presets = [
  (ar: 'اشرب مية', en: 'Drink water', kind: 'count', target: 8, unitAr: 'كوباية', unitEn: 'cups', icon: Icons.water_drop_outlined),
  (ar: 'مشي', en: 'Steps', kind: 'count', target: 8000, unitAr: 'خطوة', unitEn: 'steps', icon: Icons.directions_walk),
  (ar: 'نوم', en: 'Sleep', kind: 'count', target: 7, unitAr: 'ساعات', unitEn: 'hours', icon: Icons.bedtime_outlined),
  (ar: 'بروتين', en: 'Protein', kind: 'count', target: 140, unitAr: 'جرام', unitEn: 'g', icon: Icons.egg_outlined),
  (ar: 'من غير سكر', en: 'No sugar', kind: 'check', target: 1, unitAr: '', unitEn: '', icon: Icons.no_food_outlined),
  (ar: 'سترتش 10 دقايق', en: 'Stretch 10 min', kind: 'check', target: 1, unitAr: '', unitEn: '', icon: Icons.self_improvement),
  (ar: 'خد الفيتامينات', en: 'Take vitamins', kind: 'check', target: 1, unitAr: '', unitEn: '', icon: Icons.medication_outlined),
];

IconData habitIcon(String title) {
  for (final p in _presets) {
    if (title == p.ar || title == p.en) return p.icon;
  }
  return Icons.check_circle_outline;
}

// ------------------------------------------------------- coach: habits
/// The client's daily habits on the coach's overview tab: 14 days of dots,
/// add from ready ones, change or stop.
class ClientHabits extends ConsumerWidget {
  const ClientHabits({super.key, required this.clientId});
  final String clientId;

  Future<void> _edit(BuildContext context, WidgetRef ref, [Map<String, dynamic>? h]) async {
    final lang = ref.read(langProvider);
    final title = TextEditingController(text: h?['title'] as String? ?? '');
    final target = TextEditingController(text: h == null ? '' : _num(h['target'] as num));
    final unit = TextEditingController(text: h?['unit'] as String? ?? '');
    var kind = h?['kind'] as String? ?? 'check';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.viewInsetsOf(ctx).bottom + 16),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(h == null ? tr(lang, 'عادة يومية جديدة', 'New daily habit') : tr(lang, 'عدّل العادة', 'Edit habit'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              if (h == null) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final p in _presets)
                    ActionChip(
                      avatar: Icon(p.icon, size: 16),
                      label: Text(tr(lang, p.ar, p.en)),
                      onPressed: () => setLocal(() {
                        title.text = tr(lang, p.ar, p.en);
                        kind = p.kind;
                        target.text = p.kind == 'count' ? _num(p.target) : '';
                        unit.text = tr(lang, p.unitAr, p.unitEn);
                      }),
                    ),
                ]),
              ],
              const SizedBox(height: 12),
              TextField(controller: title, maxLength: 60, decoration: InputDecoration(labelText: tr(lang, 'العادة', 'Habit'))),
              if (h == null)
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(value: 'check', label: Text(tr(lang, 'عملها ولا لأ', 'Done or not'))),
                    ButtonSegment(value: 'count', label: Text(tr(lang, 'بعدد', 'A number'))),
                  ],
                  selected: {kind},
                  onSelectionChanged: (v) => setLocal(() => kind = v.first),
                ),
              if (kind == 'count')
                Row(children: [
                  Expanded(child: TextField(controller: target, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'الهدف في اليوم', 'Daily target')))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: unit, maxLength: 20, decoration: InputDecoration(labelText: tr(lang, 'الوحدة', 'Unit')))),
                ]),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'احفظ', 'Save'))),
            ]),
          ),
        ),
      ),
    );
    final body = <String, dynamic>{
      'title': title.text.trim(),
      if (h == null) 'kind': kind,
      if (kind == 'count') 'target': double.tryParse(target.text.replaceAll(',', '.')) ?? 1,
      if (kind == 'count') 'unit': unit.text.trim(),
    };
    for (final c in [title, target, unit]) {
      c.dispose();
    }
    if (ok != true || !context.mounted) return;
    try {
      final api = ref.read(apiProvider);
      if (h == null) {
        await api.post('/coach/clients/$clientId/habits', body);
      } else {
        await api.patch('/coach/habits/${h['id']}', body);
      }
      ref.invalidate(clientHabitsProvider(clientId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _archive(BuildContext context, WidgetRef ref, Map<String, dynamic> h) async {
    try {
      await ref.read(apiProvider).post('/coach/habits/${h['id']}/archive');
      ref.invalidate(clientHabitsProvider(clientId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final d = ref.watch(clientHabitsProvider(clientId)).value;
    final items = [for (final x in (d?['items'] as List? ?? const [])) x as Map<String, dynamic>];
    final pct = d?['pct'];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(
        pct == null ? tr(lang, 'العادات اليومية', 'Daily habits') : tr(lang, 'العادات اليومية · $pct%', 'Daily habits · $pct%'),
        trailing: TextButton.icon(onPressed: () => _edit(context, ref), icon: const Icon(Icons.add, size: 18), label: Text(tr(lang, 'ضيف', 'Add'))),
      ),
      if (d != null && items.isEmpty)
        Text(tr(lang, 'ادّي العميل عادات صغيرة كل يوم: مية، مشي، نوم... وهو يعلّم عليها من التطبيق.', 'Give small daily habits: water, steps, sleep... They tick them in the app.'),
            style: const TextStyle(color: GM.muted)),
      for (final h in items)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Panel(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(children: [
              Icon(habitIcon(h['title'] as String), color: GM.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text([h['title'], habitTarget(h)].where((x) => '$x'.isNotEmpty).join(' · '), style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 3, children: [
                    for (final day in (h['days'] as List).reversed)
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (day as Map)['done'] == true ? GM.good : (day['value'] as num) > 0 ? GM.warn : GM.surfaceHigh,
                        ),
                      ),
                  ]),
                ]),
              ),
              if (h['pct'] != null) Text('${h['pct']}%', style: const TextStyle(fontWeight: FontWeight.w800)),
              PopupMenuButton<String>(
                onSelected: (v) => v == 'edit' ? _edit(context, ref, h) : _archive(context, ref, h),
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'edit', child: Text(tr(lang, 'عدّل', 'Edit'))),
                  PopupMenuItem(value: 'stop', child: Text(tr(lang, 'وقّفها', 'Stop'))),
                ],
              ),
            ]),
          ),
        ),
    ]);
  }
}

// ------------------------------------------------------- member: habits
/// Today's habits from the coach on the member's home, ticked in place.
class MyHabitsCard extends ConsumerStatefulWidget {
  const MyHabitsCard({super.key});
  @override
  ConsumerState<MyHabitsCard> createState() => _MyHabitsCardState();
}

class _MyHabitsCardState extends ConsumerState<MyHabitsCard> {
  final Map<String, num> _local = {};

  Future<void> _set(String today, Map<String, dynamic> h, num value) async {
    final id = h['id'] as String;
    final before = _local[id];
    setState(() => _local[id] = value);
    try {
      await ref.read(apiProvider).put('/me/habits/$id/checks/$today', {'value': value});
      ref.invalidate(myHabitsProvider);
    } catch (e) {
      if (!mounted) return;
      setState(() => before == null ? _local.remove(id) : _local[id] = before);
      showError(context, ref, e);
    }
  }

  Future<void> _enter(String today, Map<String, dynamic> h, num current) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController(text: current == 0 ? '' : _num(current));
    final v = await showDialog<num>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(h['title'] as String),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: tr(lang, 'النهارده', 'Today'), suffixText: h['unit'] as String),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, num.tryParse(ctl.text.replaceAll(',', '.')) ?? 0), child: Text(tr(lang, 'احفظ', 'Save'))),
        ],
      ),
    );
    ctl.dispose();
    if (v != null && mounted) await _set(today, h, v);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final d = ref.watch(myHabitsProvider).value;
    final items = [for (final x in (d?['items'] as List? ?? const [])) x as Map<String, dynamic>];
    if (d == null || items.isEmpty) return const SizedBox.shrink();
    final today = d['today'] as String;
    var doneCount = 0;
    final rows = <Widget>[];
    for (final h in items) {
      final v = _local[h['id']] ?? h['today'] as num;
      final target = h['target'] as num;
      final done = v >= target;
      if (done) doneCount++;
      final count = h['kind'] == 'count';
      // Small targets (cups, hours) go up one at a time; big ones (steps, grams) are typed.
      final stepper = count && target <= 20;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Icon(habitIcon(h['title'] as String), size: 20, color: done ? GM.good : GM.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(h['title'] as String,
                style: TextStyle(fontWeight: FontWeight.w600, decoration: done && !count ? TextDecoration.lineThrough : null, color: done && !count ? GM.muted : null)),
          ),
          if (!count)
            Checkbox(value: done, onChanged: (x) => _set(today, h, x == true ? 1 : 0))
          else if (stepper) ...[
            IconButton(visualDensity: VisualDensity.compact, onPressed: v <= 0 ? null : () => _set(today, h, v - 1), icon: const Icon(Icons.remove_circle_outline, size: 20)),
            Text('${_num(v)}/${_num(target)}', style: TextStyle(fontWeight: FontWeight.w800, color: done ? GM.good : null)),
            IconButton(visualDensity: VisualDensity.compact, onPressed: () => _set(today, h, v + 1), icon: const Icon(Icons.add_circle_outline, size: 20)),
          ] else
            TextButton(
              onPressed: () => _enter(today, h, v),
              child: Text('${_num(v)}/${_num(target)} ${h['unit']}', style: TextStyle(fontWeight: FontWeight.w800, color: done ? GM.good : null)),
            ),
        ]),
      ));
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Panel(
        border: GM.border,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(tr(lang, 'عاداتك النهارده', "Today's habits"), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            Pill(tr(lang, '$doneCount من ${items.length}', '$doneCount of ${items.length}'), fg: doneCount == items.length ? GM.good : GM.muted),
          ]),
          Text(tr(lang, 'من ${items.first['coachName']}', 'From ${items.first['coachName']}'), style: const TextStyle(color: GM.faint, fontSize: 12)),
          const SizedBox(height: 6),
          ...rows,
        ]),
      ),
    );
  }
}

// ------------------------------------------------------ automations
String automationTitle(String kind, String lang) => switch (kind) {
      'welcome' => tr(lang, 'رسالة ترحيب', 'Welcome message'),
      'inactive' => tr(lang, 'لما العميل يبطّل تمرين', 'When a client goes quiet'),
      'checkin_day' => tr(lang, 'تذكير المتابعة الأسبوعية', 'Weekly check-in reminder'),
      _ => tr(lang, 'تشجيع كل كام تمرين', 'Cheer every few workouts'),
    };

String automationWhen(String kind, int param, String lang) => switch (kind) {
      'welcome' => tr(lang, 'أول ما العميل يبدأ معاك', 'As soon as a client starts'),
      'inactive' => tr(lang, 'بعد $param أيام من غير تمرين', 'After $param days without a workout'),
      'checkin_day' => tr(lang, 'كل ${weekdayName(param, lang)} لو لسه ما بعتش المتابعة', "Every ${weekdayName(param, lang)} if the check-in isn't in"),
      _ => tr(lang, 'كل $param تمرين', 'Every $param workouts'),
    };

String weekdayName(int d, String lang) =>
    lang == 'ar' ? const ['حد', 'اتنين', 'تلات', 'أربع', 'خميس', 'جمعة', 'سبت'][d % 7] : const ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'][d % 7];

/// The coach writes a message once and the app sends it at the right time.
class AutomationsScreen extends ConsumerWidget {
  const AutomationsScreen({super.key});

  Future<void> _save(BuildContext context, WidgetRef ref, Map<String, dynamic> a, {bool? enabled, int? param, String? body}) async {
    try {
      await ref.read(apiProvider).put('/coach/automations/${a['kind']}', {
        'enabled': enabled ?? a['enabled'],
        'param': param ?? a['param'],
        'body': body ?? a['body'],
      });
      ref.invalidate(automationsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, Map<String, dynamic> a) async {
    final lang = ref.read(langProvider);
    final kind = a['kind'] as String;
    final body = TextEditingController(text: a['body'] as String);
    var param = a['param'] as int;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.viewInsetsOf(ctx).bottom + 16),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(automationTitle(kind, lang), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              if (kind == 'inactive')
                Wrap(spacing: 6, children: [
                  for (final n in [2, 3, 5, 7, 14]) ChoiceChip(label: Text(tr(lang, '$n أيام', '$n days')), selected: param == n, onSelected: (_) => setLocal(() => param = n)),
                ]),
              if (kind == 'checkin_day')
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final n in [6, 0, 1, 2, 3, 4, 5]) ChoiceChip(label: Text(weekdayName(n, lang)), selected: param == n, onSelected: (_) => setLocal(() => param = n)),
                ]),
              if (kind == 'milestone')
                Wrap(spacing: 6, children: [
                  for (final n in [5, 10, 20, 30]) ChoiceChip(label: Text(tr(lang, 'كل $n', 'Every $n')), selected: param == n, onSelected: (_) => setLocal(() => param = n)),
                ]),
              const SizedBox(height: 10),
              TextField(controller: body, minLines: 3, maxLines: 6, maxLength: 1000, decoration: InputDecoration(labelText: tr(lang, 'الرسالة', 'Message'))),
              Text(
                kind == 'milestone'
                    ? tr(lang, '{name} = اسم العميل · {count} = عدد التمارين', '{name} = first name · {count} = workouts done')
                    : tr(lang, '{name} = اسم العميل', '{name} = first name'),
                style: const TextStyle(color: GM.faint, fontSize: 12),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'احفظ وشغّل', 'Save and turn on'))),
            ]),
          ),
        ),
      ),
    );
    final text = body.text.trim();
    body.dispose();
    if (ok == true && text.isNotEmpty && context.mounted) await _save(context, ref, a, enabled: true, param: param, body: text);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(automationsProvider),
      onRetry: () => ref.invalidate(automationsProvider),
      builder: (items) => ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'اكتب الرسالة مرة واحدة والتطبيق يبعتها باسمك في الشات في وقتها. الرسايل بتتبعت بين 9 الصبح و9 بالليل.',
                'Write a message once and the app sends it in the chat as you, on time. Messages go out between 9 AM and 9 PM.'),
            style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 12),
        for (final a in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Panel(
              border: a['enabled'] == true ? GM.accent : null,
              onTap: () => _edit(context, ref, a),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(automationTitle(a['kind'] as String, lang), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      Text(automationWhen(a['kind'] as String, a['param'] as int, lang), style: const TextStyle(color: GM.muted, fontSize: 12)),
                    ]),
                  ),
                  Switch(value: a['enabled'] == true, onChanged: (v) => _save(context, ref, a, enabled: v)),
                ]),
                const SizedBox(height: 6),
                Text(a['body'] as String, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                if ((a['sentLast30d'] as int) > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(tr(lang, 'اتبعتت ${a['sentLast30d']} مرة في آخر 30 يوم', 'Sent ${a['sentLast30d']} times in 30 days'), style: const TextStyle(color: GM.good, fontSize: 12)),
                  ),
              ]),
            ),
          ),
      ]),
    );
  }
}

void openAutomations(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => Consumer(
        builder: (ctx, ref, _) => Scaffold(appBar: AppBar(title: Text(tr(ref.watch(langProvider), 'رسايل أوتوماتيك', 'Automatic messages'))), body: const AutomationsScreen()),
      ),
    ));
