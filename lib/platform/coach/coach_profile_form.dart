import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';

class CoachProfileForm extends ConsumerStatefulWidget {
  const CoachProfileForm({super.key, this.initial});
  final CoachProfile? initial;
  @override
  ConsumerState<CoachProfileForm> createState() => _CoachProfileFormState();
}

class _CoachProfileFormState extends ConsumerState<CoachProfileForm> {
  late final _name = TextEditingController(text: widget.initial?.displayName ?? ref.read(meProvider).value?.displayName ?? '');
  late final _headline = TextEditingController(text: widget.initial?.headline ?? '');
  late final _bio = TextEditingController(text: widget.initial?.bio ?? '');
  late final _city = TextEditingController(text: widget.initial?.city ?? '');
  late final _years = TextEditingController(text: '${widget.initial?.years ?? 1}');
  late final Set<String> _specialties = {...?widget.initial?.specialties};
  late final Set<String> _modes = {...?widget.initial?.modes, if (widget.initial == null) 'online'};
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _headline, _bio, _city, _years]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    if (_name.text.trim().length < 2 || _modes.isEmpty) {
      toast(context, tr(lang, 'اكتب اسمك واختار طريقة تدريب', 'Enter your name and pick a coaching mode'));
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/coach/profile', {
        'displayName': _name.text.trim(),
        'headline': _headline.text.trim(),
        'bio': _bio.text.trim(),
        'specialties': _specialties.take(6).toList(),
        'languages': ['ar', 'en'],
        'modes': _modes.toList(),
        'yearsExperience': int.tryParse(_years.text) ?? 0,
        'city': _city.text.trim(),
      });
      ref.invalidate(myCoachProfileProvider);
      ref.invalidate(meProvider);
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
    InputDecoration dec(String label, [String? helper]) => InputDecoration(labelText: label, helperText: helper, border: const OutlineInputBorder());
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(controller: _name, decoration: dec(tr(lang, 'الاسم اللي هيظهر', 'Display name'))),
        const SizedBox(height: 12),
        TextField(controller: _headline, decoration: dec(tr(lang, 'جملة تعريفية', 'Headline'), tr(lang, 'مثلاً: كوتش قوة في مدينة نصر', 'e.g. Strength coach in Nasr City'))),
        const SizedBox(height: 12),
        TextField(controller: _bio, maxLines: 4, decoration: dec(tr(lang, 'نبذة عنك', 'About you'), tr(lang, '50 حرف على الأقل عشان تظهر في البحث', 'At least 50 characters to appear in search'))),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: TextField(controller: _city, decoration: dec(tr(lang, 'المدينة', 'City')))),
          const SizedBox(width: 12),
          Expanded(child: TextField(controller: _years, keyboardType: TextInputType.number, decoration: dec(tr(lang, 'سنين الخبرة', 'Years of experience')))),
        ]),
        const SizedBox(height: 16),
        Text(tr(lang, 'التخصصات (لحد 6)', 'Specialties (up to 6)')),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in specialtyCodes)
            FilterChip(
              label: Text(specialtyName(s, lang)),
              selected: _specialties.contains(s),
              onSelected: (v) => setState(() => v ? (_specialties.length < 6 ? _specialties.add(s) : null) : _specialties.remove(s)),
            ),
        ]),
        const SizedBox(height: 16),
        Text(tr(lang, 'بتدرب إزاي', 'How you coach')),
        Wrap(spacing: 6, children: [
          FilterChip(label: Text(tr(lang, 'أونلاين', 'Online')), selected: _modes.contains('online'), onSelected: (v) => setState(() => v ? _modes.add('online') : _modes.remove('online'))),
          FilterChip(label: Text(tr(lang, 'في الجيم', 'In the gym')), selected: _modes.contains('in_gym'), onSelected: (v) => setState(() => v ? _modes.add('in_gym') : _modes.remove('in_gym'))),
        ]),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
      ]),
    );
  }
}
