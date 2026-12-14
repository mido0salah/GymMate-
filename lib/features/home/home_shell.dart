import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/services/push_service.dart';
import '../coach/coaches_screen.dart';
import '../nutrition/nutrition_screen.dart';
import '../profile/profile_screen.dart';
import '../progress/progress_screen.dart';
import '../splits/splits_screen.dart';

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
    final uid = ref.read(authRepoProvider).currentUser?.uid;
    if (uid != null) PushService.register(uid);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    const pages = [SplitsScreen(), NutritionScreen(), CoachesScreen(), ProgressScreen(), ProfileScreen()];
    return Scaffold(
      body: SafeArea(child: IndexedStack(index: _index, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.fitness_center), label: s.tabWorkouts),
          NavigationDestination(icon: const Icon(Icons.restaurant), label: s.tabNutrition),
          NavigationDestination(icon: const Icon(Icons.sports), label: s.coaches),
          NavigationDestination(icon: const Icon(Icons.show_chart), label: s.tabProgress),
          NavigationDestination(icon: const Icon(Icons.person), label: s.tabProfile),
        ],
      ),
    );
  }
}
