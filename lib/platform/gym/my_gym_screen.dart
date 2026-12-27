import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import '../payments/payments.dart';
import 'classes.dart';
import 'pos.dart';
import 'rewards.dart';

String membershipStatusName(String s, String lang) => switch (s) {
      'active' => tr(lang, 'ساري', 'Active'),
      'pending' => tr(lang, 'لسه مبدأش', 'Not started'),
      'frozen' => tr(lang, 'متجمّد', 'Frozen'),
      'expired' => tr(lang, 'منتهي', 'Expired'),
      'cancelled' => tr(lang, 'ملغي', 'Cancelled'),
      'suspended' => tr(lang, 'موقوف', 'Suspended'),
      _ => s,
    };

Color membershipStatusColor(String s, ColorScheme c) => switch (s) {
      'active' => Colors.green,
      'pending' || 'frozen' => Colors.orange,
      _ => c.error,
    };

/// The member's gym: membership, entry QR, scan the branch code, link a code.
class MyGymScreen extends ConsumerWidget {
  const MyGymScreen({super.key});

  Future<void> _join(BuildContext context, WidgetRef ref) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'اربط اشتراكك', 'Link your membership')),
        content: TextField(
          controller: ctl,
          textCapitalization: TextCapitalization.characters,
          maxLength: 8,
          decoration: InputDecoration(labelText: tr(lang, 'الكود من الريسبشن', 'Code from the front desk')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'اربط', 'Link'))),
        ],
      ),
    );
    ctl.dispose();
    if (code == null || code.isEmpty) return;
    try {
      await ref.read(apiProvider).post('/me/gyms/join', {'code': code});
      ref.invalidate(myGymsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الجيم بتاعي', 'My gym'))),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(myGymsProvider);
          await ref.read(myGymsProvider.future);
        },
        child: AsyncView(
          ref.watch(myGymsProvider),
          onRetry: () => ref.invalidate(myGymsProvider),
          builder: (gyms) => ListView(padding: const EdgeInsets.all(16), children: [
            if (gyms.isEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(tr(lang, 'لو مشترك في جيم بيستخدم GymMate، خد الكود من الريسبشن واربطه هنا.', 'If your gym uses GymMate, get your code from the front desk and link it here.')),
              ),
            for (final g in gyms) _GymCard(gym: g),
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: () => _join(context, ref), icon: const Icon(Icons.link), label: Text(tr(lang, 'اربط اشتراك بكود', 'Link a membership with a code'))),
          ]),
        ),
      ),
    );
  }
}

class _GymCard extends ConsumerWidget {
  const _GymCard({required this.gym});
  final MyGym gym;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final m = gym.current;
    final brand = hexColor(gym.brandColor);
    return Card(
      shape: brand == null ? null : RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: brand, width: 1.5)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            if (gym.logoUrl != null) ...[
              CircleAvatar(radius: 22, backgroundColor: (brand ?? theme.colorScheme.primary).withValues(alpha: 0.2), foregroundImage: NetworkImage(gym.logoUrl!)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(gym.gymName, style: theme.textTheme.titleLarge),
                if (gym.tagline.isNotEmpty) Text(gym.tagline, style: TextStyle(color: brand ?? theme.colorScheme.primary)),
              ]),
            ),
          ]),
          const SizedBox(height: 8),
          if (m == null)
            Text(tr(lang, 'مفيش اشتراك.', 'No membership.'))
          else ...[
            Row(children: [
              Expanded(child: Text(m.planName(lang), style: theme.textTheme.titleMedium)),
              Chip(
                label: Text(membershipStatusName(m.status, lang)),
                backgroundColor: membershipStatusColor(m.status, theme.colorScheme).withValues(alpha: 0.2),
              ),
            ]),
            Text(tr(lang, 'من ${m.startsOn} لحد ${m.endsOn}', '${m.startsOn} → ${m.endsOn}')),
            if (m.status == 'active') Text(tr(lang, 'فاضل ${m.daysLeft} يوم', '${m.daysLeft} days left'), style: theme.textTheme.titleMedium),
            if (m.status == 'frozen' && m.freezeUntil != null) Text(tr(lang, 'متجمّد لحد ${m.freezeUntil}', 'Frozen until ${m.freezeUntil}')),
            if (m.visitLimit != null) Text(tr(lang, 'الزيارات: ${m.visitsUsed} من ${m.visitLimit}', 'Visits: ${m.visitsUsed} of ${m.visitLimit}')),
          ],
          if (gym.upcoming != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(tr(lang, 'التجديد: ${gym.upcoming!.planName(lang)} يبدأ ${gym.upcoming!.startsOn}', 'Renewal: ${gym.upcoming!.planName(lang)} starts ${gym.upcoming!.startsOn}')),
            ),
          Text(tr(lang, 'زيارات الشهر ده: ${gym.visitsThisMonth}', 'Visits this month: ${gym.visitsThisMonth}')),
          MyGymExtras(gym: gym),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MemberQrScreen(gym: gym))),
                icon: const Icon(Icons.qr_code_2),
                label: Text(tr(lang, 'كود الدخول', 'Entry QR')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ScanBranchScreen())),
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(tr(lang, 'امسح كود الجيم', 'Scan gym code')),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MyRewardsScreen(gym: gym))),
            icon: const Icon(Icons.stars_outlined),
            label: Text(tr(lang, 'نقاطي وادعي صاحبك', 'My points and invite a friend')),
          ),
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlinePlansSheet(gymId: gym.gymId, gymName: gym.gymName))),
            icon: const Icon(Icons.payments_outlined),
            label: Text(tr(lang, 'جدّد أو اشترك أونلاين', 'Renew or buy online')),
          ),
        ]),
      ),
    );
  }
}

