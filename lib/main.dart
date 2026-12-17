import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'platform/api/api_client.dart' show appVersion;
import 'platform/platform_app.dart';
import 'platform/push.dart';

/// Crash reports go to Sentry when the build has a DSN:
/// --dart-define=SENTRY_DSN=https://...@sentry.io/...
const _sentryDsn = String.fromEnvironment('SENTRY_DSN');
const _environment = String.fromEnvironment('APP_ENV', defaultValue: 'production');

/// GymMate on the GymMate API.
///
///   flutter run
///
/// Optionally pre-fill the server: --dart-define=API_URL=http://192.168.1.20:8080
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  await Push.init();
  void run() => runApp(ProviderScope(overrides: platformOverrides, child: const PlatformApp()));
  if (_sentryDsn.isEmpty) return run();
  await SentryFlutter.init(
    (o) {
      o.dsn = _sentryDsn;
      o.environment = _environment;
      o.release = 'gymmate@$appVersion';
      // No names, emails or IP addresses in crash reports (see the privacy policy).
      o.sendDefaultPii = false;
      o.tracesSampleRate = 0.1;
    },
    appRunner: run,
  );
}
