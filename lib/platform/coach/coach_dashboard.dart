import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../screens/chat_screen.dart';
import '../state.dart';
import '../ui.dart';
import 'client_detail.dart';
import 'coach_profile_form.dart';
import '../payments/payments.dart';

/// The coach's side: requests, clients, messages and profile.
class CoachDashboard extends ConsumerWidget {
  const CoachDashboard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final profile = ref.watch(myCoachProfileProvider);
    return profile.when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text(errorText(e, lang)))),
      data: (p) => p == null
          ? Scaffold(appBar: AppBar(title: Text(tr(lang, 'بروفايل الكوتش', 'Coach profile'))), body: const CoachProfileForm())
          : DefaultTabController(
              length: 3,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr(lang, 'لوحة الكوتش', 'Coach dashboard')),
                  actions: [
                    IconButton(
                      tooltip: tr(lang, 'باقاتي', 'My packages'),
                      icon: const Icon(Icons.sell_outlined),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyPackagesScreen())),
                    ),
                    IconButton(
                      tooltip: tr(lang, 'الأرباح', 'Earnings'),
                      icon: const Icon(Icons.account_balance_wallet_outlined),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WalletScreen(account: 'coach'))),
                    ),
                  ],
                  bottom: TabBar(tabs: [
                    Tab(text: tr(lang, 'العملاء', 'Clients')),
                    Tab(text: tr(lang, 'الرسايل', 'Messages')),
                    Tab(text: tr(lang, 'البروفايل', 'Profile')),
                  ]),
                ),
                body: TabBarView(children: [
                  const _ClientsTab(),
                  const _MessagesTab(),
                  ListView(children: [_PublishCard(profile: p), CoachProfileForm(initial: p)]),
                ]),
              ),
            ),
    );
  }
}

class _ClientsTab extends ConsumerWidget {
  const _ClientsTab();

