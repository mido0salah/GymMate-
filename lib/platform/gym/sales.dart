import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'finance.dart';
import 'member_detail.dart';

// Sales and follow-up: people interested in joining, renewal calls, messages
// to groups of members, and the sales report.

final _day = DateFormat('yyyy-MM-dd');
String _iso(DateTime d) => _day.format(d);

typedef LeadQuery = ({String gymId, String status, bool due});
final leadsProvider = FutureProvider.family<Map<String, dynamic>, LeadQuery>((ref, q) async {
  return await ref.watch(apiProvider).get('/gyms/${q.gymId}/leads', query: {'status': q.status, if (q.due) 'due': true}) as Map<String, dynamic>;
});
final leadProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String leadId})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/leads/${k.leadId}') as Map<String, dynamic>;
});
final renewalsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/renewals') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final memberContactsProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String memberId})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/members/${k.memberId}/contacts') as Map<String, dynamic>;
});
final broadcastsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/broadcasts') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final audienceProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String segment})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/broadcasts/audience', query: {'segment': k.segment}) as Map<String, dynamic>;
});
final salesReportProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String month})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/sales/report', query: {'month': k.month}) as Map<String, dynamic>;
});

String sourceName(String s, String lang) => switch (s) {
      'walk_in' => tr(lang, 'جه الجيم', 'Walk-in'),
      'facebook' => 'Facebook',
      'instagram' => 'Instagram',
      'tiktok' => 'TikTok',
      'whatsapp' => tr(lang, 'واتساب', 'WhatsApp'),
      'referral' => tr(lang, 'ترشيح من عضو', 'Referral'),
      'website' => tr(lang, 'الموقع', 'Website'),
      'app' => tr(lang, 'الأبلكيشن', 'App'),
      _ => tr(lang, 'أخرى', 'Other'),
    };
const _sources = ['walk_in', 'facebook', 'instagram', 'tiktok', 'whatsapp', 'referral', 'website', 'other'];

String leadStatusName(String s, String lang) => switch (s) {
      'new' => tr(lang, 'جديد', 'New'),
      'contacted' => tr(lang, 'اتكلمنا', 'Contacted'),
      'trial' => tr(lang, 'تجربة', 'Trial'),
      'won' => tr(lang, 'اشترك', 'Joined'),
      'lost' => tr(lang, 'مش هيشترك', 'Lost'),
      _ => s,
    };

String kindName(String k, String lang) => switch (k) {
      'call' => tr(lang, 'مكالمة', 'Call'),
      'whatsapp' => tr(lang, 'واتساب', 'WhatsApp'),
      'visit' => tr(lang, 'زيارة', 'Visit'),
      'trial' => tr(lang, 'حصة تجربة', 'Trial'),
      _ => tr(lang, 'ملاحظة', 'Note'),
    };

String outcomeName(String o, String lang) => switch (o) {
      'reached' => tr(lang, 'رد', 'Reached'),
      'no_answer' => tr(lang, 'مردش', 'No answer'),
      'interested' => tr(lang, 'مهتم', 'Interested'),
      'not_interested' => tr(lang, 'مش مهتم', 'Not interested'),
      'will_join' => tr(lang, 'هيشترك', 'Will join'),
      'will_renew' => tr(lang, 'هيجدد', 'Will renew'),
      'not_renewing' => tr(lang, 'مش هيجدد', 'Not renewing'),
      _ => o,
    };

String _local(String p) => p.startsWith('+20') ? '0${p.substring(3)}' : p;

void _call(String phone) => launchUrl(Uri.parse('tel:$phone'));
void _whatsapp(String phone, [String text = '']) =>
    launchUrl(Uri.parse('https://wa.me/${phone.replaceFirst('+', '')}${text.isEmpty ? '' : '?text=${Uri.encodeComponent(text)}'}'), mode: LaunchMode.externalApplication);

Widget _phoneActions(String? phone, {String text = ''}) => phone == null
    ? const SizedBox.shrink()
    : Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.call_outlined, size: 20), onPressed: () => _call(phone)),
        IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.chat_outlined, size: 20, color: GM.good), onPressed: () => _whatsapp(phone, text)),
      ]);

