import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/user_profile.dart';

/// Collects the data needed for nutrition targets and split recommendations.
/// Also reused from the profile tab to edit an existing profile.
class ProfileSetupScreen extends ConsumerStatefulWidget {
  const ProfileSetupScreen({super.key, this.existing});
  final UserProfile? existing;

  @override
  ConsumerState<ProfileSetupScreen> createState() => _ProfileSetupScreenState();
}

class _ProfileSetupScreenState extends ConsumerState<ProfileSetupScreen> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _age = TextEditingController(text: widget.existing?.age.toString());
  late final _height = TextEditingController(text: widget.existing?.heightCm.toStringAsFixed(0));
  late final _weight = TextEditingController(text: widget.existing?.weightKg.toStringAsFixed(1));
  late Sex _sex = widget.existing?.sex ?? Sex.male;
  late Goal _goal = widget.existing?.goal ?? Goal.tone;
  late Level _level = widget.existing?.level ?? Level.beginner;
  late ActivityLevel _activity = widget.existing?.activity ?? ActivityLevel.moderate;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _age, _height, _weight]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _num(String? v, double min, double max) {
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    return (n == null || n < min || n > max) ? '$min - $max' : null;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final uid = ref.read(authRepoProvider).currentUser!.uid;
    final profile = UserProfile(
      uid: uid,
      name: _name.text.trim(),
      sex: _sex,
      age: int.parse(_age.text),
      heightCm: double.parse(_height.text.replaceAll(',', '.')),
      weightKg: double.parse(_weight.text.replaceAll(',', '.')),
      goal: _goal,
      level: _level,
      activity: _activity,
      languageCode: ref.read(localeProvider),
    );
    await ref.read(userRepoProvider).saveProfile(profile);
    if (mounted) {
      setState(() => _busy = false);
      if (widget.existing != null) Navigator.of(context).pop();
    }
  }

  Widget _segmented<T>(String label, List<(T, String)> options, T value, ValueChanged<T> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (v, l) in options)
                ChoiceChip(label: Text(l), selected: v == value, onSelected: (_) => onChanged(v)),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(s.setupTitle)),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextFormField(
              controller: _name,
              decoration: InputDecoration(labelText: s.name),
              validator: (v) => (v ?? '').trim().isEmpty ? s.name : null,
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextFormField(
                  controller: _age,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: s.age),
                  validator: (v) => _num(v, 13, 90),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  controller: _height,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: s.height),
                  validator: (v) => _num(v, 120, 230),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  controller: _weight,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: s.weight),
                  validator: (v) => _num(v, 30, 250),
                ),
              ),
            ]),
            _segmented(s.sex, [(Sex.male, s.male), (Sex.female, s.female)], _sex, (v) => setState(() => _sex = v)),
            _segmented(s.goal, [(Goal.cut, s.cut), (Goal.bulk, s.bulk), (Goal.tone, s.tone)], _goal,
                (v) => setState(() => _goal = v)),
            _segmented(
                s.level,
                [(Level.beginner, s.beginner), (Level.intermediate, s.intermediate), (Level.advanced, s.advanced)],
                _level,
                (v) => setState(() => _level = v)),
            _segmented(
                s.activity,
                [for (var i = 0; i < ActivityLevel.values.length; i++) (ActivityLevel.values[i], s.activityLevels[i])],
                _activity,
                (v) => setState(() => _activity = v)),
            const SizedBox(height: 28),
            FilledButton(onPressed: _busy ? null : _save, child: Text(widget.existing == null ? s.next : s.save)),
          ],
        ),
      ),
    );
  }
}
