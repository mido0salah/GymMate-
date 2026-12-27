import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:health/health.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Health Connect on Android: read weight, body fat and steps, only after the
// member turns it on. Weight and body fat go into their GymMate measurements
// (never over what they typed); steps stay on the phone and are only shown.

enum HealthStatus { unsupported, notInstalled, ready }

class HealthReading {
  const HealthReading(this.date, {this.weightKg, this.bodyFatPct});
  final String date;
  final double? weightKg, bodyFatPct;
  Map<String, Object?> toJson() => {'date': date, 'weightKg': weightKg, 'bodyFatPct': bodyFatPct};
}

/// What the app needs from the phone's health store; swapped out in tests.
abstract class HealthSource {
  Future<HealthStatus> status();
  Future<void> install();
  Future<bool> authorize();
  Future<List<HealthReading>> readings(DateTime from, DateTime to);
  Future<int> stepsToday();
}

String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// One value per day: the latest reading of each kind that day.
List<HealthReading> latestPerDay(Iterable<({DateTime at, double? weightKg, double? bodyFatPct})> points) {
  final sorted = points.toList()..sort((a, b) => a.at.compareTo(b.at));
  final byDay = <String, ({double? w, double? f})>{};
  for (final p in sorted) {
    final k = ymd(p.at);
    final prev = byDay[k];
    byDay[k] = (w: p.weightKg ?? prev?.w, f: p.bodyFatPct ?? prev?.f);
  }
  final days = byDay.keys.toList()..sort();
  return [
    for (final d in days)
      if ((byDay[d]!.w != null && byDay[d]!.w! >= 25 && byDay[d]!.w! <= 350) || (byDay[d]!.f != null && byDay[d]!.f! >= 2 && byDay[d]!.f! <= 70))
        HealthReading(
          d,
          weightKg: byDay[d]!.w != null && byDay[d]!.w! >= 25 && byDay[d]!.w! <= 350 ? double.parse(byDay[d]!.w!.toStringAsFixed(2)) : null,
          bodyFatPct: byDay[d]!.f != null && byDay[d]!.f! >= 2 && byDay[d]!.f! <= 70 ? double.parse(byDay[d]!.f!.toStringAsFixed(1)) : null,
        ),
  ];
}

class HealthConnectSource implements HealthSource {
  final _h = Health();
  bool _configured = false;
  static const _types = [HealthDataType.WEIGHT, HealthDataType.BODY_FAT_PERCENTAGE, HealthDataType.STEPS];

  Future<void> _init() async {
    if (_configured) return;
    await _h.configure();
    _configured = true;
  }

  @override
  Future<HealthStatus> status() async {
    if (kIsWeb || !Platform.isAndroid) return HealthStatus.unsupported;
    await _init();
    final s = await _h.getHealthConnectSdkStatus();
    return s == HealthConnectSdkStatus.sdkAvailable ? HealthStatus.ready : HealthStatus.notInstalled;
  }

  @override
  Future<void> install() async {
    await _init();
    await _h.installHealthConnect();
  }

  @override
  Future<bool> authorize() async {
    await _init();
    return _h.requestAuthorization(_types, permissions: [for (final _ in _types) HealthDataAccess.READ]);
  }

  @override
  Future<List<HealthReading>> readings(DateTime from, DateTime to) async {
    await _init();
    final points = await _h.getHealthDataFromTypes(types: const [HealthDataType.WEIGHT, HealthDataType.BODY_FAT_PERCENTAGE], startTime: from, endTime: to);
    return latestPerDay([
      for (final p in points)
        if (p.value is NumericHealthValue)
          (
            at: p.dateFrom,
            weightKg: p.type == HealthDataType.WEIGHT ? (p.value as NumericHealthValue).numericValue.toDouble() : null,
            bodyFatPct: p.type == HealthDataType.BODY_FAT_PERCENTAGE ? _pct((p.value as NumericHealthValue).numericValue.toDouble()) : null,
          ),
    ]);
  }

  // Some sources store a fraction (0.24), others a percent (24).
  static double _pct(double v) => v <= 1 ? v * 100 : v;

  @override
  Future<int> stepsToday() async {
    await _init();
    final now = DateTime.now();
    return _h.getTotalStepsInInterval(DateTime(now.year, now.month, now.day), now);
  }
}

final healthSourceProvider = Provider<HealthSource>((ref) => HealthConnectSource());

const _prefOn = 'health.connected';
const _prefLast = 'health.lastSync';

class HealthState {
  const HealthState({required this.status, required this.connected, this.steps, this.lastSync, this.lastResult});
  final HealthStatus status;
  final bool connected;
  final int? steps;
  final DateTime? lastSync;
  final Map<String, dynamic>? lastResult;
}

class HealthController extends AsyncNotifier<HealthState> {
  HealthSource get _src => ref.read(healthSourceProvider);