/// Log a call / WhatsApp / visit, its outcome, and when to follow up. Returns true when saved.
Future<bool> logContact(BuildContext context, WidgetRef ref, {required String path, required bool member}) async {
  final lang = ref.read(langProvider);
  final note = TextEditingController();
  var kind = 'call';
  String? outcome;
  DateTime? next;
  final outcomes = member ? ['reached', 'no_answer', 'will_renew', 'not_renewing'] : ['reached', 'no_answer', 'interested', 'will_join', 'not_interested'];
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(lang, 'سجّل متابعة', 'Log a follow-up'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final k in ['call', 'whatsapp', 'visit', if (!member) 'trial', 'note']) ChoiceChip(label: Text(kindName(k, lang)), selected: kind == k, onSelected: (_) => set(() => kind = k)),
          ]),
          if (kind != 'note') ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final o in outcomes) ChoiceChip(label: Text(outcomeName(o, lang)), selected: outcome == o, onSelected: (s) => set(() => outcome = s ? o : null)),
            ]),
          ],
          const SizedBox(height: 10),
          TextField(controller: note, maxLines: 2, decoration: InputDecoration(labelText: tr(lang, 'ملاحظة', 'Note'), border: const OutlineInputBorder())),
          const SizedBox(height: 6),
          Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(tr(lang, 'نكلمه تاني:', 'Follow up:')),
            for (final (d, label) in [(1, tr(lang, 'بكرة', 'Tomorrow')), (3, tr(lang, 'بعد ٣ أيام', 'In 3 days')), (7, tr(lang, 'بعد أسبوع', 'In a week'))])
              ChoiceChip(
                label: Text(label),
                selected: next != null && _iso(next!) == _iso(DateTime.now().add(Duration(days: d))),
                onSelected: (_) => set(() => next = DateTime.now().add(Duration(days: d))),
              ),
            ActionChip(
              avatar: const Icon(Icons.event_outlined, size: 16),
              label: Text(next == null ? tr(lang, 'تاريخ', 'Date') : _iso(next!)),
              onPressed: () async {
                final now = DateTime.now();
                final d = await showDatePicker(context: ctx, firstDate: now, lastDate: now.add(const Duration(days: 365)));
                if (d != null) set(() => next = d);
              },
            ),
          ]),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ]),
      ),
    ),
  );
  final n = note.text.trim();
  note.dispose();
  if (ok != true) return false;
  try {
    await ref.read(apiProvider).post(path, {'kind': kind, 'outcome': kind == 'note' ? null : outcome, 'note': n, if (next != null) 'nextFollowUpOn': _iso(next!)});
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

// ---------------------------------------------------------------- leads
class LeadsScreen extends ConsumerStatefulWidget {
  const LeadsScreen({super.key, required this.gym, this.embedded = false});
  final GymInfo gym;
  final bool embedded;
  @override
  ConsumerState<LeadsScreen> createState() => _LeadsScreenState();
}

class _LeadsScreenState extends ConsumerState<LeadsScreen> {
  String _filter = 'due';

  LeadQuery get _q => (gymId: widget.gym.id, status: _filter == 'due' ? 'open' : _filter, due: _filter == 'due');

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final filters = {
      'due': tr(lang, 'نكلمهم النهارده', 'Call today'),
      'open': tr(lang, 'كل المفتوح', 'All open'),
      'won': tr(lang, 'اشتركوا', 'Joined'),
      'lost': tr(lang, 'مش هيشتركوا', 'Lost'),
    };
    final body = Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () async {
          final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => AddLeadScreen(gym: widget.gym)));
          ref.invalidate(leadsProvider);
          if (id != null && context.mounted) await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LeadDetail(gym: widget.gym, leadId: id)));
        },
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr(lang, 'مهتم جديد', 'New lead')),
      ),
      body: Column(children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Row(children: [
            for (final f in filters.entries)
              Padding(padding: const EdgeInsetsDirectional.only(end: 6), child: ChoiceChip(label: Text(f.value), selected: _filter == f.key, onSelected: (_) => setState(() => _filter = f.key))),
          ]),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async => ref.invalidate(leadsProvider(_q)),
            child: AsyncView(
              ref.watch(leadsProvider(_q)),
              onRetry: () => ref.invalidate(leadsProvider(_q)),
              builder: (r) {
                final items = [for (final x in r['items'] as List) x as Map];
                if (items.isEmpty) {
                  return ListView(children: [
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_filter == 'due' ? tr(lang, 'مفيش حد محتاج تكلمه النهارده 👌', 'Nobody to call today 👌') : tr(lang, 'مفيش حد هنا', 'Nobody here'),
                          style: const TextStyle(color: GM.muted)),
                    ),
                  ]);
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final l = items[i];
                    return Card(
                      child: ListTile(
                        title: Text(l['fullName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text([
                          leadStatusName(l['status'] as String, lang),
                          sourceName(l['source'] as String, lang),
                          if (l['nextFollowUpOn'] != null) tr(lang, 'متابعة ${l['nextFollowUpOn']}', 'follow up ${l['nextFollowUpOn']}'),
                          ?l['assignedToName'],
                        ].join(' · ')),
                        leading: l['due'] == true ? const Icon(Icons.notifications_active_outlined, color: GM.warn) : null,
                        trailing: _phoneActions(l['phone'] as String?, text: tr(lang, 'أهلاً ${l['fullName']}، معاك ${widget.gym.name}', 'Hi ${l['fullName']}, this is ${widget.gym.name}')),
                        onTap: () async {
                          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LeadDetail(gym: widget.gym, leadId: l['id'] as String)));
                          ref.invalidate(leadsProvider);
                        },
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ]),
    );
    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(tr(lang, 'المهتمين بالاشتراك', 'Leads'))), body: body);
  }
}

