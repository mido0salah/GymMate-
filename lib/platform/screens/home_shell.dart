import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/nutrition/nutrition_screen.dart';
import '../state.dart';
import '../ui.dart';
import 'coaching_tab.dart';
import 'profile_tab.dart';
import 'progress_screen.dart';
import 'train_tab.dart';
import '../ai/ai_screens.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    // Send any workouts saved while offline.
    Future.microtask(() async {
      final n = await Outbox.flush(ref.read(apiProvider));
      if (n > 0) {
        ref.invalidate(workoutsProvider);
        ref.invalidate(summaryProvider);
        ref.invalidate(recordsProvider);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final unread = ref.watch(unreadCountProvider);
    const pages = [TrainTab(), Column(children: [AiNutritionCard(), Expanded(child: NutritionScreen())]), CoachingTab(), ProgressScreen(), ProfileTab()];
    return Scaffold(
      body: SafeArea(child: IndexedStack(index: _index, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.fitness_center), label: ref.t('تمرين', 'Train')),
          NavigationDestination(icon: const Icon(Icons.restaurant), label: ref.t('أكل', 'Nutrition')),
          NavigationDestination(
            icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.sports)),
            label: ref.t('كوتش', 'Coach'),
          ),
          NavigationDestination(icon: const Icon(Icons.show_chart), label: ref.t('تقدّمي', 'Progress')),
          NavigationDestination(icon: const Icon(Icons.person), label: ref.t('حسابي', 'Me')),
        ],
      ),
    );
  }
}
