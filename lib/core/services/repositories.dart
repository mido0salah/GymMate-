import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/user_profile.dart';
import '../models/workout_session.dart';

class AuthRepository {
  AuthRepository(this._auth);
  final FirebaseAuth _auth;

  Stream<User?> authChanges() => _auth.authStateChanges();
  User? get currentUser => _auth.currentUser;

  Future<void> signIn(String email, String password) =>
      _auth.signInWithEmailAndPassword(email: email.trim(), password: password);

  Future<void> signUp(String email, String password) =>
      _auth.createUserWithEmailAndPassword(email: email.trim(), password: password);

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email: email.trim());

  Future<void> signOut() => _auth.signOut();
}

class UserRepository {
  UserRepository(this._db, this._functions);
  final FirebaseFirestore _db;
  final FirebaseFunctions _functions;

  DocumentReference<Map<String, dynamic>> _user(String uid) => _db.collection('users').doc(uid);

  Stream<UserProfile?> watchProfile(String uid) => _user(uid)
      .snapshots()
      .map((d) => d.exists && d.data()!.containsKey('name') ? UserProfile.fromMap(uid, d.data()!) : null);

  Future<void> saveProfile(UserProfile p) =>
      _user(p.uid).set({...p.toMap(), 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));

  Future<void> addSession(String uid, WorkoutSession s) =>
      _user(uid).collection('sessions').add(s.toMap());

  Stream<List<WorkoutSession>> watchSessions(String uid, {int limit = 60}) => _user(uid)
      .collection('sessions')
      .orderBy('date', descending: true)
      .limit(limit)
      .snapshots()
      .map((q) => q.docs.map((d) => WorkoutSession.fromMap(d.id, d.data())).toList());

  /// Calls the `generateMealPlan` Cloud Function, which holds the AI API key
  /// server-side. Returns the plan as a map.
  Future<Map<String, dynamic>> generateMealPlan() async {
    final res = await _functions.httpsCallable(
      'generateMealPlan',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 120)),
    ).call<Map<String, dynamic>>();
    return Map<String, dynamic>.from(res.data);
  }

  Stream<Map<String, dynamic>?> watchLatestMealPlan(String uid) => _user(uid)
      .collection('mealPlans')
      .orderBy('createdAt', descending: true)
      .limit(1)
      .snapshots()
      .map((q) => q.docs.isEmpty ? null : q.docs.first.data());

  /// Deletes the account. The `onUserDeleted` Cloud Function wipes their data.
  Future<void> deleteAccount(User user) => user.delete();
}