class AddLeadScreen extends ConsumerStatefulWidget {
  const AddLeadScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<AddLeadScreen> createState() => _AddLeadScreenState();
}

class _AddLeadScreenState extends ConsumerState<AddLeadScreen> {
  final _name = TextEditingController(), _phone = TextEditingController(), _notes = TextEditingController();
  String _source = 'walk_in';
  String? _planId;
  bool _trial = false, _busy = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    final phone = normalPhone(_phone.text);
    if (_name.text.trim().length < 2 || phone == 'bad') {
      toast(context, tr(lang, 'اكتب الاسم ورقم موبايل صحيح', 'Enter a name and a valid mobile'));
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/leads', {
        'fullName': _name.text.trim(),
        'phone': phone,
        'source': _source,
        'interestPlanId': _planId,
        'notes': _notes.text.trim(),
        if (_trial) 'trialOn': _iso(DateTime.now()),
      }) as Map;
      if (mounted) Navigator.of(context).pop(r['id'] as String);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final plans = ref.watch(plansProvider(widget.gym.id)).value ?? const <Plan>[];
    InputDecoration deco(String l, [String? h]) => InputDecoration(labelText: l, hintText: h, border: const OutlineInputBorder());
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'مهتم جديد', 'New lead'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _name, decoration: deco(tr(lang, 'الاسم', 'Name'))),
        const SizedBox(height: 12),
        TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: deco(tr(lang, 'الموبايل', 'Mobile'), '01xxxxxxxxx')),
        SectionTitle(tr(lang, 'عرفنا منين؟', 'How did they hear of us?')),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in _sources) ChoiceChip(label: Text(sourceName(s, lang)), selected: _source == s, onSelected: (_) => setState(() => _source = s)),
        ]),
        if (plans.isNotEmpty) ...[
          SectionTitle(tr(lang, 'مهتم بأنهي باقة؟', 'Interested in')),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final p in plans) ChoiceChip(label: Text(p.name(lang)), selected: _planId == p.id, onSelected: (s) => setState(() => _planId = s ? p.id : null)),
          ]),
        ],
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _trial, onChanged: (v) => setState(() => _trial = v), title: Text(tr(lang, 'خد حصة تجربة النهارده', 'Had a trial today'))),
        TextField(controller: _notes, maxLines: 2, decoration: deco(tr(lang, 'ملاحظات', 'Notes'))),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
      ]),
    );
  }
}

class LeadDetail extends ConsumerWidget {
  const LeadDetail({super.key, required this.gym, required this.leadId});
  final GymInfo gym;
  final String leadId;

