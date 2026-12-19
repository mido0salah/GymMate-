import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../payments/payments.dart' show egp;
import '../api/models.dart' show CoachPackage;
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'coach_desk.dart';
import 'coach_engagement.dart' show AutomationsScreen;

// The coach's business tools: the client intake form (member fills it, coach
// reads it), discount codes, settings (own questions, how clients pay),
// renewal reminders and receipts sent on WhatsApp.

final coachSettingsProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/coach/settings') as Map<String, dynamic>);

final discountCodesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/discount-codes') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final clientIntakeProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, clientId) async => await ref.watch(apiProvider).get('/coach/clients/$clientId/intake') as Map<String, dynamic>);

final myIntakeProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, linkId) async => await ref.watch(apiProvider).get('/me/coaches/$linkId/intake') as Map<String, dynamic>);

// ------------------------------------------------------------- labels
String intakeLabel(String key, String lang) => switch (key) {
      'goal' => tr(lang, 'الهدف', 'Goal'),
      'targetWeightKg' => tr(lang, 'الوزن المستهدف', 'Target weight'),
      'injuries' => tr(lang, 'إصابات', 'Injuries'),
      'medical' => tr(lang, 'حالة صحية أو أدوية', 'Health conditions or medicines'),
      'experience' => tr(lang, 'الخبرة في التمرين', 'Training experience'),
      'daysPerWeek' => tr(lang, 'أيام التمرين في الأسبوع', 'Training days a week'),
      'sessionMinutes' => tr(lang, 'مدة التمرين (دقيقة)', 'Session length (min)'),
      'place' => tr(lang, 'بيتمرن فين', 'Trains at'),
      'equipment' => tr(lang, 'الأدوات المتاحة', 'Equipment'),
      'bestTime' => tr(lang, 'أنسب وقت', 'Best time'),
      'mealsPerDay' => tr(lang, 'عدد الوجبات', 'Meals a day'),
      'foodsAvoided' => tr(lang, 'أكل مش بياكله أو حساسية', 'Foods avoided or allergies'),
      'foodBudget' => tr(lang, 'ميزانية الأكل', 'Food budget'),
      'sleepHours' => tr(lang, 'ساعات النوم', 'Sleep hours'),
      'job' => tr(lang, 'الشغل', 'Job'),
      'notes' => tr(lang, 'حاجة تانية', 'Anything else'),
      _ => key,
    };

const _choices = <String, List<String>>{
  'goal': ['lose_fat', 'build_muscle', 'tone', 'strength', 'health', 'sport'],
  'experience': ['none', 'beginner', 'intermediate', 'advanced'],
  'place': ['gym', 'home', 'both'],
  'bestTime': ['morning', 'afternoon', 'evening', 'night', 'varies'],
  'foodBudget': ['low', 'medium', 'high'],
};

String choiceLabel(String v, String lang) => switch (v) {
      'lose_fat' => tr(lang, 'تخسيس', 'Lose fat'),
      'build_muscle' => tr(lang, 'تضخيم', 'Build muscle'),
      'tone' => tr(lang, 'شد وتنسيق', 'Tone'),
      'strength' => tr(lang, 'قوة', 'Strength'),
      'health' => tr(lang, 'صحة ولياقة', 'Health'),
      'sport' => tr(lang, 'رياضة معينة', 'A sport'),
      'none' => tr(lang, 'أول مرة', 'None'),
      'beginner' => tr(lang, 'مبتدئ', 'Beginner'),
      'intermediate' => tr(lang, 'متوسط', 'Intermediate'),
      'advanced' => tr(lang, 'متقدم', 'Advanced'),
      'gym' => tr(lang, 'الجيم', 'Gym'),
      'home' => tr(lang, 'البيت', 'Home'),
      'both' => tr(lang, 'الاتنين', 'Both'),
      'morning' => tr(lang, 'الصبح', 'Morning'),
      'afternoon' => tr(lang, 'الضهر', 'Afternoon'),
      'evening' => tr(lang, 'بالليل بدري', 'Evening'),
      'night' => tr(lang, 'آخر الليل', 'Night'),
      'varies' => tr(lang, 'بيتغير', 'Varies'),
      'low' => tr(lang, 'قليلة', 'Low'),
      'medium' => tr(lang, 'متوسطة', 'Medium'),
      'high' => tr(lang, 'مفتوحة', 'High'),
      _ => v,
    };

