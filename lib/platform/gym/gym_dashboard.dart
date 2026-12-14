import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import 'member_detail.dart';
import 'my_gym_screen.dart';
import '../payments/payments.dart';

String money(num v, String currency) => '${v % 1 == 0 ? v.toInt() : v.toStringAsFixed(2)} ${currency == 'EGP' ? 'ج.م' : currency}';

/// Front desk and owner dashboard for one gym.
class GymDashboard extends ConsumerStatefulWidget {
  const GymDashboard({super.key});
  @override
  ConsumerState<GymDashboard> createState() => _GymDashboardState();
}

class _GymDashboardState extends ConsumerState<GymDashboard> {
  String? _gymId;
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(staffGymsProvider),
      builder: (gyms) {
        if (gyms.isEmpty) return Scaffold(appBar: AppBar(), body: Center(child: Text(tr(lang, 'مش شغال في أي جيم', "You don't work at a gym"))));
        final gym = gyms.firstWhere((g) => g.id == _gymId, orElse: () => gyms.first);
        final pages = [
          _Overview(gym: gym),
          _Members(gym: gym),
          _Scan(gym: gym, active: _tab == 2),
          _Plans(gym: gym),
        ];
        return Scaffold(
          appBar: AppBar(
            title: gyms.length == 1
                ? Text(gym.name)
                : DropdownButton<String>(
                    value: gym.id,
                    underline: const SizedBox.shrink(),
                    items: [for (final g in gyms) DropdownMenuItem(value: g.id, child: Text(g.name))],
                    onChanged: (v) => setState(() => _gymId = v),
                  ),
          ),
          body: IndexedStack(index: _tab, children: pages),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              NavigationDestination(icon: const Icon(Icons.dashboard_outlined), label: tr(lang, 'نظرة عامة', 'Overview')),
              NavigationDestination(icon: const Icon(Icons.people_outline), label: tr(lang, 'الأعضاء', 'Members')),
              NavigationDestination(icon: const Icon(Icons.qr_code_scanner), label: tr(lang, 'دخول', 'Check-in')),
              NavigationDestination(icon: const Icon(Icons.sell_outlined), label: tr(lang, 'الباقات', 'Plans')),
            ],
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------- overview
class _Overview extends ConsumerWidget {
  const _Overview({required this.gym});
  final GymInfo gym;

  String _reason(String r, String lang) => switch (r) {
        'never_visited' => tr(lang, 'مجاش خالص', 'never came'),
        'no_visit_14_days' => tr(lang, 'غايب ١٤ يوم', 'away 14+ days'),
        'no_visit_7_days' => tr(lang, 'غايب أسبوع', 'away 7+ days'),
        'few_visits' => tr(lang, 'زيارات قليلة', 'few visits'),
        'ends_soon_not_renewed' => tr(lang, 'بيخلص ومجددش', 'ends soon, not renewed'),
        _ => r,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final scheme = Theme.of(context).colorScheme;
    final report = ref.watch(gymReportProvider(gym.id));
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(gymReportProvider(gym.id));
        await ref.read(gymReportProvider(gym.id).future);
      },
      child: AsyncView(
        report,
        onRetry: () => ref.invalidate(gymReportProvider(gym.id)),
        builder: (r) {
          final m = r['members'] as Map;
          final c = r['checkIns'] as Map;
          final rev = r['revenue'] as Map?;
          final peak = [for (final p in r['peakHours'] as List) p as Map];
          final atRisk = [for (final p in r['atRisk'] as List) p as Map];
          final maxPeak = peak.fold<num>(0, (a, p) => (p['visits'] as num) > a ? p['visits'] as num : a);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              StatTile(tr(lang, 'أعضاء سارين', 'Active'), '${m['active']}'),
              const SizedBox(width: 8),
              StatTile(tr(lang, 'بيخلصوا خلال ٧ أيام', 'Ending in 7 days'), '${m['expiringIn7Days']}'),
              const SizedBox(width: 8),
              StatTile(tr(lang, 'دخول النهارده', 'Check-ins today'), '${c['today']}'),
            ]),
            Row(children: [
              StatTile(tr(lang, 'متجمّدين', 'Frozen'), '${m['frozen']}'),
              const SizedBox(width: 8),
              StatTile(tr(lang, 'خلصوا آخر ٣٠ يوم', 'Expired (30d)'), '${m['expiredLast30Days']}'),
              const SizedBox(width: 8),
              StatTile(tr(lang, 'جداد الشهر ده', 'New this month'), '${m['newThisMonth']}'),
            ]),
            if (rev != null) ...[
              SectionTitle(tr(lang, 'الإيرادات', 'Revenue')),
              Row(children: [
                StatTile(tr(lang, 'النهارده', 'Today'), money(rev['today'] as num, gym.currency)),
                const SizedBox(width: 8),
                StatTile(tr(lang, 'الشهر ده', 'This month'), money(rev['thisMonth'] as num, gym.currency)),
              ]),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WalletScreen(account: gym.id))),
                icon: const Icon(Icons.account_balance_wallet_outlined),
                label: Text(tr(lang, 'أرباح البيع أونلاين والسحب', 'Online sales and withdrawals')),
              ),
            ],
            SectionTitle(tr(lang, 'أوقات الزحمة (آخر ٣٠ يوم)', 'Busy hours (last 30 days)')),
            SizedBox(
              height: 160,
              child: peak.isEmpty
                  ? Center(child: Text(tr(lang, 'مفيش زيارات لسه', 'No visits yet')))
                  : BarChart(BarChartData(
                      maxY: maxPeak == 0 ? 1 : maxPeak * 1.15,
                      gridData: const FlGridData(show: false),
                      borderData: FlBorderData(show: false),
                      titlesData: FlTitlesData(
                        leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(showTitles: true, getTitlesWidget: (v, _) => Text('${v.toInt()}', style: const TextStyle(fontSize: 10))),
                        ),
                      ),
                      barGroups: [
                        for (final p in peak)
                          BarChartGroupData(x: p['hour'] as int, barRods: [BarChartRodData(toY: (p['visits'] as num).toDouble(), color: scheme.primary, width: 8)]),
                      ],
                    )),
            ),
            SectionTitle(tr(lang, 'أعضاء ممكن يمشوا', 'Members at risk')),
            if (atRisk.isEmpty) Text(tr(lang, 'مفيش حد في خطر دلوقتي 👍', 'Nobody at risk right now 👍')),
            for (final a in atRisk.take(15))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: Color.lerp(Colors.orange, Colors.red, ((a['score'] as num) - 40) / 60)!.withValues(alpha: 0.3),
                  child: Text('${a['score']}'),
                ),
                title: Text(a['fullName'] as String),
                subtitle: Text([for (final r in a['reasons'] as List) _reason(r as String, lang)].join(' · ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: gym, memberId: a['memberId'] as String))),
              ),
          ]);
        },
      ),
    );
  }
}

