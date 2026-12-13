// PLACEHOLDER. Replace this file by running, from the project root:
//
//   dart pub global activate flutterfire_cli
//   flutterfire configure
//
// That command creates the Android/iOS apps in your Firebase project and
// writes the real options here. See README.md.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
        throw UnsupportedError(
          'Firebase is not configured yet. Run `flutterfire configure` (see README.md).',
        );
      default:
        throw UnsupportedError('GymMate supports Android and iOS only.');
    }
  }
}