const _textKeys = ['injuries', 'medical', 'equipment', 'foodsAvoided', 'job', 'notes'];
const _numKeys = ['targetWeightKg', 'daysPerWeek', 'sessionMinutes', 'mealsPerDay', 'sleepHours'];
const _order = ['goal', 'targetWeightKg', 'experience', 'daysPerWeek', 'sessionMinutes', 'place', 'equipment', 'bestTime', 'injuries', 'medical', 'mealsPerDay', 'foodsAvoided', 'foodBudget', 'sleepHours', 'job', 'notes'];

// ------------------------------------------------------- member: intake
/// The form a client fills for their coach: standard questions plus the coach's own.
class IntakeFormScreen extends ConsumerStatefulWidget {
  const IntakeFormScreen({super.key, required this.linkId, required this.coachName});
  final String linkId, coachName;
  @override
  ConsumerState<IntakeFormScreen> createState() => _IntakeFormScreenState();
}

class _IntakeFormScreenState extends ConsumerState<IntakeFormScreen> {
  final Map<String, Object?> _a = {};
  final Map<String, TextEditingController> _ctl = {};
  final Map<String, TextEditingController> _custom = {};
  bool _loaded = false, _busy = false;

  @override
  void dispose() {
    for (final c in [..._ctl.values, ..._custom.values]) {
      c.dispose();
    }
    super.dispose();
  }

  void _load(Map<String, dynamic> d) {
    if (_loaded) return;
    _loaded = true;
    final a = (d['answers'] as Map<String, dynamic>?) ?? const {};
    for (final k in _choices.keys) {
      _a[k] = a[k];
    }
    for (final k in [..._textKeys, ..._numKeys]) {
      _ctl[k] = TextEditingController(text: a[k] == null ? '' : '${a[k] is double && (a[k] as double) % 1 == 0 ? (a[k] as double).toInt() : a[k]}');
    }
    final old = {for (final c in (a['custom'] as List? ?? const [])) (c as Map)['question'] as String: c['answer'] as String};
    for (final q in d['questions'] as List) {
      _custom[q as String] = TextEditingController(text: old[q] ?? '');
    }
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    final body = <String, Object?>{};
    for (final k in _choices.keys) {
      if (_a[k] != null) body[k] = _a[k];
    }
    for (final k in _textKeys) {
      final v = _ctl[k]!.text.trim();
      if (v.isNotEmpty) body[k] = v;
    }
    for (final k in _numKeys) {
      final v = num.tryParse(_ctl[k]!.text.trim().replaceAll(',', '.'));
      if (v != null) body[k] = ['daysPerWeek', 'sessionMinutes', 'mealsPerDay'].contains(k) ? v.round() : v;
    }
    body['custom'] = [
      for (final e in _custom.entries)
        if (e.value.text.trim().isNotEmpty) {'question': e.key, 'answer': e.value.text.trim()},
    ];
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/me/coaches/${widget.linkId}/intake', body);
      ref.invalidate(myIntakeProvider(widget.linkId));
      if (!mounted) return;
      toast(context, tr(lang, 'الفورم وصل للكوتش', 'Sent to your coach'));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _chips(String k, String lang) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(intakeLabel(k, lang), style: const TextStyle(fontWeight: FontWeight.w700))),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final v in _choices[k]!) ChoiceChip(label: Text(choiceLabel(v, lang)), selected: _a[k] == v, onSelected: (s) => setState(() => _a[k] = s ? v : null)),
        ]),
      ]);

  Widget _field(String k, String lang, {bool number = false, int lines = 1}) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: _ctl[k],
          maxLines: lines,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
          decoration: InputDecoration(labelText: intakeLabel(k, lang)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'فورم البيانات', 'Intake form'))),
      body: AsyncView(
        ref.watch(myIntakeProvider(widget.linkId)),
        onRetry: () => ref.invalidate(myIntakeProvider(widget.linkId)),
        builder: (d) {
          _load(d);
          return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
            Text(tr(lang, 'البيانات دي بتساعد ${widget.coachName} يعملك برنامج ونظام أكل على مقاسك. الكوتش بس اللي بيشوفها.',
                    'This helps ${widget.coachName} build a program and meal plan that fit you. Only your coach sees it.'),
                style: const TextStyle(color: GM.muted)),
            SectionTitle(tr(lang, 'الهدف والتمرين', 'Goal and training')),
            _chips('goal', lang),
            _field('targetWeightKg', lang, number: true),
            _chips('experience', lang),
            Row(children: [
              Expanded(child: _field('daysPerWeek', lang, number: true)),
              const SizedBox(width: 8),
              Expanded(child: _field('sessionMinutes', lang, number: true)),
            ]),
            _chips('place', lang),
            _field('equipment', lang),
            _chips('bestTime', lang),
            SectionTitle(tr(lang, 'الصحة', 'Health')),
            _field('injuries', lang, lines: 2),
            _field('medical', lang, lines: 2),
            _field('sleepHours', lang, number: true),
            SectionTitle(tr(lang, 'الأكل', 'Food')),
            _field('mealsPerDay', lang, number: true),
            _field('foodsAvoided', lang, lines: 2),
            _chips('foodBudget', lang),
            SectionTitle(tr(lang, 'عنك', 'About you')),
            _field('job', lang),
            if (_custom.isNotEmpty) SectionTitle(tr(lang, 'أسئلة الكوتش', "Your coach's questions")),
            for (final e in _custom.entries)
              Padding(padding: const EdgeInsets.only(top: 12), child: TextField(controller: e.value, maxLines: 2, decoration: InputDecoration(labelText: e.key))),
            _field('notes', lang, lines: 3),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'ابعت للكوتش', 'Send to my coach'))),
          ]);
        },
      ),
    );
  }
}

