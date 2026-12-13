import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

/// Registers this device for push notifications (subscription renewal alerts)
/// and stores its Firebase Installation ID (FID) on the user document, which
/// the backend uses as the send target.
class PushService {
  static StreamSubscription<String>? _sub;

  static Future<void> register(String uid) async {
    try {
      final fm = FirebaseMessaging.instance;
      final settings = await fm.requestPermission();
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;
      final ref = FirebaseFirestore.instance.collection('users').doc(uid);
      await _sub?.cancel();
      _sub = fm.onRegistered.listen(
        (fid) => ref.set({'fcmFids': FieldValue.arrayUnion([fid])}, SetOptions(merge: true)),
      );
      await fm.register();
    } catch (_) {
      // Push is best-effort; never block the app on it.
    }
  }
}
