import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../models/coach.dart';
import '../models/workout_session.dart';

class CoachRepository {
  CoachRepository(this._db, this._functions);
  final FirebaseFirestore _db;
  final FirebaseFunctions _functions;

  CollectionReference<Map<String, dynamic>> get _coaches => _db.collection('coaches');

  // ---- Profiles ----
  Stream<List<CoachProfile>> watchPublishedCoaches() => _coaches
      .where('published', isEqualTo: true)
      .snapshots()
      .map((q) => q.docs.map((d) => CoachProfile.fromMap(d.id, d.data())).toList()
        ..sort((a, b) => b.ratingAvg.compareTo(a.ratingAvg)));

  Stream<CoachProfile?> watchCoach(String uid) =>
      _coaches.doc(uid).snapshots().map((d) => d.exists ? CoachProfile.fromMap(d.id, d.data()!) : null);

  Future<void> saveCoachProfile(CoachProfile p) =>
      _coaches.doc(p.uid).set({...p.toEditableMap(), 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));

  // ---- Packages ----
  Stream<List<CoachPackage>> watchPackages(String coachId, {bool activeOnly = false}) => _coaches
      .doc(coachId)
      .collection('packages')
      .snapshots()
      .map((q) => q.docs
          .map((d) => CoachPackage.fromMap(d.id, d.data()))
          .where((p) => !activeOnly || p.active)
          .toList()
        ..sort((a, b) => a.price.compareTo(b.price)));

  Future<void> savePackage(String coachId, CoachPackage p) {
    final col = _coaches.doc(coachId).collection('packages');
    return p.id.isEmpty ? col.add(p.toMap()) : col.doc(p.id).set(p.toMap());
  }

  // ---- Reviews ----
  Stream<List<Review>> watchReviews(String coachId) => _coaches
      .doc(coachId)
      .collection('reviews')
      .orderBy('createdAt', descending: true)
      .limit(50)
      .snapshots()
      .map((q) => q.docs.map((d) => Review.fromMap(d.id, d.data())).toList());

  Future<void> submitReview(String coachId, String clientUid, String clientName, int rating, String text) =>
      _coaches.doc(coachId).collection('reviews').doc(clientUid).set({
        'clientName': clientName,
        'rating': rating,
        'text': text,
        'createdAt': FieldValue.serverTimestamp(),
      });

  // ---- Subscriptions & payment ----
  Stream<List<CoachSubscription>> watchCoachSubscriptions(String coachId) => _db
      .collection('subscriptions')
      .where('coachId', isEqualTo: coachId)
      .snapshots()
      .map((q) => q.docs.map((d) => CoachSubscription.fromMap(d.id, d.data())).toList());

  Stream<List<CoachSubscription>> watchMySubscriptions(String clientUid) => _db
      .collection('subscriptions')
      .where('clientUid', isEqualTo: clientUid)
      .snapshots()
      .map((q) => q.docs.map((d) => CoachSubscription.fromMap(d.id, d.data())).toList());

  /// Creates a pending subscription and a Paymob payment intention on the
  /// server. Returns the hosted checkout URL to open.
  Future<({String subscriptionId, Uri checkoutUrl})> startCheckout(String coachId, String packageId) async {
    final res = await _functions
        .httpsCallable('createCoachCheckout')
        .call<Map<String, dynamic>>({'coachId': coachId, 'packageId': packageId});
    final data = Map<String, dynamic>.from(res.data);
    return (subscriptionId: data['subscriptionId'] as String, checkoutUrl: Uri.parse(data['checkoutUrl'] as String));
  }

  // ---- Client tracking ----
  Stream<List<WorkoutSession>> watchClientSessions(String clientUid) => _db
      .collection('users')
      .doc(clientUid)
      .collection('sessions')
      .orderBy('date', descending: true)
      .limit(60)
      .snapshots()
      .map((q) => q.docs.map((d) => WorkoutSession.fromMap(d.id, d.data())).toList());

  // ---- Chat ----
  CollectionReference<Map<String, dynamic>> _messages(String chatId) =>
      _db.collection('chats').doc(chatId).collection('messages');

  Stream<List<ChatMessage>> watchMessages(String chatId) => _messages(chatId)
      .orderBy('createdAt', descending: true)
      .limit(200)
      .snapshots()
      .map((q) => q.docs.map((d) => ChatMessage.fromMap(d.id, d.data())).toList());

  Future<void> sendMessage(String chatId, String senderUid, String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final batch = _db.batch()
      ..set(_messages(chatId).doc(), {'senderUid': senderUid, 'text': t, 'createdAt': FieldValue.serverTimestamp()})
      ..update(_db.collection('chats').doc(chatId), {
        'lastMessage': t.length > 120 ? '${t.substring(0, 120)}…' : t,
        'lastSenderUid': senderUid,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    await batch.commit();
  }
}