// -------------------------------------------------------------- members
class _Members extends ConsumerStatefulWidget {
  const _Members({required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<_Members> createState() => _MembersState();
}

class _MembersState extends ConsumerState<_Members> {
  String _filter = 'all', _q = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final key = (gymId: widget.gym.id, filter: _filter, q: _q);
    final filters = {
      'all': tr(lang, 'الكل', 'All'),
      'active': tr(lang, 'سارين', 'Active'),
      'expiring': tr(lang, 'بيخلصوا', 'Ending soon'),
      'expired': tr(lang, 'منتهي', 'Expired'),
      'frozen': tr(lang, 'متجمّد', 'Frozen'),
      'pending': tr(lang, 'لسه مبدأش', 'Not started'),
    };
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () async {
          final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => AddMemberScreen(gym: widget.gym)));
          ref.invalidate(gymMembersProvider);
          ref.invalidate(gymReportProvider(widget.gym.id));
          if (id != null && context.mounted) {
            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: widget.gym, memberId: id)));
          }
        },
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr(lang, 'عضو جديد', 'New member')),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'اسم، موبايل أو كود', 'Name, phone or code'), border: const OutlineInputBorder()),
            onSubmitted: (v) => setState(() => _q = v.trim()),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            for (final f in filters.entries)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(label: Text(f.value), selected: _filter == f.key, onSelected: (_) => setState(() => _filter = f.key)),
              ),
          ]),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(gymMembersProvider(key));
              await ref.read(gymMembersProvider(key).future);
            },
            child: AsyncView(
              ref.watch(gymMembersProvider(key)),
              onRetry: () => ref.invalidate(gymMembersProvider(key)),
              builder: (list) => list.isEmpty
                  ? ListView(children: [Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش أعضاء هنا', 'No members here')))])
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final m = list[i];
                        final cur = m.current;
                        return ListTile(
                          leading: CircleAvatar(child: Text(m.fullName.characters.first)),
                          title: Row(children: [
                            Flexible(child: Text(m.fullName)),
                            if (m.linked) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.phone_android, size: 14)),
                          ]),
                          subtitle: Text(cur == null
                              ? tr(lang, 'مفيش اشتراك', 'No membership')
                              : '${cur.planName(lang)} · ${membershipStatusName(cur.status, lang)}${cur.status == 'active' ? ' · ${tr(lang, 'فاضل ${cur.daysLeft} يوم', '${cur.daysLeft}d left')}' : ''}'),
                          trailing: cur == null ? null : Icon(Icons.circle, size: 12, color: membershipStatusColor(cur.status, Theme.of(context).colorScheme)),
                          onTap: () async {
                            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberDetail(gym: widget.gym, memberId: m.id)));
                            ref.invalidate(gymMembersProvider(key));
                          },
                        );
                      },
                    ),
            ),
          ),
        ),
      ]),
    );
  }
}

