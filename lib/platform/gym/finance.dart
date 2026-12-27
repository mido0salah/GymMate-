import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'gym_dashboard.dart';

// Money and the front desk: selling with offers and installments, receipts,
// balances, expenses, cash closes, monthly profit, and Excel in and out.

final _day = DateFormat('yyyy-MM-dd');
String _iso(DateTime d) => _day.format(d);

final offersProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/offers') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final balancesProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/balances') as Map<String, dynamic>;
});

final financeSummaryProvider = FutureProvider.family<Map<String, dynamic>, ({String gymId, String month})>((ref, k) async {
  return await ref.watch(apiProvider).get('/gyms/${k.gymId}/finance/summary', query: {'month': k.month}) as Map<String, dynamic>;
});

final expensesProvider = FutureProvider.family<List<Map<String, dynamic>>, ({String gymId, String month})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/gyms/${k.gymId}/expenses', query: {'month': k.month, 'limit': 100}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final cashPreviewProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/cash-close/preview') as Map<String, dynamic>;
});

final cashClosesProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/cash-closes', query: {'limit': 30}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

String methodName(String m, String lang) => switch (m) {
      'cash' => tr(lang, 'كاش', 'Cash'),
      'card' => tr(lang, 'فيزا', 'Card'),
      'wallet' => tr(lang, 'محفظة', 'Wallet'),
      'bank_transfer' => tr(lang, 'تحويل', 'Transfer'),
      'online' => tr(lang, 'أونلاين', 'Online'),
      _ => m,
    };

String categoryName(String c, String lang) => switch (c) {
      'rent' => tr(lang, 'إيجار', 'Rent'),
      'salaries' => tr(lang, 'مرتبات', 'Salaries'),
      'utilities' => tr(lang, 'كهربا ومية ونت', 'Utilities'),
      'maintenance' => tr(lang, 'صيانة', 'Maintenance'),
      'equipment' => tr(lang, 'أجهزة', 'Equipment'),
      'marketing' => tr(lang, 'دعاية', 'Marketing'),
      'supplies' => tr(lang, 'مستلزمات', 'Supplies'),
      _ => tr(lang, 'أخرى', 'Other'),
    };

double? _num(String s) => double.tryParse(s.trim().replaceAll(',', '.').replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}'));

Widget _methodPicker(String lang, String value, ValueChanged<String> onChanged, {bool transfer = false}) => SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment(value: 'cash', label: Text(methodName('cash', lang))),
        ButtonSegment(value: 'card', label: Text(methodName('card', lang))),
        ButtonSegment(value: 'wallet', label: Text(methodName('wallet', lang))),
        if (transfer) ButtonSegment(value: 'bank_transfer', label: Text(methodName('bank_transfer', lang))),
      ],
      selected: {value},
      onSelectionChanged: (s) => onChanged(s.first),
    );

// ------------------------------------------------------------- receipts
/// Shows the receipt's link with WhatsApp, open and copy.
Future<void> shareReceipt(BuildContext context, WidgetRef ref, GymInfo gym, String paymentId) async {
  final lang = ref.read(langProvider);
  Map r;
  try {
    r = await ref.read(apiProvider).get('/gyms/${gym.id}/payments/$paymentId/receipt') as Map;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return;
  }
  if (!context.mounted) return;
  final url = r['url'] as String;
  final message = r['message'] as String;
  final wa = (r['whatsappUrl'] as String?) ?? 'https://wa.me/?text=${Uri.encodeComponent(message)}';
  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text(tr(lang, 'إيصال رقم ${r['receiptNo']}', 'Receipt no. ${r['receiptNo']}'), style: const TextStyle(fontWeight: FontWeight.w800))),
        ListTile(
          leading: const Icon(Icons.chat_outlined, color: GM.good),
          title: Text(tr(lang, 'ابعته واتساب', 'Send on WhatsApp')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse(wa), mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: Text(tr(lang, 'افتح الإيصال (تقدر تطبعه)', 'Open receipt (printable)')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          leading: const Icon(Icons.copy),
          title: Text(tr(lang, 'انسخ الرابط', 'Copy link')),
          onTap: () {
            Clipboard.setData(ClipboardData(text: url));
            Navigator.pop(ctx);
          },
        ),
      ]),
    ),
  );
}

// ----------------------------------------------------------------- sale
/// Sell or renew a plan: offer or discount, what's paid now, and a due date for the rest.
class SaleScreen extends ConsumerStatefulWidget {
  const SaleScreen({super.key, required this.gym, required this.memberId, this.memberName});
  final GymInfo gym;
  final String memberId;
  final String? memberName;
  @override
  ConsumerState<SaleScreen> createState() => _SaleScreenState();
}

class _SaleScreenState extends ConsumerState<SaleScreen> {
  String? _planId, _offerId;
  final _discount = TextEditingController();
  final _reason = TextEditingController();
  final _paid = TextEditingController();
  final _code = TextEditingController();
  String _method = 'cash';
  DateTime? _dueOn;
  bool _busy = false, _manual = false, _usePoints = false;
  Map<String, dynamic>? _points;

  @override
  void initState() {
    super.initState();
    ref.read(apiProvider).get('/gyms/${widget.gym.id}/members/${widget.memberId}/points').then((r) {
      if (mounted) setState(() => _points = r as Map<String, dynamic>);
    }).catchError((_) {});
  }

  /// What the member's points take off [total] (as the server caps it), and the points used.
  (double, int) _pointsOff(double total) {
    final p = _points;
    if (!_usePoints || p == null || p['enabled'] != true) return (0, 0);
    final value = (p['pointValue'] as num).toDouble();
    final cap = (total * (p['maxRedeemPct'] as num) / 100 / value).floor();
    final used = (p['balance'] as num).toInt().clamp(0, cap < 0 ? 0 : cap);
    return ((used * value * 100).round() / 100, used);
  }