  ({String gymId, String leadId}) get _k => (gymId: gym.id, leadId: leadId);

  Future<void> _patch(BuildContext context, WidgetRef ref, Map<String, Object?> body) async {
    try {
      await ref.read(apiProvider).patch('/gyms/${gym.id}/leads/$leadId', body);
      ref.invalidate(leadProvider(_k));
      ref.invalidate(leadsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _convert(BuildContext context, WidgetRef ref, Map l) async {
    try {
      final r = await ref.read(apiProvider).post('/gyms/${gym.id}/leads/$leadId/convert') as Map;
      ref.invalidate(leadProvider(_k));
      ref.invalidate(leadsProvider);
      ref.invalidate(gymMembersProvider);
      if (!context.mounted) return;
      final memberId = r['memberId'] as String;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SaleScreen(gym: gym, memberId: memberId, memberName: l['fullName'] as String)));
      if (context.mounted) await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: memberId)));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _lose(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final reasons = [tr(lang, 'السعر غالي', 'Too expensive'), tr(lang, 'بعيد عنه', 'Too far'), tr(lang, 'اشترك في جيم تاني', 'Joined another gym'), tr(lang, 'مش فاضي', 'No time'), tr(lang, 'مردش خالص', 'Never answered')];
    final reason = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(tr(lang, 'ليه مش هيشترك؟', 'Why not?'), style: const TextStyle(fontWeight: FontWeight.w800))),
          for (final r in reasons) ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
        ]),
      ),
    );
    if (reason != null && context.mounted) await _patch(context, ref, {'status': 'lost', 'lostReason': reason});
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final dt = DateFormat.MMMd(lang).add_Hm();
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'مهتم بالاشتراك', 'Lead'))),
      body: AsyncView(
        ref.watch(leadProvider(_k)),
        onRetry: () => ref.invalidate(leadProvider(_k)),
        builder: (l) {
          final status = l['status'] as String;
          final open = ['new', 'contacted', 'trial'].contains(status);
          final contacts = [for (final c in l['contacts'] as List) c as Map];
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              Expanded(child: Text(l['fullName'] as String, style: Theme.of(context).textTheme.headlineSmall)),
              _phoneActions(l['phone'] as String?, text: tr(lang, 'أهلاً ${l['fullName']}، معاك ${gym.name}', 'Hi ${l['fullName']}, this is ${gym.name}')),
            ]),
            if (l['phone'] != null) Text(_local(l['phone'] as String), textDirection: TextDirection.ltr),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              Pill(leadStatusName(status, lang), fg: status == 'won' ? GM.good : status == 'lost' ? GM.warn : GM.text, bg: status == 'won' ? GM.goodBg : status == 'lost' ? GM.warnBg : GM.surfaceHigh),
              Pill(sourceName(l['source'] as String, lang)),
              if (l['interestPlanNameAr'] != null) Pill((lang == 'ar' ? l['interestPlanNameAr'] : l['interestPlanNameEn']) as String),
              if (l['trialOn'] != null) Pill(tr(lang, 'تجربة ${l['trialOn']}', 'Trial ${l['trialOn']}')),
            ]),
            if (l['nextFollowUpOn'] != null) ...[
              const SizedBox(height: 8),
              Text(tr(lang, 'المتابعة الجاية: ${l['nextFollowUpOn']}', 'Next follow-up: ${l['nextFollowUpOn']}'), style: TextStyle(color: l['due'] == true ? GM.warn : GM.muted, fontWeight: FontWeight.w700)),
            ],
            if (l['lostReason'] != null) Text(tr(lang, 'السبب: ${l['lostReason']}', 'Reason: ${l['lostReason']}'), style: const TextStyle(color: GM.muted)),
            if ((l['notes'] as String).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(l['notes'] as String)),
            const SizedBox(height: 16),
            if (open) ...[
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                onPressed: () => _convert(context, ref, l),
                icon: const Icon(Icons.how_to_reg_outlined),
                label: Text(tr(lang, 'اشترك: اعمله عضو وبيع باقة', 'Joined: make member and sell a plan')),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      if (await logContact(context, ref, path: '/gyms/${gym.id}/leads/$leadId/contacts', member: false)) {
                        ref.invalidate(leadProvider(_k));
                        ref.invalidate(leadsProvider);
                      }
                    },
                    icon: const Icon(Icons.edit_note),
                    label: Text(tr(lang, 'سجّل متابعة', 'Log follow-up')),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: () => _lose(context, ref), child: Text(tr(lang, 'مش هيشترك', 'Mark lost'))),
              ]),
            ] else if (status == 'lost')
              OutlinedButton(onPressed: () => _patch(context, ref, {'status': 'contacted', 'nextFollowUpOn': _iso(DateTime.now())}), child: Text(tr(lang, 'افتحه تاني', 'Reopen')))
            else if (l['memberId'] != null)
              OutlinedButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: l['memberId'] as String))),
                child: Text(tr(lang, 'صفحة العضو', 'Member page')),
              ),
            Heading(tr(lang, 'سجل المتابعة', 'Follow-up history')),
            if (contacts.isEmpty) Text(tr(lang, 'لسه محدش كلمه', 'No contact yet'), style: const TextStyle(color: GM.muted)),
            for (final c in contacts) _contactTile(c, lang, dt),
          ]);
        },
      ),
    );
  }
}