class AddMemberScreen extends ConsumerStatefulWidget {
  const AddMemberScreen({super.key, required this.gym});
  final GymInfo gym;
  @override
  ConsumerState<AddMemberScreen> createState() => _AddMemberScreenState();
}

class _AddMemberScreenState extends ConsumerState<AddMemberScreen> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _paid = TextEditingController();
  String? _planId;
  String _method = 'cash';
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _paid.dispose();
    super.dispose();
  }

  String? _normalPhone(String v) {
    final d = v.replaceAll(RegExp(r'[\s-]'), '');
    if (d.isEmpty) return null;
    if (RegExp(r'^01\d{9}$').hasMatch(d)) return '+2$d';
    if (RegExp(r'^\+\d{8,15}$').hasMatch(d)) return d;
    return 'bad';
  }

  Future<void> _save(List<Plan> plans) async {
    final lang = ref.read(langProvider);
    final phone = _normalPhone(_phone.text);
    if (_name.text.trim().length < 2 || phone == 'bad') {
      toast(context, tr(lang, 'اكتب الاسم ورقم موبايل صحيح (01xxxxxxxxx)', 'Enter a name and a valid mobile (01xxxxxxxxx)'));
      return;
    }
    final plan = plans.where((p) => p.id == _planId).firstOrNull;
    final paid = double.tryParse(_paid.text.replaceAll(',', '.')) ?? plan?.price ?? 0;
    setState(() => _busy = true);
    try {
      final r = await ref.read(apiProvider).post('/gyms/${widget.gym.id}/members', {
        'fullName': _name.text.trim(),
        'phone': phone,
        if (plan != null) 'membership': {'planId': plan.id, 'amountPaid': paid, 'method': _method},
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
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'عضو جديد', 'New member'))),
      body: AsyncView(
        ref.watch(plansProvider(widget.gym.id)),
        builder: (plans) {
          final plan = plans.where((p) => p.id == _planId).firstOrNull;
          return ListView(padding: const EdgeInsets.all(16), children: [
            TextField(controller: _name, decoration: InputDecoration(labelText: tr(lang, 'الاسم', 'Name'), border: const OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: tr(lang, 'الموبايل', 'Mobile'), hintText: '01xxxxxxxxx', border: const OutlineInputBorder())),
            SectionTitle(tr(lang, 'الباقة', 'Plan')),
            RadioGroup<String?>(
              groupValue: _planId,
              onChanged: (v) => setState(() {
                _planId = v;
                _paid.text = plans.where((p) => p.id == v).firstOrNull?.price.toStringAsFixed(0) ?? '';
              }),
              child: Column(children: [
                RadioListTile<String?>(value: null, title: Text(tr(lang, 'من غير باقة دلوقتي', 'No plan for now'))),
                for (final p in plans)
                  RadioListTile<String?>(
                    value: p.id,
                    title: Text(p.name(lang)),
                    subtitle: Text('${money(p.price, widget.gym.currency)} · ${tr(lang, '${p.durationDays} يوم', '${p.durationDays} days')}${p.visitLimit != null ? ' · ${tr(lang, '${p.visitLimit} زيارة', '${p.visitLimit} visits')}' : ''}'),
                  ),
              ]),
            ),
            if (plan != null) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _paid,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: tr(lang, 'المدفوع', 'Paid now'), helperText: tr(lang, 'لو أقل من السعر، الاشتراك يبدأ لما يكمّل', 'If less than the price, it starts once paid in full'), border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'cash', label: Text(tr(lang, 'كاش', 'Cash'))),
                  ButtonSegment(value: 'card', label: Text(tr(lang, 'فيزا', 'Card'))),
                  ButtonSegment(value: 'wallet', label: Text(tr(lang, 'محفظة', 'Wallet'))),
                ],
                selected: {_method},
                onSelectionChanged: (s) => setState(() => _method = s.first),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(onPressed: _busy ? null : () => _save(plans), child: Text(tr(lang, 'حفظ', 'Save'))),
          ]);
        },
      ),
    );
  }
}

