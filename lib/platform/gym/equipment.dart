import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// The gym's equipment: what each branch has, reporting what's broken, and
// what's due for service. Members' AI programs use the working equipment.

final gymEquipmentProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/equipment') as Map<String, dynamic>;
});

const equipmentKinds = {
  'barbell': ('بار حديد', 'Barbell'),
  'dumbbell': ('دمبلز', 'Dumbbells'),
  'machine': ('ماكينة', 'Machine'),
  'cable': ('كابل', 'Cable'),
  'smith': ('سميث', 'Smith machine'),
  'kettlebell': ('كيتل بل', 'Kettlebell'),
  'band': ('أستك', 'Band'),
  'bodyweight': ('وزن الجسم', 'Bodyweight'),
  'cardio': ('كارديو', 'Cardio'),
  'other': ('حاجة تانية', 'Other'),
};

class EquipmentScreen extends ConsumerWidget {
  const EquipmentScreen({super.key, required this.gym});
  final GymInfo gym;

  Future<void> _run(BuildContext context, WidgetRef ref, Future<void> Function() f) async {
    try {
      await f();
      ref.invalidate(gymEquipmentProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _form(BuildContext context, WidgetRef ref, [Map<String, dynamic>? e]) async {
    final lang = ref.read(langProvider);
    final branches = await ref.read(branchesProvider(gym.id).future).catchError((_) => <Branch>[]);
    if (!context.mounted) return;
    final name = TextEditingController(text: e?['name'] as String? ?? '');
    final qty = TextEditingController(text: '${e?['quantity'] ?? 1}');
    final every = TextEditingController(text: e?['serviceEveryDays'] == null ? '' : '${e!['serviceEveryDays']}');
    var kind = e?['kind'] as String? ?? 'machine';
    var branchId = e?['branchId'] as String?;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(e == null ? tr(lang, 'جهاز جديد', 'New equipment') : tr(lang, 'تعديل', 'Edit')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name')),
                ),
                DropdownButtonFormField<String>(
                  initialValue: kind,
                  decoration: InputDecoration(labelText: tr(lang, 'النوع', 'Kind')),
                  items: [for (final k in equipmentKinds.entries) DropdownMenuItem(value: k.key, child: Text(tr(lang, k.value.$1, k.value.$2)))],
                  onChanged: (v) => set(() => kind = v ?? kind),
                ),
                if (branches.length > 1)
                  DropdownButtonFormField<String?>(
                    initialValue: branchId,
                    decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch')),
                    items: [
                      DropdownMenuItem(value: null, child: Text(tr(lang, 'كل الفروع', 'All branches'))),
                      for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name)),
                    ],
                    onChanged: (v) => set(() => branchId = v),
                  ),
                TextField(
                  controller: qty,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr(lang, 'العدد', 'Quantity')),
                ),
                TextField(
                  controller: every,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr(lang, 'صيانة كل كام يوم (اختياري)', 'Service every N days (optional)')),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final body = {'name': name.text.trim(), 'kind': kind, 'branchId': branchId, 'quantity': int.tryParse(qty.text.trim()) ?? 1, 'serviceEveryDays': int.tryParse(every.text.trim())};
    final api = ref.read(apiProvider);
    await _run(context, ref, () => e == null ? api.post('/gyms/${gym.id}/equipment', body) : api.patch('/gyms/${gym.id}/equipment/${e['id']}', body));
  }

  Future<void> _report(BuildContext context, WidgetRef ref, Map<String, dynamic> e) async {
    final lang = ref.read(langProvider);
    final issue = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'بلّغ عن عطل: ${e['name']}', 'Report a fault: ${e['name']}')),
        content: TextField(
          controller: issue,
          maxLength: 300,
          decoration: InputDecoration(labelText: tr(lang, 'إيه المشكلة؟', "What's wrong?")),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'بلّغ', 'Report'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _run(context, ref, () => ref.read(apiProvider).post('/gyms/${gym.id}/equipment/${e['id']}/report', {'issue': issue.text.trim()}));
    if (context.mounted) toast(context, tr(lang, 'اتبلّغ والمدير هيوصله إشعار', 'Reported; the manager is notified'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final data = ref.watch(gymEquipmentProvider(gym.id));
    final canManage = data.value?['canManage'] == true;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'أجهزة الجيم', 'Equipment'))),
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => _form(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'جهاز جديد', 'Add equipment'))) : null,
      body: AsyncView(
        data,
        onRetry: () => ref.invalidate(gymEquipmentProvider(gym.id)),
        builder: (d) {
          final items = (d['items'] as List).cast<Map<String, dynamic>>();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Pill(tr(lang, '${items.length} جهاز', '${items.length} items')),
                  if ((d['outOfOrder'] as int) > 0) Pill(tr(lang, '${d['outOfOrder']} عطلان', '${d['outOfOrder']} out of order'), fg: GM.warn, bg: GM.warnBg),
                  if ((d['serviceDue'] as int) > 0) Pill(tr(lang, '${d['serviceDue']} محتاج صيانة', '${d['serviceDue']} due for service'), fg: GM.warn, bg: GM.warnBg),
                ],
              ),
              const SizedBox(height: 8),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    tr(lang, 'سجّل أجهزة الجيم عشان الأعضاء يطلعلهم برنامج AI على الأجهزة اللي عندكم فعلاً.', 'List your equipment so members get AI programs built for what you really have.'),
                  ),
                ),
              for (final e in items)
                Card(
                  child: ListTile(
                    leading: Icon(e['status'] == 'out_of_order' ? Icons.build_circle : Icons.fitness_center, color: e['status'] == 'out_of_order' ? GM.warn : null),
                    title: Text('${e['name']}${(e['quantity'] as int) > 1 ? ' ×${e['quantity']}' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      [
                        tr(lang, equipmentKinds[e['kind']]?.$1 ?? e['kind'] as String, equipmentKinds[e['kind']]?.$2 ?? e['kind'] as String),
                        if (e['branchName'] != null) e['branchName'] as String,
                        if (e['status'] == 'out_of_order') tr(lang, 'عطلان: ${e['issue']}', 'Out of order: ${e['issue']}'),
                        if (e['serviceDue'] == true) tr(lang, 'الصيانة ${e['nextServiceOn']}', 'Service ${e['nextServiceOn']}'),
                      ].join(' · '),
                    ),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) => switch (v) {
                        'report' => _report(context, ref, e),
                        'fixed' => _run(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/equipment/${e['id']}', {'status': 'working'})),
                        'serviced' => _run(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/equipment/${e['id']}', {'serviced': true})),
                        'edit' => _form(context, ref, e),
                        _ => _run(context, ref, () => ref.read(apiProvider).patch('/gyms/${gym.id}/equipment/${e['id']}', {'status': 'retired'})),
                      },
                      itemBuilder: (_) => [
                        if (e['status'] == 'working') PopupMenuItem(value: 'report', child: Text(tr(lang, 'بلّغ عن عطل', 'Report a fault'))),
                        if (canManage && e['status'] == 'out_of_order') PopupMenuItem(value: 'fixed', child: Text(tr(lang, 'اتصلّح', 'Fixed'))),
                        if (canManage) PopupMenuItem(value: 'serviced', child: Text(tr(lang, 'اتعملّه صيانة النهارده', 'Serviced today'))),
                        if (canManage) PopupMenuItem(value: 'edit', child: Text(tr(lang, 'تعديل', 'Edit'))),
                        if (canManage) PopupMenuItem(value: 'retire', child: Text(tr(lang, 'شيله من القائمة', 'Retire'))),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
