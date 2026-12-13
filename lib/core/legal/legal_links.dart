import 'package:firebase_core/firebase_core.dart';
import 'package:url_launcher/url_launcher.dart';

/// Privacy policy and terms are served by Firebase Hosting from `hosting/`
/// (`firebase deploy --only hosting`), at `https://<projectId>.web.app`.
/// Set LEGAL_BASE_URL with --dart-define to use your own domain instead.
class LegalLinks {
  static const _override = String.fromEnvironment('LEGAL_BASE_URL');

  static String get baseUrl =>
      _override.isNotEmpty ? _override : 'https://${Firebase.app().options.projectId}.web.app';

  static Uri get privacy => Uri.parse('$baseUrl/privacy.html');
  static Uri get terms => Uri.parse('$baseUrl/terms.html');

  static Future<void> open(Uri uri) => launchUrl(uri, mode: LaunchMode.inAppBrowserView);
}