  bool get _canUsePoints => _points?['enabled'] == true && (_points!['balance'] as num) >= (_points!['minRedeem'] as num);

  @override
  void dispose() {
    for (final c in [_discount, _reason, _paid, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  double _off(Plan plan, List<Map<String, dynamic>> offers) {
    if (_manual) return (_num(_discount.text) ?? 0).clamp(0, plan.price).toDouble();
    final o = offers.where((x) => x['id'] == _offerId).firstOrNull;
    if (o == null) return 0;
    final v = (o['value'] as num).toDouble();
    final off = o['kind'] == 'percent' ? plan.price * v / 100 : v;
    return (off.clamp(0, plan.price) * 100).round() / 100;
  }

  bool _fits(Map<String, dynamic> o, Plan p) {
    final ids = o['planIds'] as List;
    return ids.isEmpty || ids.contains(p.id);
  }

  void _resetPaid(Plan plan, List<Map<String, dynamic>> offers) {
    final before = plan.price - _off(plan, offers);
    final total = before - _pointsOff(before).$1;
    _paid.text = total % 1 == 0 ? total.toInt().toString() : total.toStringAsFixed(2);
  }

  Future<void> _save(Plan plan, List<Map<String, dynamic>> offers) async {
    final lang = ref.read(langProvider);
    final before = plan.price - _off(plan, offers);
    final (pointsOff, pointsUsed) = _pointsOff(before);
    final total = before - pointsOff;
    final paid = _num(_paid.text) ?? 0;
    if (paid > total + 0.001) {
      toast(context, tr(lang, 'المدفوع أكتر من السعر', 'Paid is more than the price'));
      return;
    }
    if (paid < total && _dueOn == null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(tr(lang, 'مفيش ميعاد للباقي، فالاشتراك هيستنى لحد ما يكمّل الدفع. تكمل؟',
              "No due date for the rest, so the membership waits until it's paid in full. Continue?")),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'أحدد ميعاد', 'Set a date'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'كمّل', 'Continue'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/members/${widget.memberId}/memberships', {
        'planId': plan.id,
        'amountPaid': paid,
        'method': _method,
        if (_manual && (_num(_discount.text) ?? 0) > 0) 'discount': _num(_discount.text),
        if (_manual && _reason.text.trim().isNotEmpty) 'discountReason': _reason.text.trim(),
        if (!_manual && _offerId != null) 'offerId': _offerId,
        if (paid < total && _dueOn != null) 'dueOn': _iso(_dueOn!),
        if (pointsUsed > 0) 'redeemPoints': pointsUsed,
      }) as Map;
      ref.invalidate(offersProvider(widget.gym.id));
      ref.invalidate(balancesProvider(widget.gym.id));
      final paymentId = r['paymentId'] as String?;
      if (!mounted) return;
      if (paymentId != null) await shareReceipt(context, ref, widget.gym, paymentId);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useCode(List<Map<String, dynamic>> offers, Plan? plan) async {
    final lang = ref.read(langProvider);
    final code = _code.text.trim().toUpperCase();
    final o = offers.where((x) => x['code'] == code).firstOrNull;
    if (o == null) {
      toast(context, tr(lang, 'الكود ده مش موجود أو خلص', "That code doesn't exist or has ended"));
      return;
    }
    setState(() {
      _manual = false;
      _offerId = o['id'] as String;
      if (plan != null) _resetPaid(plan, offers);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cur = widget.gym.currency;
    final plans = ref.watch(plansProvider(widget.gym.id));
    final offers = ref.watch(offersProvider(widget.gym.id)).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(widget.memberName == null ? tr(lang, 'بيع باقة', 'Sell a plan') : tr(lang, 'باقة لـ ${widget.memberName}', 'Plan for ${widget.memberName}'))),
      body: AsyncView(
        plans,
        onRetry: () => ref.invalidate(plansProvider(widget.gym.id)),
        builder: (plans) {
          final plan = plans.where((p) => p.id == _planId).firstOrNull;
          final fitting = plan == null ? const <Map<String, dynamic>>[] : offers.where((o) => _fits(o, plan)).toList();
          final off = plan == null ? 0.0 : _off(plan, offers);
          final (pointsOff, pointsUsed) = plan == null ? (0.0, 0) : _pointsOff(plan.price - off);
          final total = plan == null ? 0.0 : plan.price - off - pointsOff;
          final paid = _num(_paid.text) ?? 0;
          final rest = total - paid;
          return ListView(padding: const EdgeInsets.all(16), children: [
            if (plans.isEmpty) Text(tr(lang, 'اعمل باقة الأول من تبويب الباقات', 'Create a plan first in the Plans tab')),
            for (final p in plans)
              Card(
                color: p.id == _planId ? GM.accent.withValues(alpha: 0.15) : null,
                child: ListTile(
                  title: Text(p.name(lang), style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${tr(lang, '${p.durationDays} يوم', '${p.durationDays} days')}${p.visitLimit != null ? ' · ${tr(lang, '${p.visitLimit} زيارة', '${p.visitLimit} visits')}' : ''}'),
                  trailing: Text(money(p.price, cur), style: const TextStyle(fontWeight: FontWeight.w800)),
                  onTap: () => setState(() {
                    _planId = p.id;
                    if (_offerId != null && !_fits(offers.firstWhere((o) => o['id'] == _offerId, orElse: () => const {'planIds': []}), p)) _offerId = null;
                    _resetPaid(p, offers);
                  }),
                ),
              ),
            if (plan != null) ...[
              SectionTitle(tr(lang, 'خصم أو عرض', 'Discount or offer')),
              Wrap(spacing: 6, runSpacing: 6, children: [
                ChoiceChip(
                  label: Text(tr(lang, 'من غير', 'None')),
                  selected: !_manual && _offerId == null,
                  onSelected: (_) => setState(() {
                    _manual = false;
                    _offerId = null;
                    _resetPaid(plan, offers);
                  }),
                ),
                for (final o in fitting)
                  ChoiceChip(
                    label: Text('${o['name']} (${o['kind'] == 'percent' ? '${(o['value'] as num).toInt()}%' : money(o['value'] as num, cur)})'),
                    selected: !_manual && _offerId == o['id'],
                    onSelected: (_) => setState(() {
                      _manual = false;
                      _offerId = o['id'] as String;
                      _resetPaid(plan, offers);
                    }),
                  ),
                ChoiceChip(
                  label: Text(tr(lang, 'خصم يدوي', 'Manual discount')),
                  selected: _manual,
                  onSelected: (_) => setState(() {
                    _manual = true;
                    _offerId = null;
                  }),
                ),
              ]),
              if (offers.any((o) => o['code'] != null)) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: TextField(controller: _code, textCapitalization: TextCapitalization.characters, decoration: InputDecoration(labelText: tr(lang, 'كود خصم', 'Promo code'), isDense: true, border: const OutlineInputBorder()))),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: () => _useCode(offers, plan), child: Text(tr(lang, 'طبّق', 'Apply'))),
                ]),
              ],
              if (_manual) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _discount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: tr(lang, 'قيمة الخصم', 'Discount amount'), border: const OutlineInputBorder()),
                  onChanged: (_) => setState(() => _resetPaid(plan, offers)),
                ),
                const SizedBox(height: 8),
                TextField(controller: _reason, decoration: InputDecoration(labelText: tr(lang, 'السبب (اختياري)', 'Reason (optional)'), border: const OutlineInputBorder())),
              ],
              if (_canUsePoints)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _usePoints,
                  onChanged: (v) => setState(() {
                    _usePoints = v;
                    _resetPaid(plan, offers);
                  }),
                  title: Text(tr(lang, 'استخدم نقاط العضو (${_points!['balance']} نقطة)', "Use the member's points (${_points!['balance']})")),
                  subtitle: Text(tr(lang, 'لحد ${_points!['maxRedeemPct']}% من السعر', 'Up to ${_points!['maxRedeemPct']}% of the price')),
                ),
              SectionTitle(tr(lang, 'الدفع', 'Payment')),
              Panel(
                child: Column(children: [
                  _row(tr(lang, 'السعر', 'Price'), money(plan.price, cur)),
                  if (off > 0) _row(tr(lang, 'الخصم', 'Discount'), '- ${money(off, cur)}', color: GM.good),
                  if (pointsOff > 0) _row(tr(lang, 'بالنقاط ($pointsUsed نقطة)', 'Points ($pointsUsed)'), '- ${money(pointsOff, cur)}', color: GM.good),
                  _row(tr(lang, 'المطلوب', 'Total'), money(total, cur), bold: true),
                ]),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _paid,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: tr(lang, 'المدفوع دلوقتي', 'Paid now'), border: const OutlineInputBorder()),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              _methodPicker(lang, _method, (v) => setState(() => _method = v), transfer: true),
              if (rest > 0.001) ...[
                const SizedBox(height: 12),
                Panel(
                  color: GM.warnBg,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(tr(lang, 'الباقي ${money(rest, cur)} (قسط)', 'Remaining ${money(rest, cur)} (installment)'), style: const TextStyle(fontWeight: FontWeight.w800, color: GM.warn)),
                    const SizedBox(height: 6),
                    Text(
                      _dueOn == null
                          ? tr(lang, 'حدد ميعاد دفع الباقي والاشتراك يشتغل من النهارده', 'Set when the rest is due and the membership starts today')
                          : tr(lang, 'الباقي مستحق يوم ${_iso(_dueOn!)}، وهنفكّر العضو', 'Rest due on ${_iso(_dueOn!)}; the member gets a reminder'),
                      style: const TextStyle(fontSize: 13),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.event_outlined),
                      label: Text(tr(lang, 'ميعاد الباقي', 'Due date')),
                      onPressed: () async {
                        final now = DateTime.now();
                        final d = await showDatePicker(context: context, firstDate: now, lastDate: now.add(const Duration(days: 365)), initialDate: _dueOn ?? now.add(const Duration(days: 14)));
                        if (d != null) setState(() => _dueOn = d);
                      },
                    ),
                  ]),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: _busy ? null : () => _save(plan, offers),
                child: Text(tr(lang, 'تأكيد البيع', 'Confirm sale')),
              ),
            ],
          ]);
        },
      ),
    );
  }
}

