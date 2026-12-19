import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../nutrition/food_diary.dart';
import '../screens/report_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/checkin_screen.dart';
import '../screens/progress_screen.dart';
import '../state.dart';
import '../ui.dart';
import 'coach_desk.dart';
import 'coach_nutrition.dart';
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
      refreshCoachDesk(ref);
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
    final paused = Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(tr(lang, 'التدريب متوقف. استكمله عشان تشوف بيانات العميل.', "Coaching is paused. Resume it to see the client's data."), textAlign: TextAlign.center),
      ),
    );
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: Text(link.otherName),
          actions: [
            if (active)
              IconButton(
                tooltip: tr(lang, 'تقرير التقدم', 'Progress report'),
                icon: const Icon(Icons.assessment_outlined),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReportScreen(clientId: id, clientName: link.otherName))),
              ),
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
          bottom: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: tr(lang, 'نظرة عامة', 'Overview')),
            Tab(text: tr(lang, 'التقدّم', 'Progress')),
            Tab(text: tr(lang, 'المتابعات', 'Check-ins')),
            Tab(text: tr(lang, 'البرنامج', 'Program')),
            Tab(text: tr(lang, 'التغذية', 'Nutrition')),
          ]),
        ),
        body: TabBarView(children: [
          ClientOverview(clientId: id),
          if (active) ProgressScreen(clientId: id) else paused,
          if (active) _Checkins(clientId: id) else paused,
          if (active) _Programs(clientId: id) else paused,
          if (active) Column(children: [ClientDiaryCard(clientId: id), Expanded(child: ClientNutrition(clientId: id))]) else paused,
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
      refreshCoachDesk(ref);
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
    final library = await ref.read(coachLibraryProvider.future).catchError((_) => <Program>[]);
    if (!context.mounted) return;
    final choice = await showModalBottomSheet<(Program, bool)>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, scroll) => ListView(controller: scroll, children: [
          if (library.isNotEmpty) ...[
            ListTile(title: Text(tr(lang, 'من مكتبتي', 'From my library'), style: Theme.of(ctx).textTheme.titleMedium)),
            for (final p in library)
              ListTile(
                leading: const Icon(Icons.library_books_outlined),
                title: Text(p.title(lang)),
                subtitle: Text(tr(lang, '${p.dayCount} أيام', '${p.dayCount} days')),
                onTap: () => Navigator.pop(ctx, (p, true)),
              ),
          ],
          ListTile(title: Text(tr(lang, 'ابدأ من برنامج جاهز وعدّله', 'Start from a template and adjust it'), style: Theme.of(ctx).textTheme.titleMedium)),
          ListTile(leading: const Icon(Icons.edit_note), title: Text(tr(lang, 'برنامج فاضي', 'A blank program')), onTap: () => Navigator.pop(ctx, (blankProgram(lang), false))),
          for (final t in templates)
            ListTile(title: Text(t.title(lang)), subtitle: Text(tr(lang, '${t.days.length} أيام', '${t.days.length} days')), onTap: () => Navigator.pop(ctx, (t, false))),
        ]),
      ),
    );
    if (choice == null || !context.mounted) return;
    var picked = choice.$1;
    if (choice.$2) {
      try {
        picked = await loadLibraryProgram(ref, picked.id);
      } catch (e) {
        if (context.mounted) showError(context, ref, e);
        return;
      }
      if (!context.mounted) return;
    }
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ProgramEditor(initial: picked, onSave: (body) => ref.read(apiProvider).post('/coach/clients/$clientId/programs', body)),
    ));
    if (saved == true) {
      ref.invalidate(clientProgramsProvider(clientId));
      refreshCoachDesk(ref);
    }
  }

  Future<void> _saveToLibrary(BuildContext context, WidgetRef ref, Program p) async {
    final lang = ref.read(langProvider);
    try {
      await ref.read(apiProvider).post('/coach/clients/$clientId/programs/${p.id}/save-to-library');
      ref.invalidate(coachLibraryProvider);
      if (context.mounted) toast(context, tr(lang, 'اتحفظ في مكتبتك', 'Saved to your library'));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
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
              trailing: IconButton(
                tooltip: tr(lang, 'احفظ في مكتبتي', 'Save to my library'),
                icon: const Icon(Icons.bookmark_add_outlined),
                onPressed: () => _saveToLibrary(context, ref, p),
              ),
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
