import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/nutrition/nutrition_screen.dart';
import '../coach/coach_nutrition.dart';
import '../ai/ai_screens.dart';
import '../member/gyms_screen.dart';
import '../member/member_home.dart';
import '../nutrition/food_diary.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'profile_tab.dart';
import 'train_tab.dart';

/// The member side: home, training, food, gyms nearby, and the account.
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
    final pages = [
      MemberHome(onSeeGyms: () => setState(() => _index = 3), onTrain: () => setState(() => _index = 1)),
      const TrainTab(),
      const Column(children: [FoodDiaryCard(), CoachMealPlanCard(), AiNutritionCard(), Expanded(child: NutritionScreen())]),
      const GymsScreen(),
      const ProfileTab(),
    ];
    return Scaffold(
      body: SafeArea(child: IndexedStack(index: _index, children: pages)),
      bottomNavigationBar: PillNavBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home), label: ref.t('الرئيسية', 'Home')),
          NavigationDestination(icon: const Icon(Icons.fitness_center), label: ref.t('تمرين', 'Train')),
          NavigationDestination(icon: const Icon(Icons.restaurant), label: ref.t('أكل', 'Nutrition')),
          NavigationDestination(icon: const Icon(Icons.place_outlined), selectedIcon: const Icon(Icons.place), label: ref.t('جيمات', 'Gyms')),
          NavigationDestination(icon: const Icon(Icons.person_outline), selectedIcon: const Icon(Icons.person), label: ref.t('حسابي', 'Me')),
        ],
      ),
    );
  }
}