Widget _row(String k, String v, {Color? color, bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(k, style: const TextStyle(color: GM.muted))),
        Text(v, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color, fontSize: bold ? 17 : 14)),
      ]),
    );

/// Records a payment toward what's left on a membership; returns true when saved.
Future<bool> recordPayment(BuildContext context, WidgetRef ref, GymInfo gym, MembershipInfo m) async {
  final lang = ref.read(langProvider);
  final amount = TextEditingController(text: m.due % 1 == 0 ? m.due.toInt().toString() : m.due.toStringAsFixed(2));
  var method = 'cash';
  DateTime? next;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        final v = _num(amount.text) ?? 0;
        return AlertDialog(
          title: Text(tr(lang, 'تسجيل دفع', 'Record payment')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr(lang, 'الباقي ${money(m.due, gym.currency)}', 'Left: ${money(m.due, gym.currency)}')),
            const SizedBox(height: 8),
            TextField(controller: amount, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => set(() {})),
            const SizedBox(height: 8),
            _methodPicker(lang, method, (x) => set(() => method = x)),
            if (v > 0 && v < m.due - 0.001)
              TextButton.icon(
                icon: const Icon(Icons.event_outlined),
                label: Text(next == null ? tr(lang, 'ميعاد القسط الجاي', 'Next due date') : _iso(next!)),
                onPressed: () async {
                  final now = DateTime.now();
                  final d = await showDatePicker(context: ctx, firstDate: now, lastDate: now.add(const Duration(days: 365)), initialDate: now.add(const Duration(days: 30)));
                  if (d != null) set(() => next = d);
                },
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'تأكيد', 'Confirm'))),
          ],
        );
      },
    ),
  );
  final value = _num(amount.text) ?? 0;
  amount.dispose();
  if (ok != true || value <= 0) return false;
  try {
    final r = await ref.read(apiProvider).post('/gyms/${gym.id}/memberships/${m.id}/payments', {
      'amount': value,
      'method': method,
      if (next != null && value < m.due) 'nextDueOn': _iso(next!),
    }) as Map;
    ref.invalidate(balancesProvider(gym.id));
    if (context.mounted) await shareReceipt(context, ref, gym, r['paymentId'] as String);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

// ------------------------------------------------------- member details
/// Edit a member's name, phones and personal details.
class EditMemberScreen extends ConsumerStatefulWidget {
  const EditMemberScreen({super.key, required this.gym, required this.member});
  final GymInfo gym;
  final GymMember member;
  @override
  ConsumerState<EditMemberScreen> createState() => _EditMemberScreenState();
}

class _EditMemberScreenState extends ConsumerState<EditMemberScreen> {
  late final _name = TextEditingController(text: widget.member.fullName);
  late final _phone = TextEditingController(text: _local(widget.member.phone));
  late final _emergency = TextEditingController(text: _local(widget.member.emergencyPhone));
  late final _nid = TextEditingController(text: widget.member.nationalId ?? '');
  late final _notes = TextEditingController(text: widget.member.notes ?? '');
  late String? _gender = widget.member.gender;
  late String? _birth = widget.member.birthDate;
  bool _busy = false;

  static String _local(String? p) => p == null ? '' : (p.startsWith('+20') ? '0${p.substring(3)}' : p);

  @override
  void dispose() {
    for (final c in [_name, _phone, _emergency, _nid, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    final phone = normalPhone(_phone.text), emergency = normalPhone(_emergency.text);
    final nid = _nid.text.trim();
    if (_name.text.trim().length < 2 || phone == 'bad' || emergency == 'bad' || (nid.isNotEmpty && !RegExp(r'^\d{14}$').hasMatch(nid))) {
      toast(context, tr(lang, 'راجع الاسم والأرقام (الرقم القومي ١٤ رقم)', 'Check the name and numbers (national ID is 14 digits)'));
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).patch('/gyms/${widget.gym.id}/members/${widget.member.id}', {
        'fullName': _name.text.trim(),
        'phone': phone,
        'emergencyPhone': emergency,
        'nationalId': nid.isEmpty ? null : nid,
        'gender': _gender,
        'birthDate': _birth,
        'notes': _notes.text.trim(),
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'بيانات العضو', 'Member details'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        MemberFields(
          lang: lang,
          name: _name,
          phone: _phone,
          emergency: _emergency,
          nationalId: _nid,
          gender: _gender,
          birthDate: _birth,
          onGender: (v) => setState(() => _gender = v),
          onBirthDate: (v) => setState(() => _birth = v),
        ),
        const SizedBox(height: 12),
        TextField(controller: _notes, maxLines: 3, decoration: InputDecoration(labelText: tr(lang, 'ملاحظات', 'Notes'), border: const OutlineInputBorder())),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'حفظ', 'Save'))),
      ]),
    );
  }
}