  @override
  Future<HealthState> build() async {
    final status = await _src.status();
    final prefs = await SharedPreferences.getInstance();
    final on = prefs.getBool(_prefOn) ?? false;
    final lastMs = prefs.getInt(_prefLast);
    final last = lastMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastMs);
    if (status != HealthStatus.ready || !on) return HealthState(status: status, connected: false, lastSync: last);
    // Sync at most every 6 hours on its own; the member can always sync by hand.
    Map<String, dynamic>? result;
    if (last == null || DateTime.now().difference(last) > const Duration(hours: 6)) result = await _sync(prefs);
    final steps = await _safeSteps();
    return HealthState(status: status, connected: true, steps: steps, lastSync: result != null ? DateTime.now() : last, lastResult: result);
  }

  Future<int?> _safeSteps() async {
    try {
      return await _src.stepsToday();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _sync(SharedPreferences prefs) async {
    final now = DateTime.now();
    final items = await _src.readings(now.subtract(const Duration(days: 30)), now);
    Map<String, dynamic>? r;
    if (items.isNotEmpty) {
      r = await ref.read(apiProvider).post('/me/measurements/import', {
        'source': 'health_connect',
        'items': [for (final i in items) i.toJson()],
      }) as Map<String, dynamic>;
      ref.invalidate(measurementsProvider(null));
    }
    await prefs.setInt(_prefLast, now.millisecondsSinceEpoch);
    return r ?? {'added': 0, 'filled': 0, 'skipped': 0};
  }

  Future<void> connect() async {
    if (!await _src.authorize()) throw const HealthDenied();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefOn, true);
    final r = await _sync(prefs);
    state = AsyncData(HealthState(status: HealthStatus.ready, connected: true, steps: await _safeSteps(), lastSync: DateTime.now(), lastResult: r));
  }

  Future<void> syncNow() async {
    final prefs = await SharedPreferences.getInstance();
    final r = await _sync(prefs);
    state = AsyncData(HealthState(status: HealthStatus.ready, connected: true, steps: await _safeSteps(), lastSync: DateTime.now(), lastResult: r));
  }

  Future<void> disconnect() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefOn, false);
    state = AsyncData(HealthState(status: state.value?.status ?? HealthStatus.ready, connected: false));
  }
}

class HealthDenied implements Exception {
  const HealthDenied();
}

final healthProvider = AsyncNotifierProvider<HealthController, HealthState>(HealthController.new);

/// On the member's own progress screen. Hidden where Health Connect can't work.
class HealthConnectCard extends ConsumerWidget {
  const HealthConnectCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final s = ref.watch(healthProvider).value;
    if (s == null || s.status == HealthStatus.unsupported) return const SizedBox.shrink();
    final c = ref.read(healthProvider.notifier);
    Future<void> run(Future<void> Function() f) async {
      try {
        await f();
      } on HealthDenied {
        if (context.mounted) toast(context, tr(lang, 'مفيش إذن. تقدر تديه من إعدادات Health Connect.', 'No permission given. You can allow it in Health Connect settings.'));
      } catch (e) {
        if (context.mounted) showError(context, ref, e);
      }
    }

    final r = s.lastResult;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.favorite_outline),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Health Connect', style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                if (s.connected) TextButton(onPressed: () => run(c.disconnect), child: Text(tr(lang, 'إيقاف', 'Turn off'))),
              ],
            ),
            if (s.status == HealthStatus.notInstalled) ...[
              Text(
                tr(lang, 'نزّل Health Connect عشان وزنك وخطواتك من الساعة أو الميزان يوصلوا هنا لوحدهم.', 'Install Health Connect so weight and steps from your watch or scale come in on their own.'),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(onPressed: () => run(ref.read(healthSourceProvider).install), child: Text(tr(lang, 'نزّل Health Connect', 'Install Health Connect'))),
              ),
            ] else if (!s.connected) ...[
              Text(
                tr(
                  lang,
                  'GymMate هيقرا وزنك ونسبة الدهون وخطواتك بس، ومش هيكتب حاجة. الوزن والدهون بيتضافوا لقياساتك من غير ما يغيّروا اللي كتبته بإيدك، والخطوات بتفضل على تليفونك.',
                  'GymMate only reads your weight, body fat and steps, and writes nothing. Weight and body fat are added to your measurements without changing what you typed; steps stay on your phone.',
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton(onPressed: () => run(c.connect), child: Text(tr(lang, 'اربط', 'Connect'))),
              ),
            ] else ...[
              if (s.steps != null) Text(tr(lang, 'خطوات النهارده: ${s.steps}', 'Steps today: ${s.steps}'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              if (r != null)
                Text(
                  tr(lang, 'آخر مزامنة: ${r['added']} يوم جديد، و${r['filled']} يوم اتكمّل', 'Last sync: ${r['added']} new days, ${r['filled']} days filled in'),
                  style: const TextStyle(fontSize: 13, color: GM.muted),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(onPressed: () => run(c.syncNow), icon: const Icon(Icons.sync), label: Text(tr(lang, 'زامن دلوقتي', 'Sync now'))),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
