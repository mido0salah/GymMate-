import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../coach/coach_dashboard.dart';
import '../gym/gym_dashboard.dart';
import '../payments/payments.dart' show egp;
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
        ref.invalidate(coachClientsProvider);
        ref.invalidate(walletProvider('coach'));
        ref.invalidate(conversationsProvider);
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 16, 18, 24), children: [
        Text(tr(lang, 'لوحة الكوتش', 'Coach home'), style: const TextStyle(color: GM.muted, fontSize: 13)),
        Text(me?.displayName ?? '', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
        const SizedBox(height: 14),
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
        else ...[
          _Earnings(lang: lang),
          const SizedBox(height: 10),
          AsyncView(
            ref.watch(coachClientsProvider),
            onRetry: () => ref.invalidate(coachClientsProvider),
            builder: (links) {
              final pending = links.where((l) => l.status == 'pending').toList();
              final active = links.where((l) => l.status == 'active').toList();
              final unread = ref.watch(unreadCountProvider);
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Metric(tr(lang, 'عملاء نشطين', 'Active clients'), '${active.length}', note: tr(lang, '${active.where((l) => l.mode == 'in_gym').length} في جيمات', '${active.where((l) => l.mode == 'in_gym').length} in gyms'))),
                  const SizedBox(width: 10),
                  Expanded(child: Metric(tr(lang, 'طلبات', 'Requests'), '${pending.length}', note: pending.isEmpty ? null : tr(lang, 'رد عليهم', 'reply'), noteColor: GM.warn)),
                  const SizedBox(width: 10),
                  Expanded(child: Metric(tr(lang, 'رسايل', 'Messages'), '$unread', note: unread == 0 ? null : tr(lang, 'مش مقروءة', 'unread'), noteColor: GM.warn)),
                ]),
                Heading(tr(lang, 'طلبات جديدة', 'New requests'), action: tr(lang, 'الكل', 'All'), onAction: onClients),
                if (pending.isEmpty) Text(tr(lang, 'مفيش طلبات جديدة', 'No new requests'), style: const TextStyle(color: GM.muted)),
                for (final l in pending.take(3)) _ClientRow(link: l, onTap: onClients),
                Heading(tr(lang, 'عملائك', 'Your clients'), action: tr(lang, 'الكل', 'All'), onAction: onClients),
                if (active.isEmpty) Text(tr(lang, 'ادعي أول عميل من "عملائي"', 'Invite your first client from "Clients"'), style: const TextStyle(color: GM.muted)),
                for (final l in active.take(4)) _ClientRow(link: l, onTap: onClients),
              ]);
            },
          ),
        ],
      ]),
    );
  }
}

class _Earnings extends ConsumerWidget {
  const _Earnings({required this.lang});
  final String lang;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final w = ref.watch(walletProvider('coach')).value;
    return Panel(
      border: GM.border,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr(lang, 'أرباحك (بعد عمولة GymMate 15%)', 'Your earnings (after the 15% GymMate fee)'), style: const TextStyle(color: GM.muted, fontSize: 13)),
        Text(egp(w?.lifetimeSales ?? 0, lang), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: GM.accent)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 6, children: [
          Pill(tr(lang, 'متاح للسحب ${egp(w?.available ?? 0, lang)}', 'Available ${egp(w?.available ?? 0, lang)}')),
          if ((w?.pending ?? 0) > 0) Pill(tr(lang, 'معلّق ${egp(w!.pending, lang)}', 'Pending ${egp(w.pending, lang)}'), fg: GM.warn, bg: GM.warnBg),
        ]),
      ]),
    );
  }
}

class _ClientRow extends StatelessWidget {
  const _ClientRow({required this.link, required this.onTap});
  final CoachLink link;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Panel(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          onTap: onTap,
          child: Row(children: [
            CircleAvatar(backgroundColor: GM.surfaceHigh, child: Text(link.otherName.characters.firstOrNull ?? '?')),
            const SizedBox(width: 12),
            Expanded(child: Text(link.otherName, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
            const Icon(Icons.chevron_left, color: GM.faint),
          ]),
        ),
      );
}
