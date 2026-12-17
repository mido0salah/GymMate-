import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/api_client.dart';
import 'state.dart';

// Push notifications through Firebase Cloud Messaging. Firebase is used for
// nothing else. The project comes from android/app/google-services.json (or
// ios/Runner/GoogleService-Info.plist) when it's there, otherwise from these
// build values. Without either, the app runs without push.
const _fbApiKey = String.fromEnvironment('FIREBASE_API_KEY');
const _fbAppId = String.fromEnvironment('FIREBASE_APP_ID');
const _fbSenderId = String.fromEnvironment('FIREBASE_SENDER_ID');
const _fbProjectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

class Push {
  static bool _ready = false;
  static String? _fid;

  /// True once Firebase is set up and push can work on this build.
  static bool get ready => _ready;

  /// Call once before runApp. Never throws.
  static Future<void> init() async {
    if (kIsWeb) return;
    try {
      if (Firebase.apps.isEmpty) {
        if (_fbApiKey.isNotEmpty && _fbAppId.isNotEmpty) {
          await Firebase.initializeApp(
            options: const FirebaseOptions(apiKey: _fbApiKey, appId: _fbAppId, messagingSenderId: _fbSenderId, projectId: _fbProjectId),
          );
        } else {
          await Firebase.initializeApp();
        }
      }
      _ready = true;
    } catch (e) {
      debugPrint('Push notifications are off: $e');
    }
  }

  static String get _platform => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  /// Tells the server this device's push address (FID), now and whenever it changes.
  /// Returns a function that stops listening.
  static Future<void Function()> register(ApiClient api, {void Function()? onMessage}) async {
    if (!_ready) return () {};
    final fm = FirebaseMessaging.instance;
    final settings = await fm.requestPermission();
    if (settings.authorizationStatus == AuthorizationStatus.denied) return () {};
    Future<void> send(String token) async {
      try {
        await api.put('/me/devices', {'token': token, 'platform': _platform, 'appVersion': appVersion});
      } catch (e) {
        debugPrint('Could not register for push: $e');
      }
    }

    final subs = [
      // The Firebase installation ID (FID) is this app instance's address for pushes.
      fm.onRegistered.listen((fid) {
        _fid = fid;
        send(fid);
      }),
      // In the foreground the system doesn't show the notification; refresh the in-app list instead.
      FirebaseMessaging.onMessage.listen((_) => onMessage?.call()),
      FirebaseMessaging.onMessageOpenedApp.listen((_) => onMessage?.call()),
    ];
    await fm.register();
    return () {
      for (final s in subs) {
        s.cancel();
      }
    };
  }

  /// On sign-out: stop pushes to this device for the old account.
  static Future<void> unregister(ApiClient api) async {
    if (!_ready) return;
    try {
      final fid = _fid;
      _fid = null;
      if (fid != null) await api.delete('/me/devices', {'token': fid}).timeout(const Duration(seconds: 5));
      await FirebaseMessaging.instance.unregister();
    } catch (_) {
      // Best effort: the server also drops tokens that Firebase reports as gone.
    }
  }
}

/// Watched while signed in: registers this device for push for the current account.
final pushRegistrationProvider = Provider<void>((ref) {
  final session = ref.watch(sessionProvider).value;
  if (session == null || !session.signedIn || !Push.ready) return;
  final api = ref.watch(apiProvider);
  void Function()? stop;
  var disposed = false;
  unawaited(Push.register(api, onMessage: () => ref.invalidate(notificationsProvider)).then((s) {
    if (disposed) {
      s();
    } else {
      stop = s;
    }
  }));
  ref.onDispose(() {
    disposed = true;
    stop?.call();
  });
});
