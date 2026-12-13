import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/coach.dart';

final now = DateTime(2026, 12, 13);

CoachSubscription sub(String client, String pkg, double earnings, SubscriptionStatus st, {DateTime? paid, DateTime? end}) =>
    CoachSubscription(
      id: '$client$pkg',
      coachId: 'c',
      coachName: 'C',
      clientUid: client,
      clientName: client,
      packageName: pkg,
      price: earnings / 0.85,
      coachEarnings: earnings,
      status: st,
      paidAt: paid,
      endDate: end,
    );

void main() {
  final subs = [
    sub('a', 'Monthly', 425, SubscriptionStatus.active, paid: DateTime(2026, 12, 2), end: DateTime(2027, 1, 1)),
    sub('a', 'Monthly', 425, SubscriptionStatus.expired, paid: DateTime(2026, 11, 2), end: DateTime(2026, 12, 2)),
    sub('b', 'Quarterly', 1000, SubscriptionStatus.active, paid: DateTime(2026, 10, 5), end: DateTime(2027, 1, 3)),
    sub('c', 'Monthly', 425, SubscriptionStatus.pending),
    sub('d', 'Session', 100, SubscriptionStatus.active, paid: DateTime(2026, 12, 1), end: DateTime(2026, 12, 8)),
  ];
  final r = CoachReport(subs, now);

  test('active clients are unique and not past their end date', () => expect(r.activeClients, 2));

  test('earnings ignore pending payments', () {
    expect(r.earningsThisMonth, 525);
    expect(r.totalEarnings, 1950);
  });

  test('monthly earnings', () {
    final m = r.monthlyEarnings(months: 3);
    expect(m.map((e) => e.$1).toList(), [DateTime(2026, 10), DateTime(2026, 11), DateTime(2026, 12)]);
    expect(m.map((e) => e.$2).toList(), [1000, 425, 525]);
  });

  test('best-selling packages sorted by earnings', () {
    expect(r.byPackage().map((e) => e.$1).toList(), ['Quarterly', 'Monthly', 'Session']);
  });

  test('package durations and chat id', () {
    expect(const CoachPackage(id: '', name: '', type: PackageType.quarterly, price: 10).durationDays, 90);
    expect(subs.first.chatId, 'c_a');
  });
}