/// 01xxxxxxxxx or +country, to E.164; null when empty, 'bad' when invalid.
String? normalPhone(String v) {
  final d = v.replaceAll(RegExp(r'[\s-]'), '').replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}');
  if (d.isEmpty) return null;
  if (RegExp(r'^01\d{9}$').hasMatch(d)) return '+2$d';
  if (RegExp(r'^\+\d{8,15}$').hasMatch(d)) return d;
  return 'bad';
}

/// Name, phones, national ID, gender and birth date, shared by add and edit.
class MemberFields extends StatelessWidget {
  const MemberFields({
    super.key,
    required this.lang,
    required this.name,
    required this.phone,
    required this.emergency,
    required this.nationalId,
    required this.gender,
    required this.birthDate,
    required this.onGender,
    required this.onBirthDate,
  });
  final String lang;
  final TextEditingController name, phone, emergency, nationalId;
  final String? gender, birthDate;
  final ValueChanged<String?> onGender, onBirthDate;

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String label, [String? hint]) => InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder());
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(controller: name, decoration: deco(tr(lang, 'الاسم', 'Name'))),
      const SizedBox(height: 12),
      TextField(controller: phone, keyboardType: TextInputType.phone, decoration: deco(tr(lang, 'الموبايل', 'Mobile'), '01xxxxxxxxx')),
      const SizedBox(height: 12),
      SegmentedButton<String?>(
        emptySelectionAllowed: true,
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: 'male', label: Text(tr(lang, 'ذكر', 'Male'))),
          ButtonSegment(value: 'female', label: Text(tr(lang, 'أنثى', 'Female'))),
        ],
        selected: {gender},
        onSelectionChanged: (s) => onGender(s.firstOrNull),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), alignment: AlignmentDirectional.centerStart),
        icon: const Icon(Icons.cake_outlined),
        label: Text(birthDate == null ? tr(lang, 'تاريخ الميلاد', 'Birth date') : birthDate!),
        onPressed: () async {
          final d = await showDatePicker(
            context: context,
            firstDate: DateTime(1930),
            lastDate: DateTime.now(),
            initialDate: birthDate == null ? DateTime(2000) : DateTime.parse(birthDate!),
            initialEntryMode: DatePickerEntryMode.input,
          );
          if (d != null) onBirthDate(_iso(d));
        },
      ),
      const SizedBox(height: 12),
      TextField(controller: nationalId, keyboardType: TextInputType.number, maxLength: 14, decoration: deco(tr(lang, 'الرقم القومي (اختياري)', 'National ID (optional)'))),
      TextField(controller: emergency, keyboardType: TextInputType.phone, decoration: deco(tr(lang, 'رقم للطوارئ (اختياري)', 'Emergency phone (optional)'), '01xxxxxxxxx')),
    ]);
  }
}

