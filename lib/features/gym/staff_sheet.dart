import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';

/// Owner-only: shows the staff invite code and the current staff list.
class StaffSheet extends ConsumerStatefulWidget {
  const StaffSheet({super.key, required this.gym});
  final Gym gym;
  @override
  ConsumerState<StaffSheet> createState() => _StaffSheetState();
}

class _StaffSheetState extends ConsumerState<StaffSheet> {
  late Future<String> _code = ref.read(gymRepoProvider).staffCode(widget.gym.id);

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final gym = ref.watch(currentGymProvider) ?? widget.gym;
    final staff = gym.staffNames.entries.toList();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(s.staffCode, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          FutureBuilder<String>(
            future: _code,
            builder: (context, snap) => snap.hasData
                ? Row(children: [
                    Expanded(child: SelectableText(snap.data!, style: Theme.of(context).textTheme.titleLarge)),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () => Clipboard.setData(ClipboardData(text: snap.data!)),
                    ),
                  ])
                : const LinearProgressIndicator(),
          ),
          Text(s.staffCodeHelp, style: Theme.of(context).textTheme.bodySmall),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: Text(s.newCode),
              onPressed: () => setState(() {
                _code = ref.read(gymRepoProvider).staffCode(gym.id, regenerate: true);
              }),
            ),
          ),
          const Divider(),
          Text(s.staff, style: Theme.of(context).textTheme.titleMedium),
          if (staff.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(s.noStaff)),
          for (final e in staff)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.badge_outlined),
              title: Text(e.value),
              trailing: TextButton(
                onPressed: () => ref.read(gymRepoProvider).removeStaff(gym.id, e.key),
                child: Text(s.remove),
              ),
            ),
        ]),
      ),
    );
  }
}
