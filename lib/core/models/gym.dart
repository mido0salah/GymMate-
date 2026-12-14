import 'package:cloud_firestore/cloud_firestore.dart';

/// One gym branch. An owner can run several branches (multi-branch support).
class Gym {
  const Gym({
    required this.id,
    required this.name,
    required this.ownerUid,
    this.city = '',
    this.currency = 'EGP',
    this.staffNames = const {},
  });

  final String id;
  final String name;
  final String ownerUid;
  final String city;
  final String currency;

  /// Receptionists / staff: uid -> display name. Staff can add members,
  /// renew and scan entries, but can't see revenue, edit plans or delete.
  final Map<String, String> staffNames;

  bool isOwner(String uid) => ownerUid == uid;

  Map<String, dynamic> toMap() => {
        'name': name,
        'ownerUid': ownerUid,
        'city': city,
        'currency': currency,
        'staffUids': staffNames.keys.toList(),
        'staffNames': staffNames,
      };

  factory Gym.fromMap(String id, Map<String, dynamic> m) => Gym(
        id: id,
        name: m['name'] as String? ?? '',
        ownerUid: m['ownerUid'] as String? ?? '',
        city: m['city'] as String? ?? '',
        currency: m['currency'] as String? ?? 'EGP',
        staffNames: {
          for (final e in ((m['staffNames'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
        },
      );
}

class MembershipPlan {
  const MembershipPlan({required this.id, required this.name, required this.durationDays, required this.price});

  final String id;
  final String name;
  final int durationDays;
  final double price;

  Map<String, dynamic> toMap() => {'name': name, 'durationDays': durationDays, 'price': price};

  factory MembershipPlan.fromMap(String id, Map<String, dynamic> m) => MembershipPlan(
        id: id,
        name: m['name'] as String? ?? '',
        durationDays: (m['durationDays'] as num?)?.toInt() ?? 30,
        price: (m['price'] as num?)?.toDouble() ?? 0,
      );
}

enum MemberStatus { active, expiringSoon, expired }

class Member {
  const Member({
    required this.id,
    required this.name,
    required this.phone,
    required this.startDate,
    required this.endDate,
    required this.qrToken,
    this.planName = '',
    this.uid,
    this.lastCheckIn,
    this.checkInCount = 0,
  });

  final String id;
  final String name;
  final String phone;
  final DateTime startDate;
  final DateTime endDate;

  /// Random secret embedded in the member's QR code so codes can't be guessed.
  final String qrToken;
  final String planName;

  /// The GymMate app account linked to this membership, if the member joined.
  final String? uid;
  final DateTime? lastCheckIn;
  final int checkInCount;

  static const expiringWindowDays = 3;

  MemberStatus statusAt(DateTime now) {
    if (now.isAfter(endDate)) return MemberStatus.expired;
    if (endDate.difference(now).inHours <= expiringWindowDays * 24) return MemberStatus.expiringSoon;
    return MemberStatus.active;
  }

  /// Days since last visit, or null if never checked in.
  int? daysSinceLastVisit(DateTime now) => lastCheckIn == null ? null : now.difference(lastCheckIn!).inDays;

  /// Code the member types in the app to link this membership to their
  /// account: `<gymId>.<memberId>.<token>`.
  String joinCode(String gymId) => '$gymId.$id.$qrToken';

  Map<String, dynamic> toMap() => {
        'name': name,
        'phone': phone,
        'startDate': Timestamp.fromDate(startDate),
        'endDate': Timestamp.fromDate(endDate),
        'qrToken': qrToken,
        'planName': planName,
        'uid': uid,
        'lastCheckIn': lastCheckIn == null ? null : Timestamp.fromDate(lastCheckIn!),
        'checkInCount': checkInCount,
      };

  factory Member.fromMap(String id, Map<String, dynamic> m) => Member(
        id: id,
        name: m['name'] as String? ?? '',
        phone: m['phone'] as String? ?? '',
        startDate: (m['startDate'] as Timestamp).toDate(),
        endDate: (m['endDate'] as Timestamp).toDate(),
        qrToken: m['qrToken'] as String? ?? '',
        planName: m['planName'] as String? ?? '',
        uid: m['uid'] as String?,
        lastCheckIn: (m['lastCheckIn'] as Timestamp?)?.toDate(),
        checkInCount: (m['checkInCount'] as num?)?.toInt() ?? 0,
      );
}

class Payment {
  const Payment({required this.id, required this.memberId, required this.memberName, required this.amount, required this.date, required this.planName});

  final String id;
  final String memberId;
  final String memberName;
  final double amount;
  final DateTime date;
  final String planName;

  Map<String, dynamic> toMap() => {
        'memberId': memberId,
        'memberName': memberName,
        'amount': amount,
        'date': Timestamp.fromDate(date),
        'planName': planName,
      };

  factory Payment.fromMap(String id, Map<String, dynamic> m) => Payment(
        id: id,
        memberId: m['memberId'] as String? ?? '',
        memberName: m['memberName'] as String? ?? '',
        amount: (m['amount'] as num?)?.toDouble() ?? 0,
        date: (m['date'] as Timestamp).toDate(),
        planName: m['planName'] as String? ?? '',
      );
}

class CheckIn {
  const CheckIn({required this.id, required this.memberId, required this.memberName, required this.time});
  final String id;
  final String memberId;
  final String memberName;
  final DateTime time;

  factory CheckIn.fromMap(String id, Map<String, dynamic> m) => CheckIn(
        id: id,
        memberId: m['memberId'] as String? ?? '',
        memberName: m['memberName'] as String? ?? '',
        time: (m['time'] as Timestamp).toDate(),
      );
}

/// Payload of a member QR code: `gymmate:v1:<gymId>:<memberId>:<token>`.
class MemberQr {
  const MemberQr(this.gymId, this.memberId, this.token);
  final String gymId;
  final String memberId;
  final String token;

  static const _prefix = 'gymmate:v1:';

  String encode() => '$_prefix$gymId:$memberId:$token';

  static MemberQr? tryParse(String raw) {
    if (!raw.startsWith(_prefix)) return null;
    final parts = raw.substring(_prefix.length).split(':');
    if (parts.length != 3 || parts.any((p) => p.isEmpty)) return null;
    return MemberQr(parts[0], parts[1], parts[2]);
  }
}
