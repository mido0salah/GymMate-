import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'classes.dart';
import 'finance.dart';
import 'gym_dashboard.dart';
import 'my_gym_screen.dart';
import 'sales.dart';

/// One member at the desk: membership actions, history, visits and payments.
class MemberDetail extends ConsumerWidget {
  const MemberDetail({super.key, required this.gym, required this.memberId});
  final GymInfo gym;
  final String memberId;

  ({String gymId, String memberId}) get _key => (gymId: gym.id, memberId: memberId);

  static int _age(String birth) {
    final b = DateTime.parse(birth), now = DateTime.now();
    return now.year - b.year - ((now.month < b.month || (now.month == b.month && now.day < b.day)) ? 1 : 0);
  }

  Future<void> _run(BuildContext context, WidgetRef ref, Future<void> Function() f) async {
    try {
      await f();
      ref.invalidate(gymMemberProvider(_key));
      ref.invalidate(gymMembersProvider);
      ref.invalidate(gymReportProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<String?> _ask(BuildContext context, String lang, String title, {String? hint, TextInputType? type, String initial = ''}) async {
    final ctl = TextEditingController(text: initial);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, autofocus: true, keyboardType: type, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'تأكيد', 'Confirm'))),
        ],
      ),
    );
    ctl.dispose();
    return v;
  }

  Future<void> _sell(BuildContext context, WidgetRef ref, GymMember m) async {
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => SaleScreen(gym: gym, memberId: memberId, memberName: m.fullName)));
    if (done == true) {
      ref.invalidate(gymMemberProvider(_key));
      ref.invalidate(gymMembersProvider);
      ref.invalidate(gymReportProvider(gym.id));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final api = ref.read(apiProvider);
    final base = '/gyms/${gym.id}/memberships';
    final dt = DateFormat.yMMMd(lang).add_Hm();
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'العضو', 'Member'))),
      body: AsyncView(
        ref.watch(gymMemberProvider(_key)),
        onRetry: () => ref.invalidate(gymMemberProvider(_key)),
        builder: (m) {
          final cur = m.current;
          final theme = Theme.of(context);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              MemberPhoto(gym: gym, memberId: memberId, name: m.fullName, url: m.photoUrl, onChanged: () => ref.invalidate(gymMemberProvider(_key))),
              const SizedBox(width: 12),
              Expanded(child: Text(m.fullName, style: theme.textTheme.headlineSmall)),
              IconButton(
                tooltip: tr(lang, 'تعديل البيانات', 'Edit details'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => EditMemberScreen(gym: gym, member: m)));
                  if (ok == true) {
                    ref.invalidate(gymMemberProvider(_key));
                    ref.invalidate(gymMembersProvider);
                  }
                },
              ),
            ]),
            if (m.phone != null) Text(m.phone!, textDirection: TextDirection.ltr),
            Wrap(spacing: 6, runSpacing: 4, children: [
              if (m.gender != null) Chip(label: Text(m.gender == 'male' ? tr(lang, 'ذكر', 'Male') : tr(lang, 'أنثى', 'Female'))),
              if (m.birthDate != null) Chip(avatar: const Icon(Icons.cake_outlined, size: 16), label: Text(tr(lang, '${_age(m.birthDate!)} سنة', '${_age(m.birthDate!)} yrs'))),
              if (m.nationalId != null) Chip(avatar: const Icon(Icons.badge_outlined, size: 16), label: Text(m.nationalId!)),
              if (m.emergencyPhone != null)
                ActionChip(
                  avatar: const Icon(Icons.emergency_outlined, size: 16),
                  label: Text(m.emergencyPhone!, textDirection: TextDirection.ltr),
                  onPressed: () => launchUrl(Uri.parse('tel:${m.emergencyPhone}')),
                ),
            ]),
            if ((m.notes ?? '').isNotEmpty) Text(m.notes!, style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.vpn_key_outlined),
                title: Text(m.joinCode, style: theme.textTheme.titleLarge?.copyWith(letterSpacing: 3)),
                subtitle: Text(m.linked
                    ? tr(lang, 'مربوط بالأبلكيشن ✔', 'Linked to the app ✔')
                    : tr(lang, 'العضو يكتب الكود ده في الأبلكيشن عشان يربط اشتراكه', 'The member types this code in the app to link their membership')),
                trailing: IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: m.joinCode));
                    toast(context, tr(lang, 'اتنسخ', 'Copied'));
                  },
                ),
              ),
            ),
            SectionTitle(tr(lang, 'الاشتراك', 'Membership')),
            if (cur == null)
              Text(tr(lang, 'مفيش اشتراك', 'No membership'))
            else
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(cur.planName(lang), style: theme.textTheme.titleMedium)),
                      Chip(label: Text(membershipStatusName(cur.status, lang)), backgroundColor: membershipStatusColor(cur.status, theme.colorScheme).withValues(alpha: 0.2)),
                    ]),
                    Text('${cur.startsOn} → ${cur.endsOn}'),
                    if (cur.status == 'active') Text(tr(lang, 'فاضل ${cur.daysLeft} يوم', '${cur.daysLeft} days left')),
                    if (cur.visitLimit != null) Text(tr(lang, 'زيارات ${cur.visitsUsed}/${cur.visitLimit}', 'Visits ${cur.visitsUsed}/${cur.visitLimit}')),
                    if (cur.discount > 0) Text(tr(lang, 'خصم ${money(cur.discount, gym.currency)} من ${money(cur.listPrice, gym.currency)}', 'Discount ${money(cur.discount, gym.currency)} off ${money(cur.listPrice, gym.currency)}')),
                    if (cur.due > 0)
                      Text(
                        cur.balanceDueOn == null
                            ? tr(lang, 'باقي عليه ${money(cur.due, gym.currency)}', 'Still owes ${money(cur.due, gym.currency)}')
                            : tr(lang, 'باقي عليه ${money(cur.due, gym.currency)} مستحق ${cur.balanceDueOn}', 'Owes ${money(cur.due, gym.currency)}, due ${cur.balanceDueOn}'),
                        style: TextStyle(color: theme.colorScheme.error, fontWeight: FontWeight.w700),
                      ),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      if (cur.due > 0 && !['cancelled', 'expired'].contains(cur.status))
                        FilledButton.tonal(
                          onPressed: () async {
                            if (await recordPayment(context, ref, gym, cur)) {
                              ref.invalidate(gymMemberProvider(_key));
                              ref.invalidate(gymMembersProvider);
                              ref.invalidate(gymReportProvider(gym.id));
                            }
                          },
                          child: Text(tr(lang, 'تسجيل دفع', 'Record payment')),
                        ),
                      if (cur.status == 'active' && cur.freezeDaysLeft > 0)
                        OutlinedButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'تجميد كام يوم؟ (متاح ${cur.freezeDaysLeft})', 'Freeze for how many days? (${cur.freezeDaysLeft} left)'), type: TextInputType.number);
                            if (v != null && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/freeze', {'days': int.tryParse(v) ?? 0}));
                          },
                          child: Text(tr(lang, 'تجميد', 'Freeze')),
                        ),
                      if (cur.status == 'frozen')
                        OutlinedButton(onPressed: () => _run(context, ref, () => api.post('$base/${cur.id}/unfreeze')), child: Text(tr(lang, 'فك التجميد', 'Unfreeze'))),
                      if (cur.status == 'suspended')
                        OutlinedButton(onPressed: () => _run(context, ref, () => api.post('$base/${cur.id}/reactivate', {'reason': ''})), child: Text(tr(lang, 'إعادة تفعيل', 'Reactivate'))),
                      if (['active', 'frozen'].contains(cur.status))
                        OutlinedButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'سبب الإيقاف', 'Reason for suspending'));
                            if (v != null && v.length >= 3 && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/suspend', {'reason': v}));
                          },
                          child: Text(tr(lang, 'إيقاف', 'Suspend')),
                        ),
                      if (['pending', 'active', 'frozen', 'suspended'].contains(cur.status))
                        TextButton(
                          onPressed: () async {
                            final v = await _ask(context, lang, tr(lang, 'سبب الإلغاء', 'Reason for cancelling'));
                            if (v != null && v.length >= 3 && context.mounted) await _run(context, ref, () => api.post('$base/${cur.id}/cancel', {'reason': v}));
                          },
                          child: Text(tr(lang, 'إلغاء الاشتراك', 'Cancel membership')),
                        ),
                    ]),
                  ]),
                ),
              ),
            const SizedBox(height: 8),
            FilledButton.icon(onPressed: () => _sell(context, ref, m), icon: const Icon(Icons.autorenew), label: Text(cur == null ? tr(lang, 'بيع باقة', 'Sell a plan') : tr(lang, 'تجديد', 'Renew'))),
            if (m.memberships.length > 1) ...[
              SectionTitle(tr(lang, 'الاشتراكات السابقة', 'History')),
              for (final x in m.memberships.where((x) => x.id != cur?.id))
                ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(x.planName(lang)), subtitle: Text('${x.startsOn} → ${x.endsOn}'), trailing: Text(membershipStatusName(x.status, lang))),
            ],
            MemberPtSection(gym: gym, memberId: memberId, memberName: m.fullName),
            MemberFollowUps(gym: gym, memberId: memberId),
            SectionTitle(tr(lang, 'آخر زيارات', 'Recent visits')),
            if (m.checkIns.isEmpty) Text(tr(lang, 'مفيش زيارات', 'No visits')),
            for (final c in m.checkIns.take(10))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(c['result'] == 'ok' ? Icons.check_circle_outline : Icons.block, size: 18),
                title: Text(dt.format(DateTime.parse(c['at'] as String).toLocal())),
                trailing: Text(checkInResultText(c['result'] as String, lang), style: theme.textTheme.bodySmall),
              ),
            if (m.payments != null) ...[
              SectionTitle(tr(lang, 'المدفوعات', 'Payments')),
              for (final p in m.payments!)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(money(p['amount'] as num, gym.currency)),
                  subtitle: Text('${p['receiptNo'] != null ? '#${p['receiptNo']} · ' : ''}${methodName(p['method'] as String, lang)} · ${dt.format(DateTime.parse(p['at'] as String).toLocal())}'),
                  trailing: IconButton(
                    tooltip: tr(lang, 'الإيصال', 'Receipt'),
                    icon: const Icon(Icons.receipt_long_outlined),
                    onPressed: () => shareReceipt(context, ref, gym, p['id'] as String),
                  ),
                ),
            ],
          ]);
        },
      ),
    );
  }
}