// ------------------------------------------------------------- balances
class BalancesScreen extends ConsumerWidget {
  const BalancesScreen({super.key, required this.gym, this.embedded = false});
  final GymInfo gym;
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final body = RefreshIndicator(
      onRefresh: () async => ref.invalidate(balancesProvider(gym.id)),
      child: AsyncView(
        ref.watch(balancesProvider(gym.id)),
        onRetry: () => ref.invalidate(balancesProvider(gym.id)),
        builder: (b) {
          final items = [for (final x in b['items'] as List) x as Map];
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              StatTile(tr(lang, 'إجمالي المستحق', 'Owed in total'), money(b['total'] as num, gym.currency)),
              StatTile(tr(lang, 'متأخر', 'Overdue'), money(b['overdue'] as num, gym.currency)),
            ]),
            const SizedBox(height: 8),
            if (items.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'مفيش فلوس على حد 👌', 'Nobody owes anything 👌'))),
            for (final i in items)
              Card(
                child: ListTile(
                  title: Text(i['fullName'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${lang == 'ar' ? i['planNameAr'] : i['planNameEn']} · ${i['dueOn'] == null ? tr(lang, 'من غير ميعاد', 'no due date') : tr(lang, 'مستحق ${i['dueOn']}', 'due ${i['dueOn']}')}'),
                  trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(money(i['balance'] as num, gym.currency), style: TextStyle(fontWeight: FontWeight.w800, color: i['overdue'] == true ? GM.warn : null)),
                    if (i['overdue'] == true) Pill(tr(lang, 'متأخر', 'Overdue'), fg: GM.warn, bg: GM.warnBg),
                  ]),
                  onTap: i['phone'] == null
                      ? null
                      : () {
                          final msg = tr(lang, 'أهلاً ${i['fullName']}، فاضل ${money(i['balance'] as num, gym.currency)} على اشتراكك في ${gym.name}.',
                              'Hi ${i['fullName']}, ${money(i['balance'] as num, gym.currency)} is left on your ${gym.name} membership.');
                          launchUrl(Uri.parse('https://wa.me/${(i['phone'] as String).replaceFirst('+', '')}?text=${Uri.encodeComponent(msg)}'), mode: LaunchMode.externalApplication);
                        },
                ),
              ),
          ]);
        },
      ),
    );
    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(tr(lang, 'المستحقات', 'Balances'))), body: body);
  }
}

// ----------------------------------------------------------- cash close
class CashCloseScreen extends ConsumerStatefulWidget {
  const CashCloseScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<CashCloseScreen> createState() => _CashCloseScreenState();
}

class _CashCloseScreenState extends ConsumerState<CashCloseScreen> {
  final _counted = TextEditingController();
  final _note = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _counted.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    final lang = ref.read(langProvider);
    final counted = _num(_counted.text);
    if (counted == null || counted < 0) {
      toast(context, tr(lang, 'اكتب الكاش اللي في الدرج', 'Enter the cash in the drawer'));
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/cash-close', {'countedCash': counted, 'note': _note.text.trim()}) as Map;
      ref.invalidate(cashPreviewProvider(widget.gym.id));
      ref.invalidate(cashClosesProvider(widget.gym.id));
      _counted.clear();
      _note.clear();
      final diff = (r['difference'] as num).toDouble();
      if (mounted) {
        toast(
            context,
            diff == 0
                ? tr(lang, 'الخزنة اتقفلت مظبوطة 👌', 'Closed, the drawer matches 👌')
                : diff > 0
                    ? tr(lang, 'اتقفلت، زيادة ${money(diff, widget.gym.currency)}', 'Closed, ${money(diff, widget.gym.currency)} over')
                    : tr(lang, 'اتقفلت، عجز ${money(-diff, widget.gym.currency)}', 'Closed, ${money(-diff, widget.gym.currency)} short'));
      }
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final cur = widget.gym.currency;
    final t = DateFormat.MMMd(lang).add_Hm();
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تقفيل الخزنة', 'Close the drawer'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        AsyncView(
          ref.watch(cashPreviewProvider(widget.gym.id)),
          onRetry: () => ref.invalidate(cashPreviewProvider(widget.gym.id)),
          builder: (p) {
            final pay = p['totals']['payments'] as Map;
            return Panel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(lang, 'شيفتك من ${t.format(DateTime.parse(p['periodStart'] as String).toLocal())}', 'Your shift since ${t.format(DateTime.parse(p['periodStart'] as String).toLocal())}'),
                    style: const TextStyle(color: GM.muted, fontSize: 13)),
                const SizedBox(height: 8),
                for (final m in ['cash', 'card', 'wallet', 'bank_transfer'])
                  if ((pay[m] as num) > 0) _row(methodName(m, lang), money(pay[m] as num, cur)),
                if ((p['totals']['cashExpenses'] as num) > 0) _row(tr(lang, 'مصروفات كاش', 'Cash expenses'), '- ${money(p['totals']['cashExpenses'] as num, cur)}', color: GM.warn),
                const Divider(),
                _row(tr(lang, 'المفروض في الدرج', 'Should be in the drawer'), money(p['expectedCash'] as num, cur), bold: true),
              ]),
            );
          },
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _counted,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: tr(lang, 'الكاش اللي عدّيته', 'Cash you counted'), border: const OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        TextField(controller: _note, decoration: InputDecoration(labelText: tr(lang, 'ملاحظة (اختياري)', 'Note (optional)'), border: const OutlineInputBorder())),
        const SizedBox(height: 12),
        FilledButton(style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)), onPressed: _busy ? null : _close, child: Text(tr(lang, 'قفّل الشيفت', 'Close shift'))),
        Heading(tr(lang, 'التقفيلات اللي فاتت', 'Past closes')),
        AsyncView(
          ref.watch(cashClosesProvider(widget.gym.id)),
          onRetry: () => ref.invalidate(cashClosesProvider(widget.gym.id)),
          builder: (items) => Column(children: [
            if (items.isEmpty) Text(tr(lang, 'لسه مفيش', 'None yet'), style: const TextStyle(color: GM.muted)),
            for (final c in items)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${c['closedByName'] ?? ''} · ${t.format(DateTime.parse(c['periodEnd'] as String).toLocal())}'),
                subtitle: Text(tr(lang, 'المفروض ${money(c['expectedCash'] as num, cur)} · اتعد ${money(c['countedCash'] as num, cur)}',
                    'Expected ${money(c['expectedCash'] as num, cur)} · counted ${money(c['countedCash'] as num, cur)}')),
                trailing: _diffPill(lang, (c['difference'] as num).toDouble(), cur),
              ),
          ]),
        ),
      ]),
    );
  }
}

