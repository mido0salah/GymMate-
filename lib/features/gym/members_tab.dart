import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';
import 'member_detail_screen.dart';

Color statusColor(BuildContext context, MemberStatus st) => switch (st) {
      MemberStatus.active => Theme.of(context).colorScheme.primary,
      MemberStatus.expiringSoon => Colors.amber,
      MemberStatus.expired => Theme.of(context).colorScheme.error,
    };

class MembersTab extends ConsumerStatefulWidget {
  const MembersTab({super.key, required this.gym});
  final Gym gym;
  @override
  ConsumerState<MembersTab> createState() => _MembersTabState();
}

class _MembersTabState extends ConsumerState<MembersTab> {
  String _query = '';
  MemberStatus? _filter;

  Future<void> _add() async {
    final s = ref.read(stringsProvider);
    final plans = ref.read(plansProvider(widget.gym.id)).value ?? const [];
    if (plans.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.noPlans)));
      return;
    }
    final name = TextEditingController();
    final phone = TextEditingController();
    var plan = plans.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(s.addMember),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: InputDecoration(labelText: s.name)),
            const SizedBox(height: 12),
            TextField(controller: phone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: s.phone)),
            const SizedBox(height: 12),
            DropdownButtonFormField<MembershipPlan>(
              initialValue: plan,
              decoration: InputDecoration(labelText: s.plan),
              items: [
                for (final p in plans)
                  DropdownMenuItem(value: p, child: Text('${p.name} · ${p.price.toStringAsFixed(0)} ${widget.gym.currency}')),
              ],
              onChanged: (p) => setLocal(() => plan = p ?? plan),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, name.text.trim().isNotEmpty), child: Text(s.save)),
          ],
        ),
      ),
    );
    if (ok == true) {
      final m = await ref.read(gymRepoProvider).addMember(widget.gym.id, name: name.text.trim(), phone: phone.text.trim(), plan: plan);
      if (mounted) {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetailScreen(gym: widget.gym, memberId: m.id)));
      }
    }
    name.dispose();
    phone.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final now = DateTime.now();
    final all = ref.watch(membersProvider(widget.gym.id)).value ?? const [];
    final q = _query.toLowerCase();
    final members = all
        .where((m) => q.isEmpty || m.name.toLowerCase().contains(q) || m.phone.contains(q))
        .where((m) => _filter == null || m.statusAt(now) == _filter)
        .toList();
    final fmt = DateFormat.yMMMd(s.lang);

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'addMember',
        onPressed: _add,
        icon: const Icon(Icons.person_add),
        label: Text(s.addMember),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: s.search),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            for (final (st, label) in [
              (null, s.all),
              (MemberStatus.active, s.active),
              (MemberStatus.expiringSoon, s.expiringSoon),
              (MemberStatus.expired, s.expired),
            ])
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: ChoiceChip(label: Text(label), selected: _filter == st, onSelected: (_) => setState(() => _filter = st)),
              ),
          ]),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: members.length,
            itemBuilder: (context, i) {
              final m = members[i];
              final st = m.statusAt(now);
              return ListTile(
                leading: CircleAvatar(backgroundColor: statusColor(context, st), radius: 6),
                title: Text(m.name),
                subtitle: Text('${m.planName} · ${s.endsOn(fmt.format(m.endDate))}'),
                trailing: Text(m.phone),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => MemberDetailScreen(gym: widget.gym, memberId: m.id)),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