// --------------------------------------------------------- coach: intake
/// The client's answers on the coach's overview tab.
class IntakeSection extends ConsumerWidget {
  const IntakeSection({super.key, required this.clientId});
  final String clientId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final d = ref.watch(clientIntakeProvider(clientId)).value;
    final a = d?['answers'] as Map<String, dynamic>?;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'فورم البيانات', 'Intake form')),
      if (d == null)
        const SizedBox.shrink()
      else if (a == null)
        Text(tr(lang, 'العميل لسه ماملاش الفورم. هيلاقيه في صفحة الكوتش عنده.', "The client hasn't filled it in yet. They find it on their coach card."),
            style: const TextStyle(color: GM.muted))
      else
        Panel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final k in _order)
              if (a[k] != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 130, child: Text(intakeLabel(k, lang), style: const TextStyle(color: GM.muted, fontSize: 13))),
                    Expanded(child: Text(a[k] is String && _choices.containsKey(k) ? choiceLabel(a[k] as String, lang) : '${a[k]}', style: const TextStyle(fontWeight: FontWeight.w600))),
                  ]),
                ),
            for (final c in (a['custom'] as List? ?? const []))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text((c as Map)['question'] as String, style: const TextStyle(color: GM.muted, fontSize: 13)),
                  Text(c['answer'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                ]),
              ),
            if (d['updatedAt'] != null)
              Text(tr(lang, 'آخر تحديث ${(d['updatedAt'] as String).substring(0, 10)}', 'Updated ${(d['updatedAt'] as String).substring(0, 10)}'), style: const TextStyle(color: GM.faint, fontSize: 11)),
          ]),
        ),
    ]);
  }
}

// ---------------------------------------------- reminders and receipts
Future<void> remindRenewal(BuildContext context, WidgetRef ref, String clientId) async {
  final lang = ref.read(langProvider);
  try {
    await ref.read(apiProvider).post('/coach/clients/$clientId/remind-renewal', <String, dynamic>{});
    ref.invalidate(conversationsProvider);
    if (context.mounted) toast(context, tr(lang, 'التذكير اتبعت في الشات', 'Reminder sent in the chat'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

Future<void> shareCoachReceipt(BuildContext context, WidgetRef ref, Map<String, dynamic> p) async {
  final lang = ref.read(langProvider);
  final url = p['receiptUrl'] as String?;
  if (url == null) return;
  final text = tr(lang, 'إيصال رقم ${p['receiptNo']}: ${egp(p['amount'] as num, lang)} لتدريب من ${p['coversFrom']} لـ ${p['coversTo']}\n$url',
      'Receipt no. ${p['receiptNo']}: ${egp(p['amount'] as num, lang)} for coaching ${p['coversFrom']} to ${p['coversTo']}\n$url');
  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text(tr(lang, 'إيصال رقم ${p['receiptNo']}', 'Receipt no. ${p['receiptNo']}'), style: const TextStyle(fontWeight: FontWeight.w800))),
        ListTile(
          leading: const Icon(Icons.chat_outlined, color: GM.good),
          title: Text(tr(lang, 'ابعته واتساب', 'Send on WhatsApp')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: Text(tr(lang, 'افتح الإيصال (تقدر تطبعه)', 'Open receipt (printable)')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          leading: const Icon(Icons.copy),
          title: Text(tr(lang, 'انسخ الرابط', 'Copy link')),
          onTap: () {
            Clipboard.setData(ClipboardData(text: url));
            Navigator.pop(ctx);
          },
        ),
      ]),
    ),
  );
}

// -------------------------------------------------------- business screen
/// Discount codes, intake questions and payment instructions.
class CoachBusinessScreen extends ConsumerWidget {
  const CoachBusinessScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'أدوات البيزنس', 'Business tools')),
          bottom: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: tr(lang, 'أكواد الخصم', 'Discount codes')),
            Tab(text: tr(lang, 'الفورم والدفع', 'Intake and payment')),
            Tab(text: tr(lang, 'رسايل أوتوماتيك', 'Automatic messages')),
          ]),
        ),
        body: const TabBarView(children: [_Codes(), _Settings(), AutomationsScreen()]),
      ),
    );
  }
}