  Future<void> _invite(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    var mode = 'online';
    final email = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(tr(lang, 'ادعي عميل', 'Invite a client')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: ctl, keyboardType: TextInputType.emailAddress, decoration: InputDecoration(labelText: tr(lang, 'إيميل العميل على GymMate', "Client's GymMate email"))),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'online', label: Text(tr(lang, 'أونلاين', 'Online'))),
                ButtonSegment(value: 'in_gym', label: Text(tr(lang, 'في الجيم', 'In gym'))),
              ],
              selected: {mode},
              onSelectionChanged: (s) => setLocal(() => mode = s.first),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'ابعت', 'Send'))),
          ],
        ),
      ),
    );
    ctl.dispose();
    if (email == null || email.isEmpty) return;
    try {
      await ref.read(apiProvider).post('/coach/clients/invite', {'email': email, 'mode': mode});
      ref.invalidate(coachClientsProvider);
      if (context.mounted) toast(context, tr(lang, 'الدعوة اتبعتت', 'Invite sent'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(coachClientsProvider);
        await ref.read(coachClientsProvider.future);
      },
      child: AsyncView(
        ref.watch(coachClientsProvider),
        onRetry: () => ref.invalidate(coachClientsProvider),
        builder: (links) {
          final requests = links.where((l) => l.status == 'pending' && l.source == 'request').toList();
          final invited = links.where((l) => l.status == 'pending' && l.source != 'request').toList();
          final current = links.where((l) => l.status == 'active' || l.status == 'paused').toList();
          return ListView(padding: const EdgeInsets.all(16), children: [
            FilledButton.tonalIcon(onPressed: () => _invite(context, ref), icon: const Icon(Icons.person_add_alt), label: Text(tr(lang, 'ادعي عميل بالإيميل', 'Invite a client by email'))),
            if (requests.isNotEmpty) SectionTitle(tr(lang, 'طلبات جديدة', 'New requests')),
            for (final l in requests)
              Card(
                child: ListTile(
                  title: Text(l.otherName),
                  subtitle: Text(l.mode == 'online' ? tr(lang, 'أونلاين', 'Online') : tr(lang, 'في الجيم', 'In gym')),
                  trailing: Wrap(children: [
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () async {
                        try {
                          await api.post('/coach/requests/${l.id}/respond', {'accept': false});
                          ref.invalidate(coachClientsProvider);
                        } catch (e) {
                          if (context.mounted) showError(context, ref, e);
                        }
                      },
                    ),
                    IconButton.filled(
                      icon: const Icon(Icons.check),
                      onPressed: () async {
                        try {
                          await api.post('/coach/requests/${l.id}/respond', {'accept': true});
                          ref.invalidate(coachClientsProvider);
                          ref.invalidate(conversationsProvider);
                        } catch (e) {
                          if (context.mounted) showError(context, ref, e);
                        }
                      },
                    ),
                  ]),
                ),
              ),
            SectionTitle(tr(lang, 'عملائي (${current.length})', 'My clients (${current.length})')),
            if (current.isEmpty) Text(tr(lang, 'لسه معندكش عملاء.', 'No clients yet.')),
            for (final l in current)
              Card(
                child: ListTile(
                  leading: CircleAvatar(child: Text(l.otherName.characters.first)),
                  title: Text(l.otherName),
                  subtitle: Text(l.lastWorkoutAt == null
                      ? tr(lang, 'لسه متمرنش', 'No workouts yet')
                      : tr(lang, 'آخر تمرين من ${DateTime.now().difference(l.lastWorkoutAt!).inDays} يوم', 'Last workout ${DateTime.now().difference(l.lastWorkoutAt!).inDays} days ago')),
                  trailing: l.status == 'paused' ? Chip(label: Text(tr(lang, 'متوقف', 'Paused'))) : const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ClientDetail(link: l))),
                ),
              ),
            if (invited.isNotEmpty) SectionTitle(tr(lang, 'دعوات مستنية رد', 'Invites waiting')),
            for (final l in invited) ListTile(title: Text(l.otherName), subtitle: Text(tr(lang, 'مستني موافقة العميل', 'Waiting for the client'))),
          ]);
        },
      ),
    );
  }
}

class _MessagesTab extends ConsumerWidget {
  const _MessagesTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(conversationsProvider);
        await ref.read(conversationsProvider.future);
      },
      child: AsyncView(
        ref.watch(conversationsProvider),
        builder: (list) => list.isEmpty
            ? ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش رسايل لسه.', 'No messages yet.')))])
            : ListView(children: [for (final c in list) ConversationTile(c: c)]),
      ),
    );
  }
}

class ConversationTile extends StatelessWidget {
  const ConversationTile({super.key, required this.c});
  final Conversation c;
  @override
  Widget build(BuildContext context) => ListTile(
        leading: CircleAvatar(child: Text(c.title.isEmpty ? '?' : c.title.characters.first)),
        title: Text(c.title),
        subtitle: Text(c.lastMessage ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: c.unread > 0 ? Badge(label: Text('${c.unread}')) : null,
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(conversationId: c.id, title: c.title))),
      );
}

class _PublishCard extends ConsumerWidget {
  const _PublishCard({required this.profile});
  final CoachProfile profile;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final published = profile.status == 'published';
    return Card(
      margin: const EdgeInsets.all(16),
      child: SwitchListTile(
        title: Text(tr(lang, 'ظاهر في البحث', 'Visible in coach search')),
        subtitle: Text(profile.verified ? tr(lang, 'حسابك موثّق ✔', 'Verified ✔') : tr(lang, 'ارفع شهاداتك عشان تتوثّق', 'Upload certificates to get verified')),
        value: published,
        onChanged: (v) async {
          try {
            await ref.read(apiProvider).post('/coach/profile/publish', {'published': v});
            ref.invalidate(myCoachProfileProvider);
          } catch (e) {
            if (context.mounted) showError(context, ref, e);
          }
        },
      ),
    );
  }
}
