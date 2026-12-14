import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../location.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

String staffRoleName(String r, String lang) => switch (r) {
      'gym_owner' => tr(lang, 'المالك', 'Owner'),
      'gym_manager' => tr(lang, 'مدير الجيم', 'Gym manager'),
      'branch_manager' => tr(lang, 'مدير فرع', 'Branch manager'),
      'receptionist' => tr(lang, 'سيلز / ريسبشن', 'Sales / front desk'),
      'gym_coach' => tr(lang, 'كوتش في الجيم', 'Gym coach'),
      _ => r,
    };

/// A new owner registers their gym and first branch.
class CreateGymScreen extends ConsumerStatefulWidget {
  const CreateGymScreen({super.key, this.leading});
  final Widget? leading;
  @override
  ConsumerState<CreateGymScreen> createState() => _CreateGymScreenState();
}

class _CreateGymScreenState extends ConsumerState<CreateGymScreen> {
  final _name = TextEditingController(), _city = TextEditingController(), _branch = TextEditingController(), _address = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _city, _branch, _address]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _create() async {
    if (_name.text.trim().length < 2) return;
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/gyms', {
        'name': _name.text.trim(),
        'city': _city.text.trim(),
        'firstBranch': {'name': _branch.text.trim().length >= 2 ? _branch.text.trim() : _name.text.trim(), 'address': _address.text.trim()},
      });
      ref.invalidate(meProvider);
      ref.invalidate(staffGymsProvider);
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
      appBar: AppBar(leading: widget.leading),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        Text(tr(lang, 'سجّل جيمك', 'Register your gym'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(tr(lang, 'دقيقة واحدة، وبعدها تضيف الباقات والسيلز وتبدأ تستقبل أعضاء.', 'One minute, then add plans and sales staff and start taking members.'),
            style: const TextStyle(color: GM.muted, height: 1.5)),
        const SizedBox(height: 20),
        TextField(controller: _name, decoration: InputDecoration(labelText: tr(lang, 'اسم الجيم', 'Gym name'))),
        const SizedBox(height: 12),
        TextField(controller: _city, decoration: InputDecoration(labelText: tr(lang, 'المدينة', 'City'))),
        const SizedBox(height: 12),
        TextField(controller: _branch, decoration: InputDecoration(labelText: tr(lang, 'اسم الفرع (مثلاً المعادي)', 'Branch name (e.g. Maadi)'))),
        const SizedBox(height: 12),
        TextField(controller: _address, decoration: InputDecoration(labelText: tr(lang, 'العنوان', 'Address'))),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _create, child: Text(tr(lang, 'سجّل الجيم', 'Register gym'))),
      ]),
    );
  }
}

/// The team: owners add sales/front desk and managers by their GymMate email.
class StaffTab extends ConsumerWidget {
  const StaffTab({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final branches = await ref.read(branchesProvider(gym.id).future);
    if (!context.mounted) return;
    final email = TextEditingController();
    var role = 'receptionist';
    var branchId = branches.firstOrNull?.id;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(tr(lang, 'ضيف حد للفريق', 'Add to the team')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: email, keyboardType: TextInputType.emailAddress, decoration: InputDecoration(labelText: tr(lang, 'إيميله على GymMate', 'Their GymMate email'))),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: role,
                isExpanded: true,
                decoration: InputDecoration(labelText: tr(lang, 'الدور', 'Role')),
                items: [for (final r in ['receptionist', 'branch_manager', 'gym_manager', 'gym_coach']) DropdownMenuItem(value: r, child: Text(staffRoleName(r, lang)))],
                onChanged: (v) => setLocal(() => role = v!),
              ),
              if (role != 'gym_manager' && branches.length > 1) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: branchId,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch')),
                  items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                  onChanged: (v) => setLocal(() => branchId = v),
                ),
              ],
              const SizedBox(height: 10),
              Text(tr(lang, 'لازم يكون عمل حساب على GymMate الأول.', 'They need a GymMate account first.'), style: const TextStyle(fontSize: 12, color: GM.faint)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(style: FilledButton.styleFrom(minimumSize: const Size(0, 44)), onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'ضيف', 'Add'))),
          ],
        ),
      ),
    );
    final value = email.text.trim();
    email.dispose();
    if (ok != true || value.isEmpty) return;
    try {
      await ref.read(apiProvider).post('/gyms/${gym.id}/staff', {
        'email': value,
        'role': role,
        if (role != 'gym_manager' && branchId != null) 'branchId': branchId,
      });
      ref.invalidate(gymStaffProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () => _add(context, ref),
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr(lang, 'ضيف سيلز', 'Add sales')),
      ),
      body: AsyncView(
        ref.watch(gymStaffProvider(gym.id)),
        onRetry: () => ref.invalidate(gymStaffProvider(gym.id)),
        builder: (list) => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), children: [
          Text(tr(lang, 'الفريق', 'Team'), style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(tr(lang, 'السيلز بيشوفوا الأعضاء والاشتراكات والدخول بس، مش الإيرادات.', 'Sales see members, memberships and check-ins, not revenue.'),
              style: const TextStyle(color: GM.muted)),
          const SizedBox(height: 12),
          for (final s in list)
            Card(
              child: ListTile(
                leading: CircleAvatar(backgroundColor: GM.surfaceHigh, child: Text((s['displayName'] as String).characters.firstOrNull ?? '?')),
                title: Text(s['displayName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('${staffRoleName(s['role'] as String, lang)} · ${s['email'] ?? s['phone'] ?? ''}'),
                trailing: s['role'] == 'gym_owner'
                    ? null
                    : IconButton(
                        tooltip: tr(lang, 'شيل', 'Remove'),
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: () async {
                          try {
                            await ref.read(apiProvider).delete('/gyms/${gym.id}/staff/${s['grantId']}');
                            ref.invalidate(gymStaffProvider(gym.id));
                          } catch (e) {
                            if (context.mounted) showError(context, ref, e);
                          }
                        },
                      ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Gym page settings members see: listed or not, and per branch the photos,
/// location and capacity that drive "busy now".
class GymSettingsScreen extends ConsumerWidget {
  const GymSettingsScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'صفحة الجيم', 'Gym page'))),
      body: AsyncView(
        ref.watch(branchesProvider(gym.id)),
        onRetry: () => ref.invalidate(branchesProvider(gym.id)),
        builder: (branches) => ListView(padding: const EdgeInsets.all(16), children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: gym.json['listed'] as bool? ?? true,
            title: Text(tr(lang, 'ظاهر للمتدربين في "جيمات"', 'Shown to members in "Gyms"')),
            onChanged: (v) async {
              try {
                await ref.read(apiProvider).patch('/gyms/${gym.id}', {'listed': v});
                ref.invalidate(staffGymsProvider);
              } catch (e) {
                if (context.mounted) showError(context, ref, e);
              }
            },
          ),
          for (final b in branches) _BranchEditor(gymId: gym.id, branch: b),
        ]),
      ),
    );
  }
}