Widget _contactTile(Map c, String lang, DateFormat dt) => ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(switch (c['kind']) { 'call' => Icons.call_outlined, 'whatsapp' => Icons.chat_outlined, 'visit' => Icons.storefront_outlined, 'trial' => Icons.fitness_center, _ => Icons.notes }, size: 20),
      title: Text([kindName(c['kind'] as String, lang), if (c['outcome'] != null) outcomeName(c['outcome'] as String, lang)].join(' · ')),
      subtitle: Text([dt.format(DateTime.parse(c['createdAt'] as String).toLocal()), ?c['createdByName'], if ((c['note'] as String).isNotEmpty) c['note']].join(' · ')),
    );

/// The member's follow-up history, with a button to log a new one (on the member page).
class MemberFollowUps extends ConsumerWidget {
  const MemberFollowUps({super.key, required this.gym, required this.memberId});
  final GymInfo gym;
  final String memberId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final k = (gymId: gym.id, memberId: memberId);
    final dt = DateFormat.MMMd(lang).add_Hm();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(
        tr(lang, 'المتابعة', 'Follow-up'),
        trailing: TextButton.icon(
          icon: const Icon(Icons.edit_note, size: 18),
          label: Text(tr(lang, 'سجّل', 'Log')),
          onPressed: () async {
            if (await logContact(context, ref, path: '/gyms/${gym.id}/members/$memberId/contacts', member: true)) {
              ref.invalidate(memberContactsProvider(k));
              ref.invalidate(renewalsProvider(gym.id));
            }
          },
        ),
      ),
      AsyncView(
        ref.watch(memberContactsProvider(k)),
        onRetry: () => ref.invalidate(memberContactsProvider(k)),
        builder: (r) {
          final items = [for (final c in r['items'] as List) c as Map];
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (r['followUpOn'] != null) Text(tr(lang, 'نكلمه يوم ${r['followUpOn']}', 'Call again on ${r['followUpOn']}'), style: const TextStyle(color: GM.warn, fontWeight: FontWeight.w700)),
            if (items.isEmpty) Text(tr(lang, 'مفيش متابعات', 'No follow-ups yet'), style: const TextStyle(color: GM.muted)),
            for (final c in items.take(5)) _contactTile(c, lang, dt),
          ]);
        },
      ),
    ]);
  }
}

