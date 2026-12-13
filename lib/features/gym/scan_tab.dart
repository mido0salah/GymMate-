import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../app/providers.dart';
import '../../core/models/gym.dart';
import '../../core/services/gym_repository.dart';

/// Reception check-in: scan a member's QR to record attendance.
class ScanTab extends ConsumerStatefulWidget {
  const ScanTab({super.key, required this.gym, required this.active});
  final Gym gym;

  /// Camera only runs while this tab is visible.
  final bool active;

  @override
  ConsumerState<ScanTab> createState() => _ScanTabState();
}

class _ScanTabState extends ConsumerState<ScanTab> {
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);
  bool _busy = false;
  String? _lastRaw;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);
  (CheckInResult, Member?)? _result;

  @override
  void didUpdateWidget(ScanTab old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _controller.start();
    if (!widget.active && old.active) _controller.stop();
  }

  @override
  void initState() {
    super.initState();
    if (!widget.active) WidgetsBinding.instance.addPostFrameCallback((_) => _controller.stop());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null || _busy) return;
    // Ignore the same code for a few seconds while it stays in front of the camera.
    if (raw == _lastRaw && DateTime.now().difference(_lastAt).inSeconds < 5) return;
    _busy = true;
    _lastRaw = raw;
    _lastAt = DateTime.now();
    try {
      final qr = MemberQr.tryParse(raw);
      final res = qr == null
          ? (CheckInResult.invalid, null)
          : await ref.read(gymRepoProvider).checkIn(qr, widget.gym.id);
      HapticFeedback.mediumImpact();
      if (mounted) setState(() => _result = res);
    } catch (_) {
      if (mounted) setState(() => _result = (CheckInResult.invalid, null));
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final r = _result;
    final (color, icon, text) = switch (r?.$1) {
      CheckInResult.ok => (Colors.green, Icons.check_circle, s.checkInOk),
      CheckInResult.alreadyToday => (Colors.blueGrey, Icons.info, s.checkInAlready),
      CheckInResult.expired => (Colors.red, Icons.block, s.checkInExpired),
      CheckInResult.invalid => (Colors.red, Icons.error, s.checkInInvalid),
      null => (Colors.black54, Icons.qr_code_scanner, s.pointCamera),
    };
    return Stack(children: [
      MobileScanner(controller: _controller, onDetect: _onDetect),
      Positioned(
        left: 16,
        right: 16,
        bottom: 16,
        child: Card(
          color: color,
          child: ListTile(
            leading: Icon(icon, color: Colors.white, size: 36),
            title: Text(r?.$2?.name ?? text, style: const TextStyle(color: Colors.white, fontSize: 20)),
            subtitle: r?.$2 != null ? Text(text, style: const TextStyle(color: Colors.white)) : null,
          ),
        ),
      ),
    ]);
  }
}