// ------------------------------------------------------------- check-in
class _Scan extends ConsumerStatefulWidget {
  const _Scan({required this.gym, required this.active});
  final GymInfo gym;
  final bool active;
  @override
  ConsumerState<_Scan> createState() => _ScanState();
}

class _ScanState extends ConsumerState<_Scan> {
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates, autoStart: false);
  String? _branchId;
  bool _busy = false;
  CheckInResult? _result;
  String? _lastRaw;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void didUpdateWidget(_Scan old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active && _result == null) _controller.start();
    if (!widget.active && old.active) _controller.stop();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit(String code) async {
    if (_branchId == null || _busy) return;
    setState(() => _busy = true);
    try {
      final r = CheckInResult(await ref.read(apiProvider).post('/gyms/${widget.gym.id}/check-ins', {
        'branchId': _branchId,
        'code': code,
        'device': {'platform': 'staff_app'},
      }) as Map<String, dynamic>);
      r.ok ? HapticFeedback.heavyImpact() : HapticFeedback.vibrate();
      await _controller.stop();
      if (mounted) setState(() => _result = r);
      ref.invalidate(gymReportProvider(widget.gym.id));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onDetect(BarcodeCapture capture) {
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    if (raw == _lastRaw && DateTime.now().difference(_lastAt).inSeconds < 5) return;
    _lastRaw = raw;
    _lastAt = DateTime.now();
    _submit(raw);
  }

  Future<void> _typeCode() async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'كود العضو', 'Member code')),
        content: TextField(controller: ctl, textCapitalization: TextCapitalization.characters, maxLength: 8, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'دخول', 'Check in'))),
        ],
      ),
    );
    ctl.dispose();
    if (code != null && code.isNotEmpty) await _submit(code);
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(branchesProvider(widget.gym.id)),
      builder: (branches) {
        _branchId ??= branches.firstOrNull?.id;
        if (_result != null) {
          return CheckInResultView(
            result: _result!,
            onDone: () {
              setState(() => _result = null);
              if (widget.active) _controller.start();
            },
          );
        }
        return Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _branchId,
                  decoration: InputDecoration(labelText: tr(lang, 'الفرع', 'Branch'), border: const OutlineInputBorder()),
                  items: [for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name))],
                  onChanged: (v) => setState(() => _branchId = v),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(onPressed: _typeCode, icon: const Icon(Icons.keyboard), label: Text(tr(lang, 'اكتب كود', 'Type code'))),
            ]),
          ),
          Expanded(
            child: Stack(children: [
              MobileScanner(controller: _controller, onDetect: _onDetect),
              if (_busy) const Center(child: CircularProgressIndicator()),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr(lang, 'وجّه الكاميرا على كود العضو', "Point the camera at the member's code"), style: const TextStyle(color: Colors.white)),
                ),
              ),
            ]),
          ),
        ]);
      },
    );
  }
}