Widget _diffPill(String lang, double d, String cur) => d == 0
    ? Pill(tr(lang, 'مظبوط', 'OK'), fg: GM.good, bg: GM.goodBg)
    : Pill('${d > 0 ? '+' : '-'}${money(d.abs(), cur)}', fg: GM.warn, bg: GM.warnBg);

// -------------------------------------------------------------- finance
/// The owner's money screen: the month's profit, expenses, balances and offers.
class FinanceScreen extends ConsumerStatefulWidget {
  const FinanceScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<FinanceScreen> createState() => _FinanceScreenState();
}

class _FinanceScreenState extends ConsumerState<FinanceScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  String get _m => DateFormat('yyyy-MM').format(_month);

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'الحسابات', 'Finance')),
          actions: [
            IconButton(
              tooltip: tr(lang, 'تقفيل الخزنة', 'Close the drawer'),
              icon: const Icon(Icons.point_of_sale),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CashCloseScreen(gym: widget.gym))),
            ),
          ],
          bottom: TabBar(isScrollable: true, tabs: [
            Tab(text: tr(lang, 'الشهر', 'Month')),
            Tab(text: tr(lang, 'المصروفات', 'Expenses')),
            Tab(text: tr(lang, 'المستحقات', 'Balances')),
            Tab(text: tr(lang, 'العروض', 'Offers')),
          ]),
        ),
        body: TabBarView(children: [
          _Summary(gym: widget.gym, month: _m, onMonth: (d) => setState(() => _month = DateTime(_month.year, _month.month + d))),
          _Expenses(gym: widget.gym, month: _m),
          BalancesScreen(gym: widget.gym, embedded: true),
          _Offers(gym: widget.gym),
        ]),
      ),
    );
  }
}

class _Summary extends ConsumerWidget {
  const _Summary({required this.gym, required this.month, required this.onMonth});
  final GymInfo gym;
  final String month;
  final ValueChanged<int> onMonth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final cur = gym.currency;
    final k = (gymId: gym.id, month: month);
    final isNow = month == DateFormat('yyyy-MM').format(DateTime.now());
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(financeSummaryProvider(k)),
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          IconButton(onPressed: () => onMonth(-1), icon: const Icon(Icons.chevron_left)),
          Expanded(child: Text(DateFormat.yMMMM(lang).format(DateTime.parse('$month-01')), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          IconButton(onPressed: isNow ? null : () => onMonth(1), icon: const Icon(Icons.chevron_right)),
        ]),
        AsyncView(
          ref.watch(financeSummaryProvider(k)),
          onRetry: () => ref.invalidate(financeSummaryProvider(k)),
          builder: (s) {
            final net = (s['net'] as num).toDouble();
            final prev = s['previous'] as Map;
            final byPlan = [for (final x in s['incomeByPlan'] as List) x as Map];
            final byMethod = [for (final x in s['incomeByMethod'] as List) x as Map];
            final byCat = [for (final x in s['expensesByCategory'] as List) x as Map];
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Panel(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(lang, 'صافي الربح', 'Net profit'), style: const TextStyle(color: GM.muted, fontSize: 13)),
                  Text(money(net, cur), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: net >= 0 ? GM.good : GM.warn)),
                  Text(tr(lang, 'الشهر اللي قبله ${money(prev['net'] as num, cur)}', 'Last month ${money(prev['net'] as num, cur)}'), style: const TextStyle(color: GM.faint, fontSize: 12)),
                  const Divider(height: 24),
                  _row(tr(lang, 'الدخل', 'Income'), money(s['income'] as num, cur)),
                  _row(tr(lang, 'المصروفات', 'Expenses'), '- ${money(s['expenses'] as num, cur)}', color: GM.warn),
                  _row(tr(lang, 'خصومات اتدت', 'Discounts given'), money(s['discounts'] as num, cur)),
                  _row(tr(lang, 'اشتراكات اتباعت', 'Plans sold'), '${s['sales']}'),
                ]),
              ),
              const SizedBox(height: 10),
              Row(children: [
                StatTile(tr(lang, 'فلوس برا', 'Owed to you'), money(s['outstanding'] as num, cur)),
                StatTile(tr(lang, 'متأخر', 'Overdue'), money(s['overdue'] as num, cur)),
              ]),
              if (byPlan.isNotEmpty) ...[
                Heading(tr(lang, 'الدخل حسب الباقة', 'Income by plan')),
                for (final p in byPlan) _row('${lang == 'ar' ? p['nameAr'] : p['nameEn']} (${p['count']})', money(p['amount'] as num, cur)),
              ],
              if (byMethod.isNotEmpty) ...[
                Heading(tr(lang, 'طرق الدفع', 'Payment methods')),
                for (final p in byMethod) _row(methodName(p['method'] as String, lang), money(p['amount'] as num, cur)),
              ],
              if (byCat.isNotEmpty) ...[
                Heading(tr(lang, 'المصروفات حسب النوع', 'Expenses by type')),
                for (final c in byCat) _row(categoryName(c['category'] as String, lang), money(c['amount'] as num, cur)),
              ],
            ]);
          },
        ),
      ]),
    );
  }
}

