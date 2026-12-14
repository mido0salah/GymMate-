import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';

/// This week's check-in for the coach, plus earlier weeks with replies.
class CheckinScreen extends ConsumerStatefulWidget {
  const CheckinScreen({super.key, required this.link});
  final CoachLink link;
  @override
  ConsumerState<CheckinScreen> createState() => _CheckinScreenState();
}

class _CheckinScreenState extends ConsumerState<CheckinScreen> {
  final _weight = TextEditingController();
  final _sleep = TextEditingController();
  final _notes = TextEditingController();
  double _adherence = 80;
  int _energy = 3;
  bool _busy = false;
  final _week = weekStartSaturday(DateTime.now());

  @override
  void dispose() {
    _weight.dispose();
    _sleep.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/me/coaches/${widget.link.id}/checkins/$_week', {
        'weightKg': double.tryParse(_weight.text.replaceAll(',', '.')),
        'adherencePct': _adherence.round(),
        'energy': _energy,
        'sleepHours': double.tryParse(_sleep.text.replaceAll(',', '.')),
        'notes': _notes.text.trim(),
      });
      ref.invalidate(myCheckinsProvider(widget.link.id));
      if (mounted) toast(context, tr(ref.read(langProvider), 'اتبعتت للكوتش', 'Sent to your coach'));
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
      appBar: AppBar(title: Text(tr(lang, 'متابعة الأسبوع', 'Weekly check-in'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'أسبوع $_week', 'Week of $_week'), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _weight,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'الوزن (كجم)', 'Weight (kg)'), border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _sleep,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: tr(lang, 'ساعات النوم', 'Sleep (h)'), border: const OutlineInputBorder()),
            ),
          ),
        ]),
        const SizedBox(height: 16),
        Text(tr(lang, 'التزامك بالبرنامج: ${_adherence.round()}%', 'Followed the plan: ${_adherence.round()}%')),
        Slider(value: _adherence, max: 100, divisions: 20, onChanged: (v) => setState(() => _adherence = v)),
        Text(tr(lang, 'طاقتك', 'Energy')),
        SegmentedButton<int>(
          segments: [for (var i = 1; i <= 5; i++) ButtonSegment(value: i, label: Text('$i'))],
          selected: {_energy},
          onSelectionChanged: (s) => setState(() => _energy = s.first),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _notes,
          maxLines: 3,
          decoration: InputDecoration(labelText: tr(lang, 'ملاحظات للكوتش', 'Notes for your coach'), border: const OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        FilledButton(onPressed: _busy ? null : _submit, child: Text(tr(lang, 'ابعت', 'Send'))),
        SectionTitle(tr(lang, 'الأسابيع اللي فاتت', 'Earlier weeks')),
        AsyncView(
          ref.watch(myCheckinsProvider(widget.link.id)),
          builder: (items) => Column(children: [for (final c in items) CheckinTile(c: c)]),
        ),
      ]),
    );
  }
}

class CheckinTile extends ConsumerWidget {
  const CheckinTile({super.key, required this.c, this.onReply});
  final Checkin c;
  final VoidCallback? onReply;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final parts = [
      if (c.weightKg != null) '${fmtKg(c.weightKg!)} kg',
      if (c.adherencePct != null) tr(lang, 'التزام ${c.adherencePct}%', 'adherence ${c.adherencePct}%'),
      if (c.energy != null) tr(lang, 'طاقة ${c.energy}/5', 'energy ${c.energy}/5'),
      if (c.sleepHours != null) tr(lang, 'نوم ${fmtKg(c.sleepHours!)}س', 'sleep ${fmtKg(c.sleepHours!)}h'),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(c.weekStart, style: Theme.of(context).textTheme.titleSmall),
          Text(parts.join(' · ')),
          if (c.notes.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('“${c.notes}”')),
          if (c.coachReply != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.reply, size: 16),
                const SizedBox(width: 6),
                Expanded(child: Text(c.coachReply!, style: const TextStyle(fontWeight: FontWeight.w600))),
              ]),
            )
          else if (onReply != null)
            Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(onPressed: onReply, child: Text(tr(lang, 'رد', 'Reply')))),
        ]),
      ),
    );
  }
}