// ------------------------------------------------------------- renewals
class RenewalsScreen extends ConsumerWidget {
  const RenewalsScreen({super.key, required this.gym, this.embedded = false});
  final GymInfo gym;
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final body = RefreshIndicator(
      onRefresh: () async => ref.invalidate(renewalsProvider(gym.id)),
      child: AsyncView(
        ref.watch(renewalsProvider(gym.id)),
        onRetry: () => ref.invalidate(renewalsProvider(gym.id)),
        builder: (items) => ListView(padding: const EdgeInsets.all(12), children: [
          if (items.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'مفيش تجديدات محتاجة متابعة 👌', 'No renewals to chase 👌'), style: const TextStyle(color: GM.muted))),
          for (final r in items)
            Card(
              child: ListTile(
                leading: r['due'] == true ? const Icon(Icons.notifications_active_outlined, color: GM.warn) : const Icon(Icons.schedule, color: GM.faint),
                title: Text(r['fullName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text([
                  (lang == 'ar' ? r['planNameAr'] : r['planNameEn']) as String,
                  r['kind'] == 'ending'
                      ? tr(lang, 'بيخلص بعد ${r['daysLeft']} يوم', 'ends in ${r['daysLeft']}d')
                      : tr(lang, 'خلص من ${-(r['daysLeft'] as int)} يوم', 'ended ${-(r['daysLeft'] as int)}d ago'),
                  if (r['lastOutcome'] != null) outcomeName(r['lastOutcome'] as String, lang),
                  if (r['followUpOn'] != null) tr(lang, 'متابعة ${r['followUpOn']}', 'follow up ${r['followUpOn']}'),
                ].join(' · ')),
                trailing: _phoneActions(
                  r['phone'] as String?,
                  text: r['kind'] == 'ending'
                      ? tr(lang, 'أهلاً ${r['fullName']}، اشتراكك في ${gym.name} بيخلص يوم ${r['endsOn']}. تحب نجددهولك؟', 'Hi ${r['fullName']}, your ${gym.name} membership ends on ${r['endsOn']}. Shall we renew it?')
                      : tr(lang, 'أهلاً ${r['fullName']}، وحشتنا في ${gym.name}! تحب نرجّع اشتراكك؟', 'Hi ${r['fullName']}, we miss you at ${gym.name}! Want to come back?'),
                ),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: r['memberId'] as String)));
                  ref.invalidate(renewalsProvider(gym.id));
                },
              ),
            ),
        ]),
      ),
    );
    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(tr(lang, 'متابعة التجديدات', 'Renewals'))), body: body);
  }
}

// ----------------------------------------------------------- broadcasts
String segmentName(String s, String lang) => switch (s) {
      'all' => tr(lang, 'كل الأعضاء', 'All members'),
      'active' => tr(lang, 'الساريين', 'Active'),
      'expiring' => tr(lang, 'بيخلصوا الأسبوع ده', 'Ending this week'),
      'expired' => tr(lang, 'خلصوا ومجددوش', 'Lapsed'),
      'frozen' => tr(lang, 'متجمّدين', 'Frozen'),
      'owing' => tr(lang, 'عليهم فلوس', 'Owing'),
      'no_visit_14' => tr(lang, 'غايبين أسبوعين', 'Away 2+ weeks'),
      _ => s,
    };

class BroadcastScreen extends ConsumerStatefulWidget {
  const BroadcastScreen({super.key, required this.gym, this.embedded = false});
  final GymInfo gym;
  final bool embedded;
  @override
  ConsumerState<BroadcastScreen> createState() => _BroadcastScreenState();
}

class _BroadcastScreenState extends ConsumerState<BroadcastScreen> {
  String _segment = 'active';
  final _title = TextEditingController(), _body = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  List<(String, String, String)> _templates(String lang) => [
        (tr(lang, 'إجازة', 'Closed'), tr(lang, 'الجيم قافل', 'Gym closed'), tr(lang, 'الجيم هيكون قافل يوم ... للصيانة. نشوفكم بعدها 💪', 'The gym is closed on ... for maintenance. See you after 💪')),
        (tr(lang, 'عرض', 'Offer'), tr(lang, 'عرض جديد', 'New offer'), tr(lang, 'عرض لفترة محدودة: خصم ...% على الاشتراك. كلمنا أو عدّي على الريسيبشن.', 'Limited offer: ...% off. Ask at the front desk.')),
        (tr(lang, 'وحشتنا', 'Miss you'), tr(lang, 'وحشتنا!', 'We miss you!'), tr(lang, 'بقالنا كتير مشفناكش. ارجع وكمّل تمرينك، وإحنا معاك.', "It's been a while. Come back and keep going; we're here for you.")),
        (tr(lang, 'مواعيد', 'Hours'), tr(lang, 'مواعيد جديدة', 'New hours'), tr(lang, 'مواعيد الجيم الجديدة من ... لحد ...', 'New opening hours: ... to ...')),
      ];

