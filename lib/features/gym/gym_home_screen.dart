import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';
import 'gym_dashboard_tab.dart';
import 'members_tab.dart';
import 'plans_tab.dart';
import 'scan_tab.dart';

/// Entry point for gym owners. Lets them create a gym (or more branches) and
/// switch between branches.
class GymHomeScreen extends ConsumerStatefulWidget {
  const GymHomeScreen({super.key});
  @override
  ConsumerState<GymHomeScreen> createState() => _GymHomeScreenState();
}

class _GymHomeScreenState extends ConsumerState<GymHomeScreen> {
  int _tab = 0;

  Future<void> _createGym() async {
    final s = ref.read(stringsProvider);
    final name = TextEditingController();
    final city = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.createGym),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: s.gymName)),
          const SizedBox(height: 12),
          TextField(controller: city, decoration: InputDecoration(labelText: s.city)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, name.text.trim().isNotEmpty), child: Text(s.create)),
        ],
      ),
    );
    if (ok == true) {
      final uid = ref.read(authRepoProvider).currentUser!.uid;
      final id = await ref.read(gymRepoProvider).createGym(
            Gym(id: '', name: name.text.trim(), ownerUid: uid, city: city.text.trim()),
          );
      ref.read(selectedGymIdProvider.notifier).select(id);
    }
    name.dispose();
    city.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final gymsAsync = ref.watch(ownedGymsProvider);
    final gyms = gymsAsync.value ?? const <Gym>[];
    final gym = ref.watch(currentGymProvider);

    if (gymsAsync.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (gym == null) {
      return Scaffold(
        appBar: AppBar(title: Text(s.gymDashboard)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.storefront, size: 72),
              const SizedBox(height: 12),
              Text(s.gymDashboardSub, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton.icon(onPressed: _createGym, icon: const Icon(Icons.add), label: Text(s.createGym)),
            ]),
          ),
        ),
      );
    }

    final tabs = [
      GymDashboardTab(gym: gym),
      MembersTab(gym: gym),
      ScanTab(gym: gym, active: _tab == 2),
      PlansTab(gym: gym),
    ];

    return Scaffold(
      appBar: AppBar(
        title: gyms.length > 1
            ? DropdownButton<String>(
                value: gym.id,
                underline: const SizedBox.shrink(),
                items: [for (final g in gyms) DropdownMenuItem(value: g.id, child: Text(g.name))],
                onChanged: (id) => id == null ? null : ref.read(selectedGymIdProvider.notifier).select(id),
              )
            : Text(gym.name),
        actions: [
          IconButton(tooltip: s.addBranch, icon: const Icon(Icons.add_business), onPressed: _createGym),
        ],
      ),
      body: IndexedStack(index: _tab, children: tabs),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.dashboard), label: s.tabDashboard),
          NavigationDestination(icon: const Icon(Icons.people), label: s.tabMembers),
          NavigationDestination(icon: const Icon(Icons.qr_code_scanner), label: s.tabScan),
          NavigationDestination(icon: const Icon(Icons.sell), label: s.tabPlans),
        ],
      ),
    );
  }
}
