import 'package:cloud_firestore/cloud_firestore.dart';

class CoachProfile {
  const CoachProfile({
    required this.uid,
    required this.displayName,
    required this.bio,
    required this.specialties,
    required this.yearsExperience,
    this.city = '',
    this.published = false,
    this.ratingAvg = 0,
    this.ratingCount = 0,
    this.activeClients = 0,
  });

  final String uid;
  final String displayName;
  final String bio;
  final List<String> specialties;
  final int yearsExperience;
  final String city;

  /// Only published profiles show up for trainees.
  final bool published;

  // Maintained by Cloud Functions.
  final double ratingAvg;
  final int ratingCount;
  final int activeClients;

  Map<String, dynamic> toEditableMap() => {
        'displayName': displayName,
        'bio': bio,
        'specialties': specialties,
        'yearsExperience': yearsExperience,
        'city': city,
        'published': published,
      };

  factory CoachProfile.fromMap(String uid, Map<String, dynamic> m) => CoachProfile(
        uid: uid,
        displayName: m['displayName'] as String? ?? '',
        bio: m['bio'] as String? ?? '',
        specialties: List<String>.from(m['specialties'] as List? ?? const []),
        yearsExperience: (m['yearsExperience'] as num?)?.toInt() ?? 0,
        city: m['city'] as String? ?? '',
        published: m['published'] as bool? ?? false,
        ratingAvg: (m['ratingAvg'] as num?)?.toDouble() ?? 0,
        ratingCount: (m['ratingCount'] as num?)?.toInt() ?? 0,
        activeClients: (m['activeClients'] as num?)?.toInt() ?? 0,
      );
}

enum PackageType { monthly, quarterly, session }

class CoachPackage {
  const CoachPackage({
    required this.id,
    required this.name,
    required this.type,
    required this.price,
    this.description = '',
    this.active = true,
  });

  final String id;
  final String name;
  final PackageType type;
  final double price;
  final String description;
  final bool active;

  int get durationDays => switch (type) {
        PackageType.monthly => 30,
        PackageType.quarterly => 90,
        PackageType.session => 7,
      };

  Map<String, dynamic> toMap() => {
        'name': name,
        'type': type.name,
        'price': price,
        'description': description,
        'active': active,
      };

  factory CoachPackage.fromMap(String id, Map<String, dynamic> m) => CoachPackage(
        id: id,
        name: m['name'] as String? ?? '',
        type: PackageType.values.byName(m['type'] as String? ?? 'monthly'),
        price: (m['price'] as num?)?.toDouble() ?? 0,
        description: m['description'] as String? ?? '',
        active: m['active'] as bool? ?? true,
      );
}

enum SubscriptionStatus { pending, active, expired, cancelled }

/// A trainee's purchase of a coach package. Written only by Cloud Functions
/// (after Paymob confirms payment).
class CoachSubscription {
  const CoachSubscription({
    required this.id,
    required this.coachId,
    required this.coachName,
    required this.clientUid,
    required this.clientName,
    required this.packageName,
    required this.price,
    required this.coachEarnings,
    required this.status,
    this.startDate,
    this.endDate,
    this.paidAt,
  });

  final String id;
  final String coachId;
  final String coachName;
  final String clientUid;
  final String clientName;
  final String packageName;
  final double price;
  final double coachEarnings;
  final SubscriptionStatus status;
  final DateTime? startDate;
  final DateTime? endDate;
  final DateTime? paidAt;

  String get chatId => '${coachId}_$clientUid';

  factory CoachSubscription.fromMap(String id, Map<String, dynamic> m) => CoachSubscription(
        id: id,
        coachId: m['coachId'] as String? ?? '',
        coachName: m['coachName'] as String? ?? '',
        clientUid: m['clientUid'] as String? ?? '',
        clientName: m['clientName'] as String? ?? '',
        packageName: m['packageName'] as String? ?? '',
        price: (m['price'] as num?)?.toDouble() ?? 0,
        coachEarnings: (m['coachEarnings'] as num?)?.toDouble() ?? 0,
        status: SubscriptionStatus.values.byName(m['status'] as String? ?? 'pending'),
        startDate: (m['startDate'] as Timestamp?)?.toDate(),
        endDate: (m['endDate'] as Timestamp?)?.toDate(),
        paidAt: (m['paidAt'] as Timestamp?)?.toDate(),
      );
}

class Review {
  const Review({required this.clientUid, required this.clientName, required this.rating, required this.text, this.createdAt});
  final String clientUid;
  final String clientName;
  final int rating;
  final String text;
  final DateTime? createdAt;

  factory Review.fromMap(String id, Map<String, dynamic> m) => Review(
        clientUid: id,
        clientName: m['clientName'] as String? ?? '',
        rating: (m['rating'] as num?)?.toInt() ?? 0,
        text: m['text'] as String? ?? '',
        createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
      );
}

class ChatMessage {
  const ChatMessage({required this.id, required this.senderUid, required this.text, this.createdAt});
  final String id;
  final String senderUid;
  final String text;
  final DateTime? createdAt;

  factory ChatMessage.fromMap(String id, Map<String, dynamic> m) => ChatMessage(
        id: id,
        senderUid: m['senderUid'] as String? ?? '',
        text: m['text'] as String? ?? '',
        createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
      );
}

/// Coach performance numbers for the reports screen.
class CoachReport {
  CoachReport(this.subs, this.now);
  final List<CoachSubscription> subs;
  final DateTime now;

  Iterable<CoachSubscription> get _paid =>
      subs.where((s) => s.paidAt != null && s.status != SubscriptionStatus.pending);

  int get activeClients => subs
      .where((s) => s.status == SubscriptionStatus.active && (s.endDate?.isAfter(now) ?? false))
      .map((s) => s.clientUid)
      .toSet()
      .length;

  double get earningsThisMonth {
    final start = DateTime(now.year, now.month);
    return _paid.where((s) => !s.paidAt!.isBefore(start)).fold(0, (a, s) => a + s.coachEarnings);
  }

  double get totalEarnings => _paid.fold(0, (a, s) => a + s.coachEarnings);

  List<(DateTime, double)> monthlyEarnings({int months = 6}) => [
        for (var i = months - 1; i >= 0; i--)
          (
            DateTime(now.year, now.month - i),
            _paid
                .where((s) =>
                    !s.paidAt!.isBefore(DateTime(now.year, now.month - i)) &&
                    s.paidAt!.isBefore(DateTime(now.year, now.month - i + 1)))
                .fold<double>(0, (a, s) => a + s.coachEarnings),
          ),
      ];

  /// Earnings by package name, highest first: which services sell.
  List<(String, double)> byPackage() {
    final m = <String, double>{};
    for (final s in _paid) {
      m[s.packageName] = (m[s.packageName] ?? 0) + s.coachEarnings;
    }
    return m.entries.map((e) => (e.key, e.value)).toList()..sort((a, b) => b.$2.compareTo(a.$2));
  }
}