  Future<void> _send(Map audience) async {
    final lang = ref.read(langProvider);
    if (_title.text.trim().length < 2 || _body.text.trim().length < 2) {
      toast(context, tr(lang, 'اكتب عنوان ورسالة', 'Write a title and a message'));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(tr(lang, 'هتتبعت لـ ${audience['reachable']} عضو في الأبلكيشن. متأكد؟', 'This goes to ${audience['reachable']} members in the app. Send?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'رجوع', 'Back'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'ابعت', 'Send'))),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/broadcasts', {'segment': _segment, 'title': _title.text.trim(), 'body': _body.text.trim()}) as Map;
      ref.invalidate(broadcastsProvider(widget.gym.id));
      _title.clear();
      _body.clear();
      if (mounted) toast(context, tr(lang, 'اتبعتت لـ ${r['delivered']} عضو ✔', 'Sent to ${r['delivered']} members ✔'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final aud = ref.watch(audienceProvider((gymId: widget.gym.id, segment: _segment)));
    final dt = DateFormat.MMMd(lang).add_Hm();
    final body = ListView(padding: const EdgeInsets.all(16), children: [
      Text(tr(lang, 'تبعت لمين؟', 'Send to'), style: const TextStyle(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final s in ['active', 'expiring', 'expired', 'no_visit_14', 'owing', 'frozen', 'all'])
          ChoiceChip(label: Text(segmentName(s, lang)), selected: _segment == s, onSelected: (_) => setState(() => _segment = s)),
      ]),
      const SizedBox(height: 8),
      AsyncView(
        aud,
        onRetry: () => ref.invalidate(audienceProvider((gymId: widget.gym.id, segment: _segment))),
        builder: (a) => Text(
          tr(lang, '${a['members']} عضو، منهم ${a['reachable']} على الأبلكيشن هيوصلهم إشعار', '${a['members']} members; ${a['reachable']} on the app get a notification'),
          style: const TextStyle(color: GM.muted),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final (label, title, text) in _templates(lang))
          ActionChip(
            label: Text(label),
            onPressed: () => setState(() {
              _title.text = title;
              _body.text = text;
            }),
          ),
      ]),
      const SizedBox(height: 8),
      TextField(controller: _title, maxLength: 80, decoration: InputDecoration(labelText: tr(lang, 'العنوان', 'Title'), border: const OutlineInputBorder())),
      TextField(controller: _body, maxLength: 600, maxLines: 4, decoration: InputDecoration(labelText: tr(lang, 'الرسالة', 'Message'), border: const OutlineInputBorder())),
      FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
        onPressed: _busy || aud.value == null ? null : () => _send(aud.value!),
        icon: const Icon(Icons.send),
        label: Text(tr(lang, 'ابعت في الأبلكيشن', 'Send in the app')),
      ),
      if ((aud.value?['phones'] as List? ?? const []).isNotEmpty) ...[
        Heading(tr(lang, 'مش على الأبلكيشن: ابعتلهم واتساب', 'Not on the app: WhatsApp them')),
        for (final p in (aud.value!['phones'] as List).take(100))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text((p as Map)['fullName'] as String),
            subtitle: Text(_local(p['phone'] as String), textDirection: TextDirection.ltr),
            trailing: IconButton(
              icon: const Icon(Icons.chat_outlined, color: GM.good),
              onPressed: () => _whatsapp(p['phone'] as String, [_title.text.trim(), _body.text.trim()].where((s) => s.isNotEmpty).join('\n')),
            ),
          ),
      ],
      Heading(tr(lang, 'رسايل اتبعتت', 'Sent messages')),
      AsyncView(
        ref.watch(broadcastsProvider(widget.gym.id)),
        onRetry: () => ref.invalidate(broadcastsProvider(widget.gym.id)),
        builder: (items) => Column(children: [
          if (items.isEmpty) Text(tr(lang, 'لسه مفيش', 'None yet'), style: const TextStyle(color: GM.muted)),
          for (final b in items)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(b['title'] as String),
              subtitle: Text('${segmentName(b['segment'] as String, lang)} · ${tr(lang, 'وصلت لـ ${b['delivered']}', 'reached ${b['delivered']}')} · ${dt.format(DateTime.parse(b['createdAt'] as String).toLocal())}'),
            ),
        ]),
      ),
    ]);
    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(tr(lang, 'رسالة للأعضاء', 'Message members'))), body: body);
  }
}