/// The member's photo at the top of their page; tap to take, change or remove it.
class MemberPhoto extends ConsumerStatefulWidget {
  const MemberPhoto({super.key, required this.gym, required this.memberId, required this.name, required this.url, required this.onChanged});
  final GymInfo gym;
  final String memberId, name;
  final String? url;
  final VoidCallback onChanged;

  @override
  ConsumerState<MemberPhoto> createState() => _MemberPhotoState();
}

class _MemberPhotoState extends ConsumerState<MemberPhoto> {
  bool _busy = false;

  String get _base => '/gyms/${widget.gym.id}/members/${widget.memberId}/photo';

  Future<void> _upload(ImageSource source) async {
    final lang = ref.read(langProvider);
    final f = await ImagePicker().pickImage(source: source, maxWidth: 900, imageQuality: 80, preferredCameraDevice: CameraDevice.front);
    if (f == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await f.readAsBytes();
      final ext = f.name.split('.').last.toLowerCase();
      final type = ext == 'png' ? 'image/png' : ext == 'webp' ? 'image/webp' : 'image/jpeg';
      final api = ref.read(apiProvider);
      final start = await api.post(_base, {'contentType': type, 'bytes': bytes.length}) as Map<String, dynamic>;
      await api.uploadTo(start['uploadUrl'] as String, bytes, type);
      await api.post('$_base/complete', {'path': start['path']});
      widget.onChanged();
      if (mounted) toast(context, tr(lang, 'الصورة اتحفظت', 'Photo saved'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).delete(_base);
      widget.onChanged();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _menu() async {
    final lang = ref.read(langProvider);
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.photo_camera_outlined), title: Text(tr(lang, 'صوّره دلوقتي', 'Take a photo')), onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(leading: const Icon(Icons.photo_library_outlined), title: Text(tr(lang, 'من المعرض', 'From gallery')), onTap: () => Navigator.pop(ctx, 'gallery')),
          if (widget.url != null)
            ListTile(leading: const Icon(Icons.delete_outline), title: Text(tr(lang, 'شيل الصورة', 'Remove photo')), onTap: () => Navigator.pop(ctx, 'remove')),
        ]),
      ),
    );
    if (pick == 'camera') await _upload(ImageSource.camera);
    if (pick == 'gallery') await _upload(ImageSource.gallery);
    if (pick == 'remove') await _remove();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final initial = widget.name.characters.firstOrNull ?? '?';
    return Tooltip(
      message: tr(lang, 'صورة العضو', 'Member photo'),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _busy ? null : _menu,
        child: Stack(alignment: Alignment.bottomRight, children: [
          CircleAvatar(
            radius: 32,
            backgroundColor: GM.surfaceHigh,
            foregroundImage: widget.url != null ? NetworkImage(widget.url!) : null,
            child: _busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : Text(initial, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
          ),
          const CircleAvatar(radius: 11, child: Icon(Icons.photo_camera, size: 13)),
        ]),
      ),
    );
  }
}