/// Full-screen entry QR. It changes every 30 seconds, so a screenshot can't be shared.
class MemberQrScreen extends ConsumerStatefulWidget {
  const MemberQrScreen({super.key, required this.gym});
  final MyGym gym;
  @override
  ConsumerState<MemberQrScreen> createState() => _MemberQrScreenState();
}

class _MemberQrScreenState extends ConsumerState<MemberQrScreen> {
  String? _token;
  Object? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 25), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final r = await ref.read(apiProvider).get('/me/gyms/${widget.gym.memberId}/qr') as Map;
      if (mounted) setState(() => (_token = r['token'] as String, _error = null));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final m = widget.gym.current;
    return Scaffold(
      appBar: AppBar(title: Text(widget.gym.gymName)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_token != null)
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(16),
                child: QrImageView(data: _token!, size: 260, backgroundColor: Colors.white),
              )
            else if (_error != null)
              Text(errorText(_error!, lang))
            else
              const CircularProgressIndicator(),
            const SizedBox(height: 16),
            if (m != null) Text('${m.planName(lang)} · ${membershipStatusName(m.status, lang)}', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(tr(lang, 'ورّي الكود ده للريسبشن. بيتغيّر كل شوية عشان محدش ياخده.', 'Show this at the desk. It keeps changing so it can’t be shared.'), textAlign: TextAlign.center),
          ]),
        ),
      ),
    );
  }
}

/// Scan the QR poster at the branch entrance to check yourself in.
class ScanBranchScreen extends ConsumerStatefulWidget {
  const ScanBranchScreen({super.key, this.path = '/me/check-in'});

  /// `/me/check-in` for a gym membership, `/me/pass/check-in` for GymMate Pass.
  final String path;
  @override
  ConsumerState<ScanBranchScreen> createState() => _ScanBranchScreenState();
}

class _ScanBranchScreenState extends ConsumerState<ScanBranchScreen> {
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);
  bool _busy = false;
  CheckInResult? _result;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<Position?> _position() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
      return await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 10)));
    } catch (_) {
      return null;
    }
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null || _busy || !raw.startsWith('GMB1.')) return;
    setState(() => _busy = true);
    final platform = Theme.of(context).platform.name;
    await _controller.stop();
    try {
      final pos = await _position();
      final r = CheckInResult(await ref.read(apiProvider).post(widget.path, {
        'code': raw,
        if (pos != null) 'latitude': pos.latitude,
        if (pos != null) 'longitude': pos.longitude,
        if (pos != null) 'accuracyM': pos.accuracy,
        'device': {'platform': platform},
      }) as Map<String, dynamic>);
      if (r.ok) HapticFeedback.heavyImpact();
      ref.invalidate(myGymsProvider);
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) showError(context, ref, e);
      await _controller.start();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'امسح كود الجيم', 'Scan the gym code'))),
      body: r != null
          ? CheckInResultView(result: r, onDone: () => Navigator.of(context).pop())
          : Stack(children: [
              MobileScanner(controller: _controller, onDetect: _onDetect),
              if (_busy) const Center(child: CircularProgressIndicator()),
            ]),
    );
  }
}

