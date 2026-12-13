import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';

/// Trainee view: shows the entry QR for each linked gym membership.
class MyGymScreen extends ConsumerWidget {
  const MyGymScreen({super.key});

  Future<void> _join(BuildContext context, WidgetRef ref) async {
    final s = ref.read(stringsProvider);
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.joinGym),
        content: TextField(controller: ctl, decoration: InputDecoration(labelText: s.enterJoinCode)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.join)),
        ],
      ),
    );
    final code = ctl.text;
    ctl.dispose();
    if (ok != true || code.trim().isEmpty) return;
    try {
      await ref.read(gymRepoProvider).joinWithCode(code);
    } catch (_) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.joinFailed)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final memberships = ref.watch(myMembershipsProvider).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(s.myGym)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _join(context, ref),
        icon: const Icon(Icons.link),
        label: Text(s.joinGym),
      ),
      body: memberships.isEmpty
          ? Center(child: Text(s.noMemberships))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
              for (final m in memberships)
                _MembershipCard(gymId: m['gymId'] as String, memberId: m['memberId'] as String, gymName: m['gymName'] as String? ?? ''),
            ]),
    );
  }
}

class _MembershipCard extends ConsumerWidget {
  const _MembershipCard({required this.gymId, required this.memberId, required this.gymName});
  final String gymId;
  final String memberId;
  final String gymName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    return StreamBuilder<Member?>(
      stream: ref.watch(gymRepoProvider).watchMember(gymId, memberId),
      builder: (context, snap) {
        final m = snap.data;
        if (m == null) return const SizedBox.shrink();
        final st = m.statusAt(DateTime.now());
        final color = switch (st) {
          MemberStatus.active => Theme.of(context).colorScheme.primary,
          MemberStatus.expiringSoon => Colors.amber,
          MemberStatus.expired => Theme.of(context).colorScheme.error,
        };
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Text(gymName, style: Theme.of(context).textTheme.titleLarge),
              Text(s.endsOn(DateFormat.yMMMd(s.lang).format(m.endDate)), style: TextStyle(color: color)),
              const SizedBox(height: 12),
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: QrImageView(data: MemberQr(gymId, m.id, m.qrToken).encode(), size: 220),
              ),
              const SizedBox(height: 8),
              Text(s.showAtEntrance),
            ]),
          ),
        );
      },
    );
  }
}