class _Expenses extends ConsumerWidget {
  const _Expenses({required this.gym, required this.month});
  final GymInfo gym;
  final String month;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final amount = TextEditingController(), note = TextEditingController();
    var cat = 'rent', method = 'cash';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(tr(lang, 'مصروف جديد', 'New expense')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final c in ['rent', 'salaries', 'utilities', 'maintenance', 'equipment', 'marketing', 'supplies', 'other'])
                  ChoiceChip(label: Text(categoryName(c, lang)), selected: cat == c, onSelected: (_) => set(() => cat = c)),
              ]),
              const SizedBox(height: 8),
              TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr(lang, 'المبلغ', 'Amount'))),
              TextField(controller: note, decoration: InputDecoration(labelText: tr(lang, 'ملاحظة', 'Note'))),
              const SizedBox(height: 8),
              _methodPicker(lang, method, (v) => set(() => method = v), transfer: true),
              if (method == 'cash')
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(tr(lang, 'الكاش بيتخصم من خزنة شيفتك', 'Cash comes out of your shift drawer'), style: const TextStyle(fontSize: 12, color: GM.muted)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    final v = _num(amount.text);
    final n = note.text.trim();
    amount.dispose();
    note.dispose();
    if (ok != true || v == null || v <= 0) return;
    try {
      await ref.read(apiProvider).post('/gyms/${gym.id}/expenses', {'category': cat, 'amount': v, 'method': method, 'note': n});
      ref.invalidate(expensesProvider);
      ref.invalidate(financeSummaryProvider);
      ref.invalidate(cashPreviewProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  Future<void> _void(BuildContext context, WidgetRef ref, Map e) async {
    final lang = ref.read(langProvider);
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'إلغاء المصروف؟', 'Cancel this expense?')),
        content: TextField(controller: reason, autofocus: true, decoration: InputDecoration(labelText: tr(lang, 'السبب', 'Reason'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'رجوع', 'Back'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'إلغاء المصروف', 'Cancel expense'))),
        ],
      ),
    );
    final r = reason.text.trim();
    reason.dispose();
    if (ok != true) return;
    try {
      await ref.read(apiProvider).post('/gyms/${gym.id}/expenses/${e['id']}/void', {'reason': r.length < 3 ? 'Mistake' : r});
      ref.invalidate(expensesProvider);
      ref.invalidate(financeSummaryProvider);
    } catch (err) {
      if (context.mounted) showError(context, ref, err);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final k = (gymId: gym.id, month: month);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () => _add(context, ref),
        icon: const Icon(Icons.add),
        label: Text(tr(lang, 'مصروف', 'Expense')),
      ),
      body: AsyncView(
        ref.watch(expensesProvider(k)),
        onRetry: () => ref.invalidate(expensesProvider(k)),
        builder: (items) => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
          if (items.isEmpty) Text(tr(lang, 'مفيش مصروفات الشهر ده', 'No expenses this month'), style: const TextStyle(color: GM.muted)),
          for (final e in items)
            Card(
              child: ListTile(
                title: Text(categoryName(e['category'] as String, lang), style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text([e['spentOn'], methodName(e['method'] as String, lang), if ((e['note'] as String).isNotEmpty) e['note'], ?e['createdByName']].join(' · ')),
                trailing: Text(money(e['amount'] as num, gym.currency), style: const TextStyle(fontWeight: FontWeight.w800)),
                onLongPress: () => _void(context, ref, e),
              ),
            ),
          if (items.isNotEmpty) Text(tr(lang, 'اضغط مطوّل على مصروف عشان تلغيه', 'Long-press an expense to cancel it'), style: const TextStyle(fontSize: 12, color: GM.faint)),
        ]),
      ),
    );
  }
}