// --------------------------------------------------------------- report
class _SalesReport extends ConsumerStatefulWidget {
  const _SalesReport({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_SalesReport> createState() => _SalesReportState();
}

class _SalesReportState extends ConsumerState<_SalesReport> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final m = DateFormat('yyyy-MM').format(_month);
    final k = (gymId: widget.gym.id, month: m);
    final isNow = m == DateFormat('yyyy-MM').format(DateTime.now());
    String pct(num? v) => v == null ? '—' : '${(v * 100).round()}%';
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(salesReportProvider(k)),
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          IconButton(onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1)), icon: const Icon(Icons.chevron_left)),
          Expanded(child: Text(DateFormat.yMMMM(lang).format(_month), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          IconButton(onPressed: isNow ? null : () => setState(() => _month = DateTime(_month.year, _month.month + 1)), icon: const Icon(Icons.chevron_right)),
        ]),
        AsyncView(
          ref.watch(salesReportProvider(k)),
          onRetry: () => ref.invalidate(salesReportProvider(k)),
          builder: (r) {
            final renew = r['renewals'] as Map;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                StatTile(tr(lang, 'مهتمين جداد', 'New leads'), '${r['leads']}'),
                StatTile(tr(lang, 'اشتركوا', 'Joined'), '${r['won']}'),
                StatTile(tr(lang, 'نسبة التحويل', 'Conversion'), pct(r['conversionRate'] as num?)),
              ]),
              Row(children: [
                StatTile(tr(lang, 'نسبة التجديد', 'Renewal rate'), pct(renew['rate'] as num?)),
                StatTile(tr(lang, 'أيام لحد الاشتراك', 'Days to join'), r['avgDaysToJoin'] == null ? '—' : '${r['avgDaysToJoin']}'),
              ]),
              if ((r['bySource'] as List).isNotEmpty) ...[
                Heading(tr(lang, 'حسب المصدر', 'By source')),
                for (final s in r['bySource'] as List)
                  ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(sourceName((s as Map)['source'] as String, lang)), trailing: Text(tr(lang, '${s['won']} من ${s['leads']}', '${s['won']} of ${s['leads']}'))),
              ],
              if ((r['byStaff'] as List).isNotEmpty) ...[
                Heading(tr(lang, 'الفريق', 'Team')),
                for (final s in r['byStaff'] as List)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(((s as Map)['name'] as String?) ?? tr(lang, 'من غير مسؤول', 'Unassigned')),
                    trailing: Text(tr(lang, '${s['won']} اشتراك · ${s['contacts']} متابعة', '${s['won']} joined · ${s['contacts']} follow-ups')),
                  ),
              ],
              if ((r['lostReasons'] as List).isNotEmpty) ...[
                Heading(tr(lang, 'ليه ناس مشتركتش', 'Why people said no')),
                for (final s in r['lostReasons'] as List)
                  ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text((s as Map)['reason'] as String), trailing: Text('${s['count']}')),
              ],
            ]);
          },
        ),
      ]),
    );
  }
}

/// The owner's sales screen: leads, renewals, messages and the report.
class SalesScreen extends ConsumerWidget {
  const SalesScreen({super.key, required this.gym});
  final GymInfo gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'المبيعات والمتابعة', 'Sales and follow-up')),
          bottom: TabBar(isScrollable: true, tabs: [
            Tab(text: tr(lang, 'المهتمين', 'Leads')),
            Tab(text: tr(lang, 'التجديدات', 'Renewals')),
            Tab(text: tr(lang, 'رسالة للأعضاء', 'Message')),
            Tab(text: tr(lang, 'التقرير', 'Report')),
          ]),
        ),
        body: TabBarView(children: [
          LeadsScreen(gym: gym, embedded: true),
          RenewalsScreen(gym: gym, embedded: true),
          BroadcastScreen(gym: gym, embedded: true),
          _SalesReport(gym: gym),
        ]),
      ),
    );
  }
}
