import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// The desk keeps working when the internet drops: scans are saved on the
// phone with the time they happened, and sent when the connection is back.
// The server checks each one as of that time.

class DeskQueue extends Notifier<List<Map<String, dynamic>>> {
  static const key = 'desk.offline_checkins';
  bool _flushing = false;

  @override
  List<Map<String, dynamic>> build() {
    _load();
    return const [];
  }

  Future<void> _load() async {
    final raw = (await SharedPreferences.getInstance()).getString(key);
    if (raw == null) return;
    try {
      state = [for (final x in jsonDecode(raw) as List) (x as Map).cast<String, dynamic>()];
    } catch (_) {}
  }

  Future<void> _save() async => (await SharedPreferences.getInstance()).setString(key, jsonEncode(state));

  Future<void> add({required String gymId, required String branchId, required String code}) async {
    state = [...state, {'gymId': gymId, 'branchId': branchId, 'code': code, 'at': DateTime.now().toUtc().toIso8601String()}];
    await _save();
  }

  /// Sends what's saved. Stops at the first network failure; drops scans the server refuses.
  /// Returns how many were sent and how many of those were let in.
  Future<({int sent, int ok, int refused})> flush() async {
    if (_flushing || state.isEmpty) return (sent: 0, ok: 0, refused: 0);
    _flushing = true;
    var sent = 0, ok = 0, refused = 0;
    try {
      final api = ref.read(apiProvider);
      for (final s in List.of(state)) {
        try {
          final r = await api.post('/gyms/${s['gymId']}/check-ins', {
            'branchId': s['branchId'], 'code': s['code'], 'offlineAt': s['at'], 'device': {'platform': 'staff_app'},
          }) as Map;
          sent++;
          if (r['result'] == 'ok' || r['result'] == 'duplicate') ok++;
        } on ApiException catch (e) {
          if (e.isNetwork) break;
          refused++;
        }
        state = state.where((x) => !identical(x, s)).toList();
        await _save();
      }
    } finally {
      _flushing = false;
    }
    return (sent: sent, ok: ok, refused: refused);
  }
}

final deskQueueProvider = NotifierProvider<DeskQueue, List<Map<String, dynamic>>>(DeskQueue.new);

/// On the desk while scans are waiting: how many, and a button to send now. Retries every 30 seconds.
class OfflineQueueBanner extends ConsumerStatefulWidget {
  const OfflineQueueBanner({super.key});
  @override
  ConsumerState<OfflineQueueBanner> createState() => _OfflineQueueBannerState();
}

class _OfflineQueueBannerState extends ConsumerState<OfflineQueueBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _flush(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _flush({bool quiet = false}) async {
    if (ref.read(deskQueueProvider).isEmpty) return;
    final lang = ref.read(langProvider);
    final r = await ref.read(deskQueueProvider.notifier).flush();
    if (!mounted) return;
    if (r.sent > 0) {
      toast(context, tr(lang, 'اترفع ${r.sent} دخول كان متسجل من غير نت', 'Sent ${r.sent} check-ins saved offline'));
    } else if (!quiet) {
      toast(context, tr(lang, 'لسه مفيش نت', 'Still offline'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final n = ref.watch(deskQueueProvider).length;
    if (n == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        border: GM.warn,
        child: Row(children: [
          const Icon(Icons.cloud_off_outlined, color: GM.warn),
          const SizedBox(width: 10),
          Expanded(child: Text(tr(lang, '$n دخول متسجل من غير نت، هيترفع لوحده أول ما النت يرجع', '$n check-ins saved offline; they send by themselves when you’re back online'))),
          TextButton(onPressed: _flush, child: Text(tr(lang, 'ارفع', 'Send'))),
        ]),
      ),
    );
  }
}
