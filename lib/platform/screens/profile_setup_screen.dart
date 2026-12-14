import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../ui.dart';

/// First-run profile (also used to edit it later).
class ProfileSetupScreen extends ConsumerStatefulWidget {
  const ProfileSetupScreen({super.key, this.editing = false});
  final bool editing;
  @override
  ConsumerState<ProfileSetupScreen> createState() => _ProfileSetupScreenState();
}

class _ProfileSetupScreenState extends ConsumerState<ProfileSetupScreen> {
  final _name = TextEditingController();
  final _height = TextEditingController();
  final _weight = TextEditingController();
  DateTime? _birth;
  String _sex = 'male', _goal = 'build_muscle', _activity = 'moderate', _experience = 'beginner', _lang = 'ar';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final p = ref.read(meProvider).value?.profile;
    if (p != null) {
      _name.text = p['displayName'] as String? ?? '';
      if (p['heightCm'] != null) _height.text = fmtKg((p['heightCm'] as num).toDouble());
      if (p['weightKg'] != null) _weight.text = fmtKg((p['weightKg'] as num).toDouble());
      _birth = DateTime.tryParse(p['birthDate'] as String? ?? '');
      _sex = p['sex'] as String? ?? _sex;
      _goal = p['goal'] as String? ?? _goal;
      _activity = p['activityLevel'] as String? ?? _activity;
      _experience = p['experience'] as String? ?? _experience;
      _lang = p['language'] as String? ?? _lang;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _height.dispose();
    _weight.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final h = double.tryParse(_height.text.replaceAll(',', '.'));
    final w = double.tryParse(_weight.text.replaceAll(',', '.'));
    if (_name.text.trim().isEmpty || h == null || w == null || _birth == null || h < 80 || h > 260 || w < 25 || w > 350) {
      toast(context, tr(_lang, 'كمّل البيانات بأرقام صحيحة', 'Fill in every field with valid numbers'));
      return;
    }
    setState(() => _busy = true);
    try {
      final b = _birth!;
      await ref.read(apiProvider).patch('/me/profile', {
        'displayName': _name.text.trim(),
        'birthDate': '${b.year.toString().padLeft(4, '0')}-${b.month.toString().padLeft(2, '0')}-${b.day.toString().padLeft(2, '0')}',
        'sex': _sex,
        'heightCm': h,
        'weightKg': w,
        'goal': _goal,
        'activityLevel': _activity,
        'experience': _experience,
        'language': _lang,
      });
      ref.invalidate(meProvider);
      if (widget.editing && mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _choice(String label, String value, List<(String, String)> options, ValueChanged<String> onChanged) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final o in options) ChoiceChip(label: Text(o.$2), selected: value == o.$1, onSelected: (_) => setState(() => onChanged(o.$1))),
          ]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final l = _lang;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(l, 'بياناتك', 'Your profile')),
        actions: [
          if (!widget.editing)
            IconButton(
              tooltip: tr(l, 'خروج', 'Sign out'),
              onPressed: () => ref.read(sessionProvider.notifier).signOut(),
              icon: const Icon(Icons.logout),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _choice(tr(l, 'اللغة', 'Language'), _lang, const [('ar', 'العربية'), ('en', 'English')], (v) => _lang = v),
          const SizedBox(height: 16),
          TextField(controller: _name, decoration: InputDecoration(labelText: tr(l, 'الاسم', 'Name'), border: const OutlineInputBorder())),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _height,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: tr(l, 'الطول (سم)', 'Height (cm)'), border: const OutlineInputBorder()),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _weight,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: tr(l, 'الوزن (كجم)', 'Weight (kg)'), border: const OutlineInputBorder()),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.cake_outlined),
            label: Text(_birth == null
                ? tr(l, 'تاريخ الميلاد', 'Date of birth')
                : '${_birth!.year}-${_birth!.month.toString().padLeft(2, '0')}-${_birth!.day.toString().padLeft(2, '0')}'),
            onPressed: () async {
              final now = DateTime.now();
              final d = await showDatePicker(
                context: context,
                initialDate: _birth ?? DateTime(now.year - 25),
                firstDate: DateTime(now.year - 90),
                lastDate: DateTime(now.year - 13),
              );
              if (d != null) setState(() => _birth = d);
            },
          ),
          _choice(tr(l, 'النوع', 'Sex'), _sex, [('male', tr(l, 'ذكر', 'Male')), ('female', tr(l, 'أنثى', 'Female'))], (v) => _sex = v),
          _choice(tr(l, 'هدفك', 'Goal'), _goal, [
            ('lose_fat', tr(l, 'تخسيس', 'Lose fat')),
            ('build_muscle', tr(l, 'تضخيم', 'Build muscle')),
            ('tone', tr(l, 'نشافة', 'Tone')),
            ('maintain', tr(l, 'حفاظ', 'Maintain')),
          ], (v) => _goal = v),
          _choice(tr(l, 'نشاطك اليومي', 'Daily activity'), _activity, [
            ('sedentary', tr(l, 'قاعد أغلب اليوم', 'Mostly sitting')),
            ('light', tr(l, 'خفيف', 'Light')),
            ('moderate', tr(l, 'متوسط', 'Moderate')),
            ('active', tr(l, 'نشيط', 'Active')),
            ('very_active', tr(l, 'نشيط جداً', 'Very active')),
          ], (v) => _activity = v),
          _choice(tr(l, 'خبرتك في التمرين', 'Training experience'), _experience, [
            ('beginner', tr(l, 'مبتدئ', 'Beginner')),
            ('intermediate', tr(l, 'متوسط', 'Intermediate')),
            ('advanced', tr(l, 'متقدم', 'Advanced')),
          ], (v) => _experience = v),
          const SizedBox(height: 24),
          FilledButton(onPressed: _busy ? null : _save, child: Text(tr(l, 'حفظ', 'Save'))),
        ],
      ),
    );
  }
}
