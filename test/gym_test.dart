import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/core/models/gym.dart';
import 'package:gymmate/core/services/gym_repository.dart';
import 'package:gymmate/features/gym/gym_reports.dart';

final now = DateTime(2026, 12, 13, 12);

Member member(String id, {required DateTime end, DateTime? lastCheckIn, DateTime? start}) => Member(
      id: id,
      name: id,
      phone: '',
      startDate: start ?? DateTime(2026, 11, 1),
      endDate: end,
      qrToken: 'tok',
      lastCheckIn: lastCheckIn,
    );

Payment pay(double amount, DateTime date) =>
    Payment(id: '', memberId: 'm', memberName: 'm', amount: amount, date: date, planName: 'p');

void main() {
  group('Gym staff', () {
    test('staff round-trips and only the owner is owner', () {
      const g = Gym(id: 'g', name: 'G', ownerUid: 'o', staffNames: {'d': 'Desk'});
      final back = Gym.fromMap('g', g.toMap());
      expect(back.staffNames, {'d': 'Desk'});
      expect(g.toMap()['staffUids'], ['d']);
      expect(back.isOwner('o'), isTrue);
      expect(back.isOwner('d'), isFalse);
    });
  });

  group('Member status', () {
    test('active, expiring within 3 days, expired', () {
      expect(member('a', end: now.add(const Duration(days: 10))).statusAt(now), MemberStatus.active);
      expect(member('b', end: now.add(const Duration(days: 2))).statusAt(now), MemberStatus.expiringSoon);
      expect(member('c', end: now.subtract(const Duration(minutes: 1))).statusAt(now), MemberStatus.expired);
    });
  });

  group('QR payload', () {
    test('round-trips', () {
      final raw = const MemberQr('gym1', 'mem1', 'abc').encode();
      final back = MemberQr.tryParse(raw)!;
      expect([back.gymId, back.memberId, back.token], ['gym1', 'mem1', 'abc']);
    });

    test('rejects foreign or malformed codes', () {
      expect(MemberQr.tryParse('https://example.com'), isNull);
      expect(MemberQr.tryParse('gymmate:v1:gym1:mem1'), isNull);
      expect(MemberQr.tryParse('gymmate:v1:gym1::tok'), isNull);
    });

    test('join code includes gym, member and token', () {
      expect(member('m1', end: now).joinCode('g1'), 'g1.m1.tok');
    });

    test('tokens are random and use an unambiguous alphabet', () {
      final a = GymRepository.newToken(), b = GymRepository.newToken();
      expect(a.length, 10);
      expect(a == b, isFalse);
      expect(RegExp(r'^[a-km-np-z2-9]+$').hasMatch(a), isTrue);
    });
  });

  group('Renewal', () {
    final plan = const MembershipPlan(id: 'p', name: 'Month', durationDays: 30, price: 500);

    test('active member keeps remaining days', () {
      final m = member('a', end: now.add(const Duration(days: 5)));
      expect(GymRepository.renewedEndDate(m, plan, now), now.add(const Duration(days: 35)));
    });

    test('expired member renews from today', () {
      final m = member('a', end: now.subtract(const Duration(days: 20)));
      expect(GymRepository.renewedEndDate(m, plan, now), now.add(const Duration(days: 30)));
    });
  });

  group('GymReport', () {
    final members = [
      member('active', end: now.add(const Duration(days: 20)), lastCheckIn: now.subtract(const Duration(days: 1))),
      member('expiring', end: now.add(const Duration(days: 1)), lastCheckIn: now.subtract(const Duration(days: 15))),
      member('expired', end: now.subtract(const Duration(days: 3))),
      member('never', end: now.add(const Duration(days: 20)), start: now.subtract(const Duration(days: 12))),
    ];
    final payments = [
      pay(500, DateTime(2026, 12, 13, 9)),
      pay(300, DateTime(2026, 12, 2)),
      pay(1000, DateTime(2026, 11, 20)),
      pay(999, DateTime(2026, 5, 1)), // outside the 6-month window
    ];
    final checkIns = [
      CheckIn(id: '1', memberId: 'active', memberName: 'a', time: DateTime(2026, 12, 13, 8)),
      CheckIn(id: '2', memberId: 'active', memberName: 'a', time: DateTime(2026, 12, 12, 8)),
    ];
    final r = GymReport(members: members, payments: payments, checkIns: checkIns, now: now);

    test('member counts', () {
      expect(r.activeMembers, 3);
      expect(r.expiringSoon, 1);
      expect(r.expired, 1);
    });

    test('revenue today, this month and per month', () {
      expect(r.revenueToday, 500);
      expect(r.revenueThisMonth, 800);
      final monthly = r.monthlyRevenue();
      expect(monthly.length, 6);
      expect(monthly.first.$1, DateTime(2026, 7));
      expect(monthly.map((e) => e.$2).toList(), [0, 0, 0, 0, 1000, 800]);
    });

    test('check-ins today', () => expect(r.checkInsToday, 1));

    test('at-risk members are active but absent 10+ days', () {
      expect(r.atRisk().map((m) => m.id).toSet(), {'expiring', 'never'});
    });
  });
}