class _BranchEditor extends ConsumerStatefulWidget {
  const _BranchEditor({required this.gymId, required this.branch});
  final String gymId;
  final Branch branch;
  @override
  ConsumerState<_BranchEditor> createState() => _BranchEditorState();
}

class _BranchEditorState extends ConsumerState<_BranchEditor> {
  late final _capacity = TextEditingController(text: '${widget.branch.json['capacity'] ?? ''}');
  late final _photos = TextEditingController(text: [for (final u in widget.branch.json['photoUrls'] as List? ?? const []) u].join('\n'));
  late final _address = TextEditingController(text: widget.branch.json['address'] as String? ?? '');
  double? _lat, _lng;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _lat = (widget.branch.json['latitude'] as num?)?.toDouble();
    _lng = (widget.branch.json['longitude'] as num?)?.toDouble();
  }

  @override
  void dispose() {
    _capacity.dispose();
    _photos.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).patch('/gyms/${widget.gymId}/branches/${widget.branch.id}', {
        'capacity': int.tryParse(_capacity.text.trim()),
        'address': _address.text.trim(),
        'photoUrls': [for (final l in _photos.text.split('\n')) if (l.trim().isNotEmpty) l.trim()],
        if (_lat != null) 'latitude': _lat,
        if (_lng != null) 'longitude': _lng,
      });
      ref.invalidate(branchesProvider(widget.gymId));
      ref.invalidate(discoverGymsProvider);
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
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.branch.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          TextField(controller: _address, decoration: InputDecoration(labelText: tr(lang, 'العنوان', 'Address'))),
          const SizedBox(height: 10),
          TextField(
            controller: _capacity,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: tr(lang, 'السعة (أقصى عدد في نفس الوقت)', 'Capacity (most people at once)')),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _photos,
            minLines: 2,
            maxLines: 5,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(labelText: tr(lang, 'لينكات الصور (لينك في كل سطر، https)', 'Photo links (one https link per line)')),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Text(
                _lat == null ? tr(lang, 'مفيش لوكيشن متسجل', 'No location set') : tr(lang, 'اللوكيشن متسجل', 'Location set'),
                style: TextStyle(color: _lat == null ? GM.warn : GM.good),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final p = await currentPosition();
                if (p == null) {
                  if (context.mounted) toast(context, tr(lang, 'شغّل اللوكيشن واسمح للتطبيق', 'Turn on location and allow the app'));
                  return;
                }
                setState(() {
                  _lat = p.latitude;
                  _lng = p.longitude;
                });
              },
              icon: const Icon(Icons.my_location, size: 18),
              label: Text(tr(lang, 'أنا في الفرع دلوقتي', "I'm at the branch")),
            ),
          ]),
          const SizedBox(height: 12),
          FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'احفظ', 'Save'))),
        ]),
      ),
    );
  }
}