// ---------------------------------------------------------------- plans
class _Plans extends ConsumerWidget {
  const _Plans({required this.gym});
  final GymInfo gym;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ar = TextEditingController(), en = TextEditingController(), days = TextEditingController(text: '30'), price = TextEditingController(),
        freeze = TextEditingController(text: '0'), visits = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'باقة جديدة', 'New plan')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: ar, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالعربي', 'Arabic name'))),
            TextField(controller: en, decoration: InputDecoration(labelText: tr(lang, 'الاسم بالإنجليزي', 'English name'))),
            TextField(controller: days, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'المدة (أيام)', 'Duration (days)'))),
            TextField(controller: price, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'السعر', 'Price'))),
            TextField(controller: freeze, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'أيام التجميد المسموحة', 'Freeze days allowed'))),
            TextField(controller: visits, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الزيارات (اختياري)', 'Visit limit (optional)'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'حفظ', 'Save'))),
        ],
      ),
    );
    if (ok == true) {
      try {
        await ref.read(apiProvider).post('/gyms/${gym.id}/plans', {
          'nameAr': ar.text.trim(),
          'nameEn': en.text.trim().isEmpty ? ar.text.trim() : en.text.trim(),
          'durationDays': int.tryParse(days.text) ?? 30,
          'price': double.tryParse(price.text) ?? 0,
          'maxFreezeDays': int.tryParse(freeze.text) ?? 0,
          'visitLimit': int.tryParse(visits.text),
        });
        ref.invalidate(plansProvider(gym.id));
      } catch (e) {
        if (context.mounted) showError(context, ref, e);
      }
    }
    for (final c in [ar, en, days, price, freeze, visits]) {
      c.dispose();
    }
  }

  Future<void> _toggleOnline(BuildContext context, WidgetRef ref, Plan p) async {
    final lang = ref.read(langProvider);
    final on = await showDialog<bool>(
      context: context,
      builder: (c) => SimpleDialog(title: Text(p.name(lang)), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'اعرضها للأعضاء يشتروها من الأبلكيشن', 'Let members buy it in the app'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'من الريسبشن بس', 'Front desk only'))),
      ]),
    );
    if (on == null || on == p.sellOnline) return;
    try {
      await ref.read(apiProvider).patch('/gyms/${gym.id}/plans/${p.id}', {'sellOnline': on});
      ref.invalidate(plansProvider(gym.id));
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton(heroTag: null, onPressed: () => _add(context, ref), child: const Icon(Icons.add)),
      body: AsyncView(
        ref.watch(plansProvider(gym.id)),
        builder: (plans) => ListView(padding: const EdgeInsets.all(16), children: [
          if (plans.isEmpty) Text(tr(lang, 'اعمل أول باقة', 'Create your first plan')),
          for (final p in plans)
            Card(
              child: ListTile(
                title: Text(p.name(lang)),
                subtitle: Text([
                  tr(lang, '${p.durationDays} يوم', '${p.durationDays} days'),
                  if (p.maxFreezeDays > 0) tr(lang, 'تجميد ${p.maxFreezeDays} يوم', '${p.maxFreezeDays} freeze days'),
                  if (p.visitLimit != null) tr(lang, '${p.visitLimit} زيارة', '${p.visitLimit} visits'),
                  if (p.sellOnline) tr(lang, 'بتتباع أونلاين', 'Sold online'),
                ].join(' · ')),
                trailing: Text(money(p.price, gym.currency), style: Theme.of(context).textTheme.titleMedium),
                onTap: () => _toggleOnline(context, ref, p),
              ),
            ),
        ]),
      ),
    );
  }
}