class _Codes extends ConsumerWidget {
  const _Codes();

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final packages = await ref.read(myPackagesProvider.future).catchError((_) => const <CoachPackage>[]);
    if (!context.mounted) return;
    final code = TextEditingController();
    final value = TextEditingController();
    final uses = TextEditingController();
    var kind = 'percent';
    var days = 0;
    final picked = <String>{};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(tr(lang, 'كود خصم جديد', 'New discount code'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 12),
              TextField(controller: code, textCapitalization: TextCapitalization.characters, decoration: InputDecoration(labelText: tr(lang, 'الكود', 'Code'), hintText: 'RAMADAN')),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: [ButtonSegment(value: 'percent', label: Text(tr(lang, 'نسبة %', 'Percent'))), ButtonSegment(value: 'amount', label: Text(tr(lang, 'مبلغ', 'Amount')))],
                selected: {kind},
                onSelectionChanged: (s) => setLocal(() => kind = s.first),
              ),
              const SizedBox(height: 8),
              TextField(controller: value, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: kind == 'percent' ? tr(lang, 'نسبة الخصم', 'Percent off') : tr(lang, 'قيمة الخصم', 'Amount off'), suffixText: kind == 'percent' ? '%' : tr(lang, 'ج.م', 'EGP'))),
              const SizedBox(height: 8),
              TextField(controller: uses, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أقصى عدد استخدامات (اختياري)', 'Max uses (optional)'))),
              const SizedBox(height: 12),
              Text(tr(lang, 'ينتهي بعد', 'Ends after'), style: const TextStyle(color: GM.muted, fontSize: 13)),
              Wrap(spacing: 6, children: [
                for (final (d, l) in [(0, tr(lang, 'من غير نهاية', 'Never')), (7, tr(lang, 'أسبوع', '1 week')), (30, tr(lang, 'شهر', '1 month'))])
                  ChoiceChip(label: Text(l), selected: days == d, onSelected: (_) => setLocal(() => days = d)),
              ]),
              if (packages.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(tr(lang, 'على باقات معينة (لو مختارتش هيبقى على الكل)', 'Only some packages (none picked means all)'), style: const TextStyle(color: GM.muted, fontSize: 13)),
                Wrap(spacing: 6, children: [
                  for (final p in packages)
                    FilterChip(label: Text(p.title(lang)), selected: picked.contains(p.id), onSelected: (v) => setLocal(() => v ? picked.add(p.id) : picked.remove(p.id))),
                ]),
              ],
              const SizedBox(height: 16),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'اعمل الكود', 'Create code'))),
            ]),
          ),
        ),
      ),
    );
    final body = <String, dynamic>{
      'code': code.text.trim().toUpperCase(), 'kind': kind, 'value': double.tryParse(value.text.replaceAll(',', '.')) ?? 0, 'packageIds': picked.toList(),
      'maxUses': int.tryParse(uses.text.trim()),
      'endsOn': days == 0 ? null : DateTime.now().add(Duration(days: days)).toIso8601String().substring(0, 10),
    };
    for (final c in [code, value, uses]) {
      c.dispose();
    }
    if (ok != true) return;
    try {
      await ref.read(apiProvider).post('/coach/discount-codes', body);
      ref.invalidate(discountCodesProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(discountCodesProvider),
      onRetry: () => ref.invalidate(discountCodesProvider),
      builder: (codes) => ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'اعمل كود خصم وانشره على السوشيال. العميل بيكتبه وهو بيشترك في باقتك من التطبيق.', 'Make a code and share it on social media. Clients enter it when they buy your package in the app.'),
            style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: () => _create(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'كود جديد', 'New code'))),
        const SizedBox(height: 8),
        if (codes.isEmpty) Text(tr(lang, 'مفيش أكواد شغالة.', 'No active codes.'), style: const TextStyle(color: GM.muted)),
        for (final c in codes)
          Card(
            child: ListTile(
              leading: const Icon(Icons.local_offer_outlined, color: GM.accent),
              title: Text(c['code'] as String, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1)),
              subtitle: Text([
                c['kind'] == 'percent' ? tr(lang, 'خصم ${(c['value'] as num).round()}%', '${(c['value'] as num).round()}% off') : tr(lang, 'خصم ${egp(c['value'] as num, lang)}', '${egp(c['value'] as num, lang)} off'),
                tr(lang, 'استُخدم ${c['uses']}${c['maxUses'] == null ? '' : ' من ${c['maxUses']}'}', 'used ${c['uses']}${c['maxUses'] == null ? '' : ' of ${c['maxUses']}'}'),
                if (c['endsOn'] != null) tr(lang, 'لحد ${c['endsOn']}', 'until ${c['endsOn']}'),
              ].join(' · ')),
              trailing: PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'copy') {
                    await Clipboard.setData(ClipboardData(text: c['code'] as String));
                    return;
                  }
                  try {
                    await ref.read(apiProvider).post('/coach/discount-codes/${c['id']}/end');
                    ref.invalidate(discountCodesProvider);
                  } catch (e) {
                    if (context.mounted) showError(context, ref, e);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'copy', child: Text(tr(lang, 'انسخ الكود', 'Copy code'))),
                  PopupMenuItem(value: 'end', child: Text(tr(lang, 'وقّف الكود', 'Stop code'))),
                ],
              ),
            ),
          ),
      ]),
    );
  }
}

