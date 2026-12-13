import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../models/gym.dart';

enum CheckInResult { ok, alreadyToday, expired, invalid }

class GymRepository {
  GymRepository(this._db, this._functions);
  final FirebaseFirestore _db;
  final FirebaseFunctions _functions;

  CollectionReference<Map<String, dynamic>> get _gyms => _db.collection('gyms');
  CollectionReference<Map<String, dynamic>> _sub(String gymId, String name) => _gyms.doc(gymId).collection(name);

  static String newToken() {
    final r = Random.secure();
    const chars = 'abcdefghijkmnpqrstuvwxyz23456789';
    return List.generate(10, (_) => chars[r.nextInt(chars.length)]).join();
  }

  // ---- Gyms / branches ----
  /// Gyms the user owns or works at as staff.
  Stream<List<Gym>> watchOwnedGyms(String uid) => _gyms
      .where(Filter.or(Filter('ownerUid', isEqualTo: uid), Filter('staffUids', arrayContains: uid)))
      .snapshots()
      .map((q) => q.docs.map((d) => Gym.fromMap(d.id, d.data())).toList()..sort((a, b) => a.name.compareTo(b.name)));

  Future<String> createGym(Gym g) async {
    final ref = await _gyms.add({...g.toMap(), 'createdAt': FieldValue.serverTimestamp()});
    return ref.id;
  }

  // ---- Staff ----
  DocumentReference<Map<String, dynamic>> _staffInvite(String gymId) => _sub(gymId, 'private').doc('staffInvite');

  /// Owner only: the current staff join code (`<gymId>.<token>`), creating one
  /// the first time.
  Future<String> staffCode(String gymId, {bool regenerate = false}) async {
    final ref = _staffInvite(gymId);
    var token = regenerate ? null : (await ref.get()).data()?['token'] as String?;
    if (token == null) {
      token = newToken();
      await ref.set({'token': token});
    }
    return '$gymId.$token';
  }

  Future<void> removeStaff(String gymId, String uid) => _gyms.doc(gymId).update({
        'staffUids': FieldValue.arrayRemove([uid]),
        'staffNames.$uid': FieldValue.delete(),
      });

  /// Joins a gym as staff with the owner's code (validated server-side).
  Future<String> joinAsStaff(String code) async {
    final r = await _functions.httpsCallable('claimStaff').call<Map<String, dynamic>>({'code': code.trim()});
    return r.data['gymId'] as String;
  }

  // ---- Plans ----
  Stream<List<MembershipPlan>> watchPlans(String gymId) => _sub(gymId, 'plans')
      .snapshots()
      .map((q) => q.docs.map((d) => MembershipPlan.fromMap(d.id, d.data())).toList()
        ..sort((a, b) => a.durationDays.compareTo(b.durationDays)));

  Future<void> savePlan(String gymId, MembershipPlan p) =>
      p.id.isEmpty ? _sub(gymId, 'plans').add(p.toMap()) : _sub(gymId, 'plans').doc(p.id).set(p.toMap());

  Future<void> deletePlan(String gymId, String planId) => _sub(gymId, 'plans').doc(planId).delete();

  // ---- Members ----
  Stream<List<Member>> watchMembers(String gymId) => _sub(gymId, 'members')
      .snapshots()
      .map((q) => q.docs.map((d) => Member.fromMap(d.id, d.data())).toList()..sort((a, b) => a.name.compareTo(b.name)));

  Stream<Member?> watchMember(String gymId, String memberId) =>
      _sub(gymId, 'members').doc(memberId).snapshots().map((d) => d.exists ? Member.fromMap(d.id, d.data()!) : null);

  /// Adds a member and records the first payment in one batch.
  Future<Member> addMember(String gymId, {required String name, required String phone, required MembershipPlan plan, DateTime? start}) async {
    final s = start ?? DateTime.now();
    final ref = _sub(gymId, 'members').doc();
    final member = Member(
      id: ref.id,
      name: name,
      phone: phone,
      startDate: s,
      endDate: s.add(Duration(days: plan.durationDays)),
      qrToken: newToken(),
      planName: plan.name,
    );
    final batch = _db.batch()
      ..set(ref, {...member.toMap(), 'createdAt': FieldValue.serverTimestamp()})
      ..set(_sub(gymId, 'payments').doc(), Payment(id: '', memberId: ref.id, memberName: name, amount: plan.price, date: DateTime.now(), planName: plan.name).toMap());
    await batch.commit();
    return member;
  }

