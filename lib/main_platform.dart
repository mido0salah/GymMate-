import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';

import 'platform/platform_app.dart';

/// GymMate on the new GymMate API (Postgres backend).
///
///   flutter run -t lib/main_platform.dart
///
/// Optionally pre-fill the server: --dart-define=API_URL=http://192.168.1.20:8080
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  runApp(ProviderScope(overrides: platformOverrides, child: const PlatformApp()));
}
