import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';
import 'members_tab.dart';

class MemberDetailScreen extends ConsumerWidget {
  const MemberDetailScreen({super.key, required this.gym, required this.memberId});
  final Gym gym;
  final String memberId;

  Future<void> _renew(BuildContext context, WidgetRef ref, Member m) async {
    final s = ref.read(stringsProvider);
    final plans = ref.read(plansProvider(gym.id)).value ?? const [];
    if (plans.isEmpty) return;
    final plan = await showModalBottomSheet<MembershipPlan>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(s.renew, style: Theme.of(ctx).textTheme.titleMedium)),
          for (final p in plans)
            ListTile(
              title: Text(p.name),
              subtitle: Text('${p.durationDays} d'),
              trailing: Text('${p.price.toStringAsFixed(0)} ${gym.currency}'),
              onTap: () => Navigator.pop(ctx, p),
            ),
        ]),
      ),
    );
    if (plan == null) return;
    await ref.read(gymRepoProvider).renew(gym.id, m, plan);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.renewed)));
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, Member m) async {
    final s = ref.read(stringsProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${s.delete} ${m.name}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.delete)),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(gymRepoProvider).deleteMember(gym.id, m.id);
      if (context.mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final repo = ref.watch(gymRepoProvider);
    final fmt = DateFormat.yMMMd(s.lang);
    final timeFmt = DateFormat.yMMMd(s.lang).add_jm();

    return StreamBuilder<Member?>(
      stream: repo.watchMember(gym.id, memberId),
      builder: (context, snap) {
        final m = snap.data;
        if (m == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
        final st = m.statusAt(DateTime.now());
        final stLabel = switch (st) {
          MemberStatus.active => s.active,
          MemberStatus.expiringSoon => s.expiringSoon,
          MemberStatus.expired => s.expired,
        };
        final qr = MemberQr(gym.id, m.id, m.qrToken).encode();
        final code = m.joinCode(gym.id);
        return Scaffold(
          appBar: AppBar(title: Text(m.name), actions: [
            if (gym.isOwner(ref.read(authRepoProvider).currentUser?.uid ?? ''))
              IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _delete(context, ref, m)),
          ]),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: ListTile(
                leading: Icon(Icons.circle, color: statusColor(context, st)),
                title: Text('$stLabel · ${m.planName}'),
                subtitle: Text('${fmt.format(m.startDate)} → ${fmt.format(m.endDate)}\n${m.phone}'),
                isThreeLine: true,
                trailing: FilledButton(onPressed: () => _renew(context, ref, m), child: Text(s.renew)),
              ),
            ),
            const SizedBox(height: 16),
            Text(s.memberQr, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: QrImageView(data: qr, size: 200),
              ),
            ),
            const SizedBox(height: 16),
            Text(s.joinCode, style: Theme.of(context).textTheme.titleMedium),
            Text(s.joinCodeHelp, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: SelectableText(code, style: const TextStyle(fontFamily: 'monospace')),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: code));
                  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.copied)));
                },
              ),
            ),
            const SizedBox(height: 8),
            Text('${s.attendance} · ${s.visits(m.checkInCount)}', style: Theme.of(context).textTheme.titleMedium),
            StreamBuilder(
              stream: repo.watchMemberCheckIns(gym.id, m.id),
              builder: (context, snap) => Column(children: [
                for (final c in snap.data ?? const <CheckIn>[])
                  ListTile(dense: true, leading: const Icon(Icons.login), title: Text(timeFmt.format(c.time))),
              ]),
            ),
          ]),
        );
      },
    );
  }
}
