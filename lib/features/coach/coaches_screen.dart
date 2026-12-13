import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/coach.dart';
import 'chat_screen.dart';
import 'coach_profile_screen.dart';

/// Trainee tab: their active coach(es) on top, then the coach marketplace.
class CoachesScreen extends ConsumerWidget {
  const CoachesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final coaches = ref.watch(publishedCoachesProvider).value ?? const [];
    final now = DateTime.now();
    final mine = (ref.watch(mySubscriptionsProvider).value ?? const [])
        .where((x) => x.status == SubscriptionStatus.active && (x.endDate?.isAfter(now) ?? false))
        .toList();

    return ListView(padding: const EdgeInsets.all(16), children: [
      if (mine.isNotEmpty) ...[
        Text(s.myCoach, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        for (final sub in mine)
          Card(
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.sports)),
              title: Text(sub.coachName),
              subtitle: Text(sub.packageName),
              trailing: FilledButton.tonalIcon(
                icon: const Icon(Icons.chat),
                label: Text(s.chat),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ChatScreen(chatId: sub.chatId, title: sub.coachName),
                )),
              ),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CoachProfileScreen(coachId: sub.coachId),
              )),
            ),
          ),
        const SizedBox(height: 20),
      ],
      Text(s.findCoach, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      if (coaches.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(s.noCoaches))),
      for (final c in coaches)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Card(
            child: ListTile(
              contentPadding: const EdgeInsets.all(14),
              leading: CircleAvatar(child: Text(c.displayName.isEmpty ? '?' : c.displayName.characters.first)),
              title: Text(c.displayName),
              subtitle: Text([
                if (c.specialties.isNotEmpty) c.specialties.take(3).join(' · '),
                s.yearsExp(c.yearsExperience),
              ].join('\n')),
              isThreeLine: true,
              trailing: c.ratingCount == 0
                  ? null
                  : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.star, color: Colors.amber, size: 18),
                      Text(c.ratingAvg.toStringAsFixed(1)),
                    ]),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CoachProfileScreen(coachId: c.uid),
              )),
            ),
          ),
        ),
    ]);
  }
}