class _Settings extends ConsumerStatefulWidget {
  const _Settings();
  @override
  ConsumerState<_Settings> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<_Settings> {
  final _pay = TextEditingController();
  final List<TextEditingController> _qs = [];
  bool _loaded = false, _busy = false;

  @override
  void dispose() {
    _pay.dispose();
    for (final c in _qs) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/coach/settings', {
        'intakeQuestions': [for (final c in _qs) if (c.text.trim().length >= 3) c.text.trim()],
        'paymentInstructions': _pay.text.trim(),
      });
      ref.invalidate(coachSettingsProvider);
      if (mounted) toast(context, tr(lang, 'اتحفظ', 'Saved'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachSettingsProvider),
      onRetry: () => ref.invalidate(coachSettingsProvider),
      builder: (s) {
        if (!_loaded) {
          _loaded = true;
          _pay.text = s['paymentInstructions'] as String;
          _qs.addAll([for (final q in s['intakeQuestions'] as List) TextEditingController(text: q as String)]);
        }
        return ListView(padding: const EdgeInsets.all(16), children: [
          SectionTitle(tr(lang, 'العملاء بيدفعولك إزاي', 'How clients pay you')),
          TextField(
            controller: _pay,
            maxLines: 3,
            maxLength: 500,
            decoration: InputDecoration(hintText: tr(lang, 'مثلاً: InstaPay على mona@instapay أو فودافون كاش 010xxxxxxxx', 'e.g. InstaPay to mona@instapay or Vodafone Cash 010xxxxxxxx')),
          ),
          Text(tr(lang, 'بتظهر للعميل في تذكير التجديد.', 'Shown to clients in renewal reminders.'), style: const TextStyle(color: GM.muted, fontSize: 12)),
          SectionTitle(tr(lang, 'أسئلتك في فورم البيانات', 'Your intake questions'),
              trailing: _qs.length < 10
                  ? TextButton.icon(onPressed: () => setState(() => _qs.add(TextEditingController())), icon: const Icon(Icons.add, size: 18), label: Text(tr(lang, 'سؤال', 'Question')))
                  : null),
          Text(tr(lang, 'العميل بيجاوب على الأسئلة الأساسية (الهدف، الإصابات، الأكل...) وكمان على أسئلتك.', 'Clients answer the standard questions (goal, injuries, food...) and yours too.'),
              style: const TextStyle(color: GM.muted, fontSize: 12)),
          for (final c in _qs)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextField(
                controller: c,
                decoration: InputDecoration(
                  hintText: tr(lang, 'مثلاً: بتاخد مكملات؟', 'e.g. Do you take supplements?'),
                  suffixIcon: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _qs.remove(c))),
                ),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
        ]);
      },
    );
  }
}

/// Opens business tools; used from the Today screen and the profile tab.
void openBusinessTools(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CoachBusinessScreen()));

/// Whether the roster entry still needs an intake (for a hint on the card).
bool needsIntake(RosterEntry e) => e.status == 'active' && e.json['intakeDone'] == false;