class _Offers extends ConsumerWidget {
  const _Offers({required this.gym});
  final GymInfo gym;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final name = TextEditingController(), code = TextEditingController(), value = TextEditingController(), uses = TextEditingController();
    var kind = 'percent';
    DateTime? ends;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(tr(lang, 'عرض جديد', 'New offer')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: InputDecoration(labelText: tr(lang, 'اسم العرض', 'Offer name'), hintText: tr(lang, 'عرض رمضان', 'Summer offer'))),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [ButtonSegment(value: 'percent', label: Text(tr(lang, 'نسبة %', 'Percent'))), ButtonSegment(value: 'amount', label: Text(tr(lang, 'مبلغ', 'Amount')))],
                selected: {kind},
                onSelectionChanged: (s) => set(() => kind = s.first),
              ),
              TextField(controller: value, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: kind == 'percent' ? '%' : tr(lang, 'قيمة الخصم', 'Discount'))),
              TextField(controller: code, textCapitalization: TextCapitalization.characters, decoration: InputDecoration(labelText: tr(lang, 'كود (اختياري)', 'Code (optional)'), hintText: 'RAMADAN')),
              TextField(controller: uses, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أقصى عدد استخدام (اختياري)', 'Max uses (optional)'))),
              TextButton.icon(
                icon: const Icon(Icons.event_outlined),
                label: Text(ends == null ? tr(lang, 'آخر يوم في العرض', 'Last day') : _iso(ends!)),
                onPressed: () async {
                  final now = DateTime.now();
                  final d = await showDatePicker(context: ctx, firstDate: now, lastDate: now.add(const Duration(days: 365)));
                  if (d != null) set(() => ends = d);
                },
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
          ],
        ),
      ),
    );
    final body = {
      'name': name.text.trim(),
      'kind': kind,
      'value': _num(value.text) ?? 0,
      'code': code.text.trim().isEmpty ? null : code.text.trim().toUpperCase(),
      'maxUses': int.tryParse(uses.text.trim()),
      'endsOn': ends == null ? null : _iso(ends!),
    };
    for (final c in [name, code, value, uses]) {
      c.dispose();
    }
    if (ok != true) return;
    try {
      await ref.read(apiProvider).post('/gyms/${gym.id}/offers', body);
      ref.invalidate(offersProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(heroTag: null, onPressed: () => _add(context, ref), icon: const Icon(Icons.add), label: Text(tr(lang, 'عرض', 'Offer'))),
      body: AsyncView(
        ref.watch(offersProvider(gym.id)),
        onRetry: () => ref.invalidate(offersProvider(gym.id)),
        builder: (items) => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 88), children: [
          if (items.isEmpty) Text(tr(lang, 'مفيش عروض شغالة', 'No running offers'), style: const TextStyle(color: GM.muted)),
          for (final o in items)
            Card(
              child: ListTile(
                title: Text(o['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text([
                  o['kind'] == 'percent' ? '${(o['value'] as num).toInt()}%' : money(o['value'] as num, gym.currency),
                  if (o['code'] != null) o['code'],
                  tr(lang, 'استخدم ${o['uses']}${o['maxUses'] != null ? '/${o['maxUses']}' : ''}', 'used ${o['uses']}${o['maxUses'] != null ? '/${o['maxUses']}' : ''}'),
                  if (o['endsOn'] != null) tr(lang, 'لحد ${o['endsOn']}', 'until ${o['endsOn']}'),
                ].join(' · ')),
                trailing: TextButton(
                  onPressed: () async {
                    try {
                      await ref.read(apiProvider).post('/gyms/${gym.id}/offers/${o['id']}/end');
                      ref.invalidate(offersProvider(gym.id));
                    } catch (e) {
                      if (context.mounted) showError(context, ref, e);
                    }
                  },
                  child: Text(tr(lang, 'إنهاء', 'End')),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- Excel
Future<void> exportMembers(BuildContext context, WidgetRef ref, GymInfo gym) async {
  try {
    final r = await ref.read(apiProvider).post('/gyms/${gym.id}/members/export') as Map;
    await launchUrl(Uri.parse(r['url'] as String), mode: LaunchMode.externalApplication);
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

/// Pick an .xlsx, check it, show what will come in, then import.
Future<void> importMembers(BuildContext context, WidgetRef ref, GymInfo gym) async {
  final lang = ref.read(langProvider);
  final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['xlsx']);
  if (file == null || !context.mounted) return;
  final b64 = base64Encode(await file.readAsBytes());
  final api = ref.read(apiProvider);
  Map check;
  try {
    check = await api.post('/gyms/${gym.id}/members/import', {'fileBase64': b64, 'dryRun': true}) as Map;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return;
  }
  if (!context.mounted) return;
  final errors = [for (final e in check['errors'] as List) e as Map];
  final ready = check['ready'] as int;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr(lang, 'استيراد الأعضاء', 'Import members')),
      content: SizedBox(
        width: 400,
        child: ListView(shrinkWrap: true, children: [
          Text(tr(lang, '$ready عضو جاهزين يتضافوا', '$ready members ready to add'), style: const TextStyle(fontWeight: FontWeight.w800)),
          for (final p in (check['preview'] as List).take(5)) Text('• ${(p as Map)['fullName']}${p['plan'] != null ? ' (${p['plan']} → ${p['endsOn']})' : ''}'),
          if (errors.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(tr(lang, '${errors.length} صف فيهم مشكلة ومش هيتضافوا:', "${errors.length} rows have a problem and won't be added:"), style: const TextStyle(color: GM.warn)),
            for (final e in errors.take(20)) Text(tr(lang, 'صف ${e['row']}: ${e['message']}', 'Row ${e['row']}: ${e['message']}'), style: const TextStyle(fontSize: 12)),
          ],
          const SizedBox(height: 10),
          Text(tr(lang, 'الأعمدة: الاسم، الموبايل، النوع، تاريخ الميلاد، الرقم القومي، الباقة، تاريخ الانتهاء، ملاحظات', 'Columns: Name, Phone, Gender, Birth date, National ID, Plan, Ends on, Notes'),
              style: const TextStyle(fontSize: 12, color: GM.faint)),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
        if (ready > 0) FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'ضيف $ready', 'Add $ready'))),
      ],
    ),
  );
  if (go != true) return;
  try {
    final r = await api.post('/gyms/${gym.id}/members/import', {'fileBase64': b64, 'dryRun': false}) as Map;
    ref.invalidate(gymMembersProvider);
    ref.invalidate(gymReportProvider(gym.id));
    if (context.mounted) toast(context, tr(lang, 'اتضاف ${r['imported']} عضو ✔', 'Added ${r['imported']} members ✔'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}
