import '../../core/models/gym.dart';

/// Pure aggregation for the gym dashboard, so it can be unit tested.
class GymReport {
  GymReport({required this.members, required this.payments, required this.checkIns, required this.now});

  final List<Member> members;
  final List<Payment> payments;
  final List<CheckIn> checkIns;
  final DateTime now;

  DateTime get _today => DateTime(now.year, now.month, now.day);

  int get activeMembers => members.where((m) => m.statusAt(now) != MemberStatus.expired).length;
  int get expiringSoon => members.where((m) => m.statusAt(now) == MemberStatus.expiringSoon).length;
  int get expired => members.where((m) => m.statusAt(now) == MemberStatus.expired).length;

  double get revenueToday => payments.where((p) => !p.date.isBefore(_today)).fold(0, (a, p) => a + p.amount);

  double get revenueThisMonth {
    final start = DateTime(now.year, now.month);
    return payments.where((p) => !p.date.isBefore(start)).fold(0, (a, p) => a + p.amount);
  }

  int get checkInsToday => checkIns.where((c) => !c.time.isBefore(_today)).length;

  /// Revenue for each of the last [months] calendar months, oldest first.
  List<(DateTime, double)> monthlyRevenue({int months = 6}) {
    final out = <(DateTime, double)>[];
    for (var i = months - 1; i >= 0; i--) {
      final start = DateTime(now.year, now.month - i);
      final end = DateTime(now.year, now.month - i + 1);
      final sum = payments
          .where((p) => !p.date.isBefore(start) && p.date.isBefore(end))
          .fold<double>(0, (a, p) => a + p.amount);
      out.add((start, sum));
    }
    return out;
  }

  /// Active members who haven't visited in [days] days: churn risk.
  List<Member> atRisk({int days = 10}) => members.where((m) {
        if (m.statusAt(now) == MemberStatus.expired) return false;
        final since = m.daysSinceLastVisit(now) ?? now.difference(m.startDate).inDays;
        return since >= days;
      }).toList()
        ..sort((a, b) => (b.daysSinceLastVisit(now) ?? 999).compareTo(a.daysSinceLastVisit(now) ?? 999));
}
