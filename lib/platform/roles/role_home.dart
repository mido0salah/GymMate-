import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../coach/coach_dashboard.dart';
import '../coach/coach_desk.dart';
import '../gym/classes.dart';
import '../gym/gym_dashboard.dart';
import '../screens/home_shell.dart';
import '../screens/profile_tab.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'persona.dart';

/// Opens the side of the app the person picked.
class RoleHome extends StatelessWidget {
  const RoleHome({super.key, required this.persona});
  final Persona persona;
  @override
  Widget build(BuildContext context) => switch (persona) {
        Persona.member => const HomeShell(),
        Persona.coach => const CoachShell(),
        Persona.owner => GymDashboard(mode: GymMode.owner, onAccount: () => openAccount(context)),
        Persona.sales => GymDashboard(mode: GymMode.sales, onAccount: () => openAccount(context)),
      };
}

void openAccount(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(), body: const ProfileTab())));

/// The coach side: a summary home, clients and messages, and the account.
class CoachShell extends ConsumerStatefulWidget {
  const CoachShell({super.key});
  @override
  ConsumerState<CoachShell> createState() => _CoachShellState();
}

class _CoachShellState extends ConsumerState<CoachShell> {
  int _index = 0;
  @override
  Widget build(BuildContext context) {
    final unread = ref.watch(unreadCountProvider);
    return Scaffold(
      body: IndexedStack(index: _index, children: [
        SafeArea(child: CoachHome(onClients: () => setState(() => _index = 1))),
        const CoachDashboard(),
        const SafeArea(child: ProfileTab()),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home), label: ref.t('الرئيسية', 'Home')),
          NavigationDestination(
            icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.groups_outlined)),
            label: ref.t('عملائي', 'Clients'),
          ),
          NavigationDestination(icon: const Icon(Icons.person_outline), selectedIcon: const Icon(Icons.person), label: ref.t('حسابي', 'Me')),
        ],
      ),
    );
  }
}

/// Earnings, requests and clients at a glance.
class CoachHome extends ConsumerWidget {
  const CoachHome({super.key, required this.onClients});
  final VoidCallback onClients;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    final profile = ref.watch(myCoachProfileProvider);
    return RefreshIndicator(
      onRefresh: () async {
        refreshCoachDesk(ref);
        ref.invalidate(walletProvider('coach'));
        ref.invalidate(conversationsProvider);
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 16, 18, 24), children: [
        Text(tr(lang, 'لوحة الكوتش', 'Coach home'), style: const TextStyle(color: GM.muted, fontSize: 13)),
        Text(me?.displayName ?? '', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
        const SizedBox(height: 14),
        const GymCoachPanel(),
        if (profile.hasValue && profile.value == null)
          Panel(
            border: GM.accent,
            onTap: onClients,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(lang, 'اعمل بروفايل الكوتش بتاعك', 'Create your coach profile'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(tr(lang, 'اظهر للمتدربين في كل الجيمات، وانزل برامجك ببلاش. GymMate بياخد 15% بس من كل اشتراك.',
                      'Show up for members in every gym and list your programs free. GymMate takes only 15% of each subscription.'),
                  style: const TextStyle(color: GM.muted, height: 1.5)),
              const SizedBox(height: 12),
              FilledButton(onPressed: onClients, child: Text(tr(lang, 'ابدأ', 'Start'))),
            ]),
          )
        else
          CoachToday(onClients: onClients),
      ]),
    );
  }
}