  /// New end date when renewing: extends from today if expired, otherwise
  /// from the current end date so members don't lose paid days.
  static DateTime renewedEndDate(Member m, MembershipPlan plan, DateTime now) {
    final from = m.endDate.isAfter(now) ? m.endDate : now;
    return from.add(Duration(days: plan.durationDays));
  }

  Future<void> renew(String gymId, Member m, MembershipPlan plan) async {
    final now = DateTime.now();
    final batch = _db.batch()
      ..update(_sub(gymId, 'members').doc(m.id), {
        'endDate': Timestamp.fromDate(renewedEndDate(m, plan, now)),
        'planName': plan.name,
        if (m.endDate.isBefore(now)) 'startDate': Timestamp.fromDate(now),
        'reminderSentFor': null,
      })
      ..set(_sub(gymId, 'payments').doc(), Payment(id: '', memberId: m.id, memberName: m.name, amount: plan.price, date: now, planName: plan.name).toMap());
    await batch.commit();
  }

  Future<void> deleteMember(String gymId, String memberId) => _sub(gymId, 'members').doc(memberId).delete();

  // ---- Check-in ----
  /// Validates a scanned QR and records attendance in a transaction.
  Future<(CheckInResult, Member?)> checkIn(MemberQr qr, String expectedGymId) async {
    if (qr.gymId != expectedGymId) return (CheckInResult.invalid, null);
    final memberRef = _sub(qr.gymId, 'members').doc(qr.memberId);
    return _db.runTransaction((tx) async {
      final snap = await tx.get(memberRef);
      if (!snap.exists) return (CheckInResult.invalid, null);
      final m = Member.fromMap(snap.id, snap.data()!);
      if (m.qrToken != qr.token) return (CheckInResult.invalid, m);
      final now = DateTime.now();
      if (m.statusAt(now) == MemberStatus.expired) return (CheckInResult.expired, m);
      final last = m.lastCheckIn;
      if (last != null && last.year == now.year && last.month == now.month && last.day == now.day) {
        return (CheckInResult.alreadyToday, m);
      }
      tx.update(memberRef, {'lastCheckIn': FieldValue.serverTimestamp(), 'checkInCount': FieldValue.increment(1)});
      tx.set(_sub(qr.gymId, 'checkins').doc(), {
        'memberId': m.id,
        'memberName': m.name,
        'time': FieldValue.serverTimestamp(),
      });
      return (CheckInResult.ok, m);
    });
  }

  Stream<List<CheckIn>> watchCheckIns(String gymId, {required DateTime since}) => _sub(gymId, 'checkins')
      .where('time', isGreaterThanOrEqualTo: Timestamp.fromDate(since))
      .orderBy('time', descending: true)
      .snapshots()
      .map((q) => q.docs.where((d) => d.data()['time'] != null).map((d) => CheckIn.fromMap(d.id, d.data())).toList());

  Stream<List<CheckIn>> watchMemberCheckIns(String gymId, String memberId) => _sub(gymId, 'checkins')
      .where('memberId', isEqualTo: memberId)
      .orderBy('time', descending: true)
      .limit(50)
      .snapshots()
      .map((q) => q.docs.where((d) => d.data()['time'] != null).map((d) => CheckIn.fromMap(d.id, d.data())).toList());

  Stream<List<Payment>> watchPayments(String gymId, {required DateTime since}) => _sub(gymId, 'payments')
      .where('date', isGreaterThanOrEqualTo: Timestamp.fromDate(since))
      .snapshots()
      .map((q) => q.docs.map((d) => Payment.fromMap(d.id, d.data())).toList());

  // ---- Trainee side ----
  /// Links a membership to the signed-in account (validated server-side).
  Future<void> joinWithCode(String code) async {
    await _functions.httpsCallable('claimMembership').call<Map<String, dynamic>>({'code': code.trim()});
  }

  Stream<List<Map<String, dynamic>>> watchMyMemberships(String uid) => _db
      .collection('users')
      .doc(uid)
      .collection('memberships')
      .snapshots()
      .map((q) => q.docs.map((d) => d.data()).toList());
}
