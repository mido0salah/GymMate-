import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../screens/chat_screen.dart';
import '../screens/checkin_screen.dart';
import '../screens/progress_screen.dart';
import '../state.dart';
import '../ui.dart';
import 'program_editor.dart';

final clientProgramsProvider = FutureProvider.family<List<Program>, String>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('/coach/clients/$clientId/programs') as Map;
  return [for (final p in r['items'] as List) Program(p as Map<String, dynamic>)];
});

/// A client as their coach sees them: progress (read-only), check-ins, plan.
class ClientDetail extends ConsumerWidget {
  const ClientDetail({super.key, required this.link});
  final CoachLink link;

  Future<void> _status(BuildContext context, WidgetRef ref, String status) async {
    try {
      await ref.read(apiProvider).post('/coach/clients/${link.clientUserId}/status', {'status': status});
      ref.invalidate(coachClientsProvider);
      if (context.mounted) Navigator.of(context).pop();
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final id = link.clientUserId;
    final active = link.status == 'active';
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(link.otherName),
          actions: [
            IconButton(icon: const Icon(Icons.chat_bubble_outline), onPressed: () => openChatForLink(context, ref, link.id, link.otherName)),
            PopupMenuButton<String>(
              onSelected: (v) => _status(context, ref, v),
              itemBuilder: (_) => [
                if (active) PopupMenuItem(value: 'paused', child: Text(tr(lang, 'إيقاف مؤقت', 'Pause'))),
                if (!active) PopupMenuItem(value: 'active', child: Text(tr(lang, 'استكمال', 'Resume'))),
                PopupMenuItem(value: 'ended', child: Text(tr(lang, 'إنهاء التدريب', 'End coaching'))),
              ],
            ),
          ],
          bottom: TabBar(tabs: [
            Tab(text: tr(lang, 'التقدّم', 'Progress')),
            Tab(text: tr(lang, 'المتابعات', 'Check-ins')),
            Tab(text: tr(lang, 'البرنامج', 'Program')),
          ]),
        ),
        body: !active
            ? Center(child: Text(tr(lang, 'التدريب متوقف. استكمله عشان تشوف بيانات العميل.', "Coaching is paused. Resume it to see the client's data.")))
            : TabBarView(children: [
                ProgressScreen(clientId: id),
                _Checkins(clientId: id),
                _Programs(clientId: id),
              ]),
      ),
    );
  }
}

class _Checkins extends ConsumerWidget {
  const _Checkins({required this.clientId});
  final String clientId;

  Future<void> _reply(BuildContext context, WidgetRef ref, Checkin c) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'ردك على متابعة ${c.weekStart}', 'Reply to ${c.weekStart}')),
        content: TextField(controller: ctl, maxLines: 4, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'ابعت', 'Send'))),
        ],
      ),
    );
    ctl.dispose();
    if (text == null || text.isEmpty) return;
    try {
      await ref.read(apiProvider).post('/coach/checkins/${c.id}/reply', {'reply': text});
      ref.invalidate(clientCheckinsProvider(clientId));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(clientCheckinsProvider(clientId));
        await ref.read(clientCheckinsProvider(clientId).future);
      },
      child: AsyncView(
        ref.watch(clientCheckinsProvider(clientId)),
        builder: (items) => ListView(padding: const EdgeInsets.all(16), children: [
          if (items.isEmpty) Text(tr(lang, 'العميل لسه مبعتش متابعة.', "The client hasn't sent a check-in yet.")),
          for (final c in items) CheckinTile(c: c, onReply: () => _reply(context, ref, c)),
        ]),
      ),
    );
  }
}

class _Programs extends ConsumerWidget {
  const _Programs({required this.clientId});
  final String clientId;

  Future<void> _assign(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final templates = await ref.read(templatesProvider.future);
    if (!context.mounted) return;
    final picked = await showModalBottomSheet<Program>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(tr(lang, 'ابدأ من برنامج جاهز وعدّله', 'Start from a template and adjust it'), style: Theme.of(ctx).textTheme.titleMedium)),
          for (final t in templates) ListTile(title: Text(t.title(lang)), subtitle: Text(tr(lang, '${t.days.length} أيام', '${t.days.length} days')), onTap: () => Navigator.pop(ctx, t)),
        ]),
      ),
    );
    if (picked == null || !context.mounted) return;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ProgramEditor(initial: picked, onSave: (body) => ref.read(apiProvider).post('/coach/clients/$clientId/programs', body)),
    ));
    if (saved == true) ref.invalidate(clientProgramsProvider(clientId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(clientProgramsProvider(clientId)),
      onRetry: () => ref.invalidate(clientProgramsProvider(clientId)),
      builder: (programs) => ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(onPressed: () => _assign(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'اعمل برنامج جديد للعميل', 'Create a new program for this client'))),
        const SizedBox(height: 8),
        if (programs.isEmpty) Text(tr(lang, 'لسه معملتش برنامج للعميل ده.', "You haven't made a program for this client yet.")),
        for (final p in programs)
          Card(
            child: ListTile(
              title: Text(p.title(lang)),
              subtitle: Text('${p.isActive ? tr(lang, 'البرنامج الحالي', 'Current program') : tr(lang, 'قديم', 'Older')} · v${p.version} · ${tr(lang, '${p.days.length} أيام', '${p.days.length} days')}'),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () async {
                final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
                  builder: (_) => ProgramEditor(initial: p, onSave: (body) => ref.read(apiProvider).put('/coach/clients/$clientId/programs/${p.id}', body)),
                ));
                if (saved == true) ref.invalidate(clientProgramsProvider(clientId));
              },
            ),
          ),
      ]),
    );
  }
}