String checkInResultText(String r, String lang) => switch (r) {
      'ok' => tr(lang, 'أهلاً بيك! اتسجل دخولك ✅', 'Welcome! You’re checked in ✅'),
      'duplicate' => tr(lang, 'انت متسجل دخول من شوية', 'Already checked in a moment ago'),
      'no_membership' => tr(lang, 'مفيش اشتراك', 'No membership'),
      'expired' => tr(lang, 'الاشتراك منتهي', 'Membership expired'),
      'frozen' => tr(lang, 'الاشتراك متجمّد', 'Membership is frozen'),
      'suspended' => tr(lang, 'الاشتراك موقوف', 'Membership suspended'),
      'not_started' => tr(lang, 'الاشتراك لسه مبدأش', 'Membership hasn’t started'),
      'visit_limit' => tr(lang, 'الزيارات خلصت', 'No visits left'),
      'invalid_code' => tr(lang, 'الكود مش صحيح أو قديم', 'Invalid or old code'),
      'too_far' => tr(lang, 'لازم تكون في الجيم وتسمح بالموقع', 'You need to be at the gym with location on'),
      'no_credits' => tr(lang, 'الكريدت مش كفاية', 'Not enough credits'),
      'outside_hours' => tr(lang, 'الجيم مش بيستقبل الباس في الوقت ده', "The gym doesn't take pass visits at this hour"),
      'closed_today' => tr(lang, 'الجيم مقفول للباس النهارده', 'The gym is closed to the pass today'),
      'full' => tr(lang, 'أماكن الباس النهارده خلصت', "Today's pass spots are taken"),
      'banned' => tr(lang, 'ممنوع من الدخول', 'Entry not allowed'),
      _ => r,
    };

class CheckInResultView extends ConsumerWidget {
  const CheckInResultView({super.key, required this.result, required this.onDone});
  final CheckInResult result;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final m = result.membership;
    final color = result.ok ? Colors.green : (result.result == 'duplicate' ? Colors.orange : Theme.of(context).colorScheme.error);
    return Container(
      color: color.withValues(alpha: 0.15),
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (result.photoUrl != null) ...[
          // The desk checks the face matches the QR.
          Container(
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color, width: 4)),
            child: ClipOval(
              child: Image.network(result.photoUrl!, width: 160, height: 160, fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => SizedBox(width: 160, height: 160, child: Icon(Icons.person, size: 96, color: color))),
            ),
          ),
          const SizedBox(height: 8),
          Icon(result.ok ? Icons.check_circle : Icons.cancel, color: color, size: 40),
        ] else
          Icon(result.ok ? Icons.check_circle : Icons.cancel, color: color, size: 96),
        const SizedBox(height: 16),
        Text(checkInResultText(result.result, lang), textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
        if (result.memberName != null) Text(result.memberName!, style: Theme.of(context).textTheme.titleLarge),
        if (m != null)
          Text(
            [
              tr(lang, 'لحد ${m['endsOn']}', 'until ${m['endsOn']}'),
              if (m['status'] == 'active') tr(lang, 'فاضل ${m['daysLeft']} يوم', '${m['daysLeft']} days left'),
              if (m['visitsLeft'] != null) tr(lang, '${m['visitsLeft']} زيارة', '${m['visitsLeft']} visits left'),
            ].join(' · '),
          ),
        if (result.creditsLeft != null) Text(tr(lang, 'GymMate Pass · فاضلك ${result.creditsLeft} كريدت', 'GymMate Pass · ${result.creditsLeft} credits left')),
        const SizedBox(height: 24),
        FilledButton(onPressed: onDone, child: Text(tr(lang, 'تمام', 'OK'))),
      ]),
    );
  }
}

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(lang, 'الإشعارات', 'Notifications')),
        actions: [
          TextButton(
            onPressed: () async {
              await ref.read(apiProvider).post('/me/notifications/read');
              ref.invalidate(notificationsProvider);
            },
            child: Text(tr(lang, 'قريت الكل', 'Mark all read')),
          ),
        ],
      ),
      body: AsyncView(
        ref.watch(notificationsProvider),
        builder: (d) => d.$1.isEmpty
            ? Center(child: Text(tr(lang, 'مفيش إشعارات', 'No notifications')))
            : ListView(children: [
                for (final n in d.$1)
                  ListTile(
                    leading: Icon(n.read ? Icons.notifications_none : Icons.notifications_active),
                    title: Text(n.title, style: TextStyle(fontWeight: n.read ? FontWeight.normal : FontWeight.bold)),
                    subtitle: Text(n.body),
                  ),
              ]),
      ),
    );
  }
}
