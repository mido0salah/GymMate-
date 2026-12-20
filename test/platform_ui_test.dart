import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/coach/coach_dashboard.dart';
import 'package:gymmate/platform/location.dart';
import 'package:gymmate/platform/roles/persona.dart';
import 'package:gymmate/platform/platform_app.dart';
import 'package:gymmate/platform/screens/workout_screen.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const uid = '11111111-1111-4111-8111-111111111111';
const coachId = '22222222-2222-4222-8222-222222222222';
final exercise = {
  'exerciseId': 'e1', 'slug': 'squat', 'nameEn': 'Squat', 'nameAr': 'سكوات', 'trackedMovement': 'squat', 'sets': 3, 'repsMin': 8, 'repsMax': 12,
  'weightKg': 60, 'restSeconds': 90, 'notes': null,
};
final program = {
  'id': 'p1', 'source': 'coach', 'titleEn': 'Strength block', 'titleAr': 'بلوك قوة', 'level': 'beginner', 'goal': null, 'isActive': true, 'version': 2,
  'createdBy': coachId, 'updatedAt': '2026-12-01T10:00:00Z', 'dayCount': 1,
  'days': [{'id': 'd1', 'index': 0, 'titleEn': 'Legs', 'titleAr': 'رجل', 'exercises': [exercise]}],
};
final rosterOmar = {
  'linkId': 'l3', 'clientUserId': coachId, 'name': 'Omar', 'mode': 'in_gym', 'status': 'active', 'startedAt': '2026-12-01T10:00:00Z', 'tags': ['cutting'],
  'lastWorkoutAt': '2026-12-12T10:00:00Z', 'workouts7d': 2, 'plannedPerWeek': 3, 'compliancePct': 67, 'programTitleEn': 'Strength block', 'programTitleAr': 'بلوك قوة',
  'lastCheckinWeek': '2026-12-12', 'checkinWaitingId': 'ck1', 'weightKg': 82.5, 'weightChange30d': -1.5, 'paidUntil': '2026-12-18', 'daysLeft': 4, 'unread': 2,
  'reasons': ['checkin_waiting', 'ending_soon'],
};
final coachPayment = {
  'id': 'cp1', 'clientUserId': coachId, 'clientName': 'Omar', 'amount': 2500, 'method': 'instapay', 'paidOn': '2026-12-01', 'coversFrom': '2026-11-19', 'coversTo': '2026-12-18',
  'note': '', 'createdAt': '2026-12-01T10:00:00Z', 'voided': false, 'voidReason': null, 'receiptNo': 1, 'receiptUrl': 'http://test/cr/cp1/sig',
};
final mealPlan = {
  'id': 'mp1', 'title': 'Cut 1800', 'kcal': 1800, 'proteinG': 160, 'carbsG': 150, 'fatG': 60, 'waterL': 3, 'notes': 'No sugar',
  'meals': [
    {'name': 'Breakfast', 'time': '09:00', 'note': '', 'items': [{'foodId': 'eggs', 'nameEn': 'Eggs', 'nameAr': 'بيض', 'grams': 100, 'kcal': 155, 'protein': 13, 'carbs': 1.1, 'fat': 11}]},
    {'name': 'Lunch', 'time': null, 'note': 'Swap rice for potato', 'items': [{'foodId': 'chicken_breast', 'nameEn': 'Chicken', 'nameAr': 'صدور فراخ مشوية', 'grams': 200, 'kcal': 330, 'protein': 62, 'carbs': 0, 'fat': 7.2}]},
  ],
  'planned': {'kcal': 485, 'protein': 75, 'carbs': 1.1, 'fat': 18.2}, 'isActive': true, 'version': 1, 'coachUserId': coachId, 'coachName': 'Karim Samir', 'updatedAt': '2026-12-10T18:00:00Z',
};
final mealAdherence = {'pct': 75, 'days': [{'date': '2026-12-14', 'eaten': 1, 'meals': 2}, {'date': '2026-12-13', 'eaten': 2, 'meals': 2}]};
final transformation = {
  'id': 'tr1', 'title': '-12 kg in 3 months', 'story': '', 'weeks': 12, 'weightChangeKg': -12, 'status': 'published', 'showName': false, 'clientName': 'Omar', 'coachName': null,
  'beforeUrl': null, 'afterUrl': null, 'createdAt': '2026-12-10T18:00:00Z',
};
final coach = {
  'userId': coachId, 'displayName': 'Karim Samir', 'headline': 'Strength coach', 'bio': 'x' * 60, 'specialties': ['strength'], 'languages': ['ar'],
  'modes': ['online'], 'yearsExperience': 10, 'city': 'Cairo', 'status': 'published', 'verified': true, 'ratingAvg': 0, 'ratingCount': 0, 'maxClients': 50,
};

final report = {
  'from': '2026-11-15', 'to': '2026-12-14', 'days': 30, 'workouts': 12, 'minutes': 640, 'volumeKg': 48250, 'workoutsPerWeek': 2.8,
  'records': [{'exerciseId': 'e1', 'nameEn': 'Squat', 'nameAr': 'سكوات', 'kind': 'max_weight', 'value': 110}],
  'weight': {'start': 82, 'end': 80.5, 'change': -1.5}, 'food': {'loggedDays': 20, 'avgCalories': 2150, 'avgProteinG': 150.5, 'avgWaterMl': 2600},
};
final challenge = {
  'id': 'ch1', 'ownerKind': 'coach', 'ownerName': 'Karim Samir', 'coachUserId': coachId, 'gymId': null, 'title': 'December workouts', 'description': '', 'metric': 'workouts',
  'goal': 12, 'prize': 'Free month', 'startsOn': '2026-12-01', 'endsOn': '2026-12-31', 'status': 'active', 'phase': 'live', 'participants': 2, 'joined': true,
  'myScore': 4, 'myRank': 2, 'top': [
    {'rank': 1, 'userId': coachId, 'name': 'Mona', 'score': 6, 'done': false, 'me': false},
    {'rank': 2, 'userId': uid, 'name': 'Abo Salah', 'score': 4, 'done': false, 'me': true},
  ],
};

final membership = {
  'id': 'ms1', 'planId': 'pl1', 'planNameEn': 'Monthly', 'planNameAr': 'شهري', 'status': 'active', 'startsOn': '2026-12-01', 'endsOn': '2026-12-30', 'daysLeft': 17,
  'price': 650, 'amountPaid': 650, 'visitsUsed': 6, 'visitLimit': null, 'maxFreezeDays': 7, 'freezeDaysUsed': 0, 'frozenOn': null, 'freezeUntil': null,
};

String _todayIso() {
  final d = DateTime.now();
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Map<String, dynamic> zumba() => {
      'id': 'k1', 'branchId': 'b1', 'name': 'Zumba', 'description': '', 'coachUserId': null, 'coachName': 'Coach Mai', 'weekday': DateTime.now().weekday % 7,
      'startsAt': '23:59', 'durationMin': 60, 'capacity': 20, 'bookAheadDays': 7, 'cancelCutoffMin': 120, 'gender': null, 'status': 'active',
      'date': _todayIso(), 'booked': 18, 'waitlist': 2, 'spotsLeft': 2, 'cancelled': false, 'cancelReason': null,
    };
final ptSession = {
  'id': 'ps1', 'subscriptionId': 'pt1', 'coachUserId': coachId, 'coachName': 'Karim Samir', 'scheduledAt': '2030-01-01T16:00:00Z', 'durationMin': 60,
  'status': 'scheduled', 'note': '', 'memberId': 'gm1', 'memberName': 'Hany Ramzy', 'memberPhone': null,
};
final ptSub = {
  'id': 'pt1', 'memberId': 'gm1', 'memberName': 'Hany Ramzy', 'nameEn': '12 sessions', 'nameAr': '١٢ جلسة', 'coachUserId': coachId, 'coachName': 'Karim Samir',
  'sessionsTotal': 12, 'sessionsUsed': 4, 'sessionsLeft': 8, 'price': 2400, 'amountPaid': 2000, 'balance': 400, 'startsOn': '2026-12-01', 'endsOn': '2027-01-15',
  'status': 'active', 'sessions': [ptSession],
};

Object? route(String method, String path) {
  final me = {
    'id': uid, 'email': 'me@test.app', 'phone': null, 'country': 'EG',
    'profile': {
      'displayName': 'Abo Salah', 'avatarPath': null, 'birthDate': '1998-01-01', 'sex': 'male', 'heightCm': 178, 'weightKg': 80, 'goal': 'build_muscle',
      'activityLevel': 'moderate', 'experience': 'beginner', 'language': 'ar',
    },
    'roles': [{'role': 'member', 'gymId': null, 'branchId': null}, {'role': 'online_coach', 'gymId': null, 'branchId': null}, {'role': 'gym_owner', 'gymId': 'g1', 'branchId': null}],
  };
  return switch (path) {
    '/api/v1/me' => me,
    '/api/v1/me/programs' => {'items': [program]},
    '/api/v1/me/programs/p1' => program,
    '/api/v1/me/report' => report,
    '/api/v1/me/muscles' => {'items': [{'muscle': 'quads', 'sets': 12, 'lastTrainedAt': DateTime.now().toUtc().subtract(const Duration(hours: 5)).toIso8601String()}]},
    '/api/v1/coach/clients/$coachId/report' => report,
    '/api/v1/coach/clients/$coachId/food-log/summary' => {'items': [
        {'date': '2026-12-13', 'entries': 0, 'calories': 0, 'proteinG': 0, 'carbsG': 0, 'fatG': 0, 'waterMl': 0},
        {'date': '2026-12-14', 'entries': 3, 'calories': 1850, 'proteinG': 140, 'carbsG': 180, 'fatG': 60, 'waterMl': 2500},
      ]},
    '/api/v1/me/challenges' => {'items': [challenge]},
    '/api/v1/challenges/ch1' => challenge,
    '/api/v1/me/workouts/last-sets' => {'items': [{'exerciseId': 'e1', 'date': '2026-12-10T17:00:00Z', 'sets': [{'reps': 12, 'weightKg': 60}, {'reps': 12, 'weightKg': 60}]}]},
    '/api/v1/me/food-log' => {'date': '2026-12-14', 'waterMl': 750, 'totals': {'calories': 920, 'proteinG': 35.2, 'carbsG': 150, 'fatG': 19}, 'entries': [
        {'id': 'f1', 'clientId': 'c1', 'date': '2026-12-14', 'meal': 'breakfast', 'name': 'فول', 'foodId': null, 'grams': 200, 'calories': 220, 'proteinG': 15.2, 'carbsG': 30, 'fatG': 4, 'source': 'list', 'createdAt': '2026-12-14T08:00:00Z'},
        {'id': 'f2', 'clientId': 'c2', 'date': '2026-12-14', 'meal': 'lunch', 'name': 'كشري', 'foodId': null, 'grams': 350, 'calories': 700, 'proteinG': 20, 'carbsG': 120, 'fatG': 15, 'source': 'ai', 'createdAt': '2026-12-14T14:00:00Z'},
      ]},
    '/api/v1/program-templates' => {'items': [{...program, 'id': 't1', 'source': 'template'}]},
    '/api/v1/me/workouts' => {'items': [{'id': 'w1', 'clientId': 'c', 'programId': 'p1', 'dayId': 'd1', 'gymId': null, 'startedAt': '2026-12-10T17:00:00Z', 'endedAt': '2026-12-10T18:00:00Z', 'perceivedEffort': null, 'notes': null, 'setCount': 12, 'volumeKg': 4200}], 'nextCursor': null},
    '/api/v1/me/progress/summary' => {
        'weeks': [for (var i = 0; i < 8; i++) {'weekStart': '2026-10-${(17 + i).toString().padLeft(2, '0')}', 'workouts': i % 3, 'volumeKg': i * 1000.0, 'minutes': 60}],
        'totals': {'workouts': 9, 'volumeKg': 28000, 'currentStreakWeeks': 3},
      },
    '/api/v1/me/personal-records' => {'items': [{'exerciseId': 'e1', 'nameEn': 'Squat', 'nameAr': 'سكوات', 'kind': 'max_weight', 'value': 100, 'achievedAt': '2026-12-10T18:00:00Z'}]},
    '/api/v1/me/measurements' => {'items': [{'date': '2026-12-10', 'weightKg': 80}, {'date': '2026-12-03', 'weightKg': 81.2}]},
    '/api/v1/me/coaches' => {'items': [{'id': 'l1', 'coachUserId': coachId, 'clientUserId': uid, 'otherName': 'Karim Samir', 'mode': 'online', 'status': 'active', 'source': 'request', 'startedAt': '2026-12-01T10:00:00Z', 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': null}]},
    '/api/v1/coaches' => {'items': [coach]},
    '/api/v1/conversations' => {'items': [{'id': 'c1', 'kind': 'coach_client', 'coachClientId': 'l1', 'title': 'Karim Samir', 'otherUserIds': [coachId], 'lastMessage': 'Hi', 'lastMessageAt': '2026-12-10T18:00:00Z', 'unread': 2, 'canWrite': true}]},
    '/api/v1/coach/profile' => coach,
    '/api/v1/coach/clients' => {'items': [
        {'id': 'l2', 'coachUserId': uid, 'clientUserId': coachId, 'otherName': 'Mona', 'mode': 'online', 'status': 'pending', 'source': 'request', 'startedAt': null, 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': null},
        {'id': 'l3', 'coachUserId': uid, 'clientUserId': coachId, 'otherName': 'Omar', 'mode': 'in_gym', 'status': 'active', 'source': 'invite', 'startedAt': '2026-12-01T10:00:00Z', 'createdAt': '2026-12-01T10:00:00Z', 'lastWorkoutAt': '2026-12-12T10:00:00Z'},
      ]},
    '/api/v1/me/gyms' => {'items': [{'memberId': 'gm1', 'gymId': 'g1', 'gymName': 'Power Zone', 'fullName': 'Abo Salah', 'visitsThisMonth': 6, 'upcoming': null, 'current': membership}]},
    '/api/v1/me/notifications' => {'items': [{'id': 'n1', 'type': 'membership.expiring', 'title': 'اشتراكك قرب يخلص', 'body': 'x', 'data': {}, 'read': false, 'createdAt': '2026-12-10T18:00:00Z'}], 'unread': 1},
    '/api/v1/gyms' => {'items': [{'id': 'g1', 'name': 'Power Zone', 'slug': 'power-zone', 'ownerUserId': uid, 'city': 'Cairo', 'currency': 'EGP', 'status': 'active', 'createdAt': '2026-12-01T10:00:00Z'}]},
    '/api/v1/gyms/g1/branches' => {'items': [{'id': 'b1', 'gymId': 'g1', 'name': 'Nasr City'}]},
    '/api/v1/gyms/g1/members/gm1/contacts' => {'followUpOn': '2026-12-20', 'items': [{'id': 'c1', 'kind': 'call', 'outcome': 'will_renew', 'note': '', 'nextFollowUpOn': '2026-12-20', 'createdBy': uid, 'createdByName': 'Abo Salah', 'createdAt': '2026-12-12T10:00:00Z'}]},
    '/api/v1/gyms/g1/leads' => {'dueCount': 1, 'items': [{'id': 'l1', 'branchId': null, 'fullName': 'Youssef Lead', 'phone': '+201033333333', 'source': 'instagram', 'interestPlanId': null, 'interestPlanNameAr': null, 'interestPlanNameEn': null, 'status': 'contacted', 'lostReason': null, 'assignedTo': uid, 'assignedToName': 'Abo Salah', 'nextFollowUpOn': '2026-12-14', 'trialOn': null, 'notes': '', 'memberId': null, 'createdAt': '2026-12-10T10:00:00Z', 'lastContactAt': null, 'due': true}]},
    '/api/v1/gyms/g1/renewals' => {'items': [{'memberId': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'linked': true, 'planNameAr': 'شهري', 'planNameEn': 'Monthly', 'endsOn': '2026-12-17', 'daysLeft': 3, 'kind': 'ending', 'followUpOn': null, 'lastContactAt': null, 'lastOutcome': null, 'due': true}]},
    '/api/v1/gyms/g1/offers' => {'items': [{'id': 'o1', 'name': 'Ramadan', 'code': 'RAMADAN', 'kind': 'percent', 'value': 20, 'planIds': [], 'startsOn': null, 'endsOn': null, 'maxUses': null, 'uses': 0, 'status': 'active', 'createdAt': '2026-12-01T10:00:00Z'}]},
    '/api/v1/gyms/g1/plans' => {'items': [{'id': 'pl1', 'nameEn': 'Monthly', 'nameAr': 'شهري', 'durationDays': 30, 'price': 650, 'maxFreezeDays': 7, 'visitLimit': null, 'status': 'active'}]},
    '/api/v1/gyms/g1/members' => {'items': [{'id': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'homeBranchId': 'b1', 'joinCode': 'ABCD2345', 'linked': true, 'status': 'active', 'notes': '', 'createdAt': '2026-12-01T10:00:00Z', 'current': membership, 'lastCheckInAt': null}], 'nextCursor': null},
    '/api/v1/gyms/g1/members/gm1' => {'id': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'homeBranchId': 'b1', 'joinCode': 'ABCD2345', 'linked': true, 'status': 'active', 'notes': '', 'createdAt': '2026-12-01T10:00:00Z', 'current': membership, 'lastCheckInAt': null, 'memberships': [membership], 'checkIns': [{'at': '2026-12-10T18:00:00Z', 'branchId': 'b1', 'result': 'ok'}], 'payments': [{'id': 'p', 'amount': 650, 'method': 'cash', 'at': '2026-12-01T10:00:00Z'}]},
    '/api/v1/discover/gyms' => {'items': [
        {'gymId': 'g2', 'gymName': 'Iron Club', 'branchId': 'b9', 'branchName': 'Maadi', 'city': 'Cairo', 'address': 'Road 9', 'latitude': 29.96, 'longitude': 31.25,
          'distanceM': 1200, 'photoUrls': [], 'openingHours': {}, 'currency': 'EGP', 'crowd': {'level': 'busy', 'inside': 48, 'capacity': 60},
          'plans': [
            {'id': 'x', 'nameAr': 'شهري', 'nameEn': 'Monthly', 'durationDays': 30, 'price': 450, 'sellOnline': false, 'offerPrice': null, 'offerName': null, 'offerEndsOn': null},
            {'id': 'y', 'nameAr': '٣ شهور', 'nameEn': 'Quarter', 'durationDays': 90, 'price': 1200, 'sellOnline': true, 'offerPrice': 960, 'offerName': 'عرض الشتا', 'offerEndsOn': '2026-12-31'},
          ],
          'offers': [{'id': 'of1', 'name': 'عرض الشتا', 'kind': 'percent', 'value': 20, 'planIds': ['y'], 'endsOn': '2026-12-31'}]},
      ]},
    '/api/v1/gyms/g1/staff' => {'items': [
        {'grantId': 's1', 'userId': uid, 'displayName': 'Abo Salah', 'email': 'me@test.app', 'phone': null, 'role': 'gym_owner', 'branchId': null, 'createdAt': '2026-12-01T10:00:00Z'},
        {'grantId': 's2', 'userId': coachId, 'displayName': 'Rana Desk', 'email': 'rana@test.app', 'phone': null, 'role': 'receptionist', 'branchId': 'b1', 'createdAt': '2026-12-01T10:00:00Z'},
      ]},
    '/api/v1/gyms/g1/check-ins' => {'items': [{'id': 'ci1', 'at': '2026-12-14T08:00:00Z', 'branchId': 'b1', 'memberId': 'gm1', 'memberName': 'Hany Ramzy', 'result': 'ok', 'method': 'member_qr'}], 'nextCursor': null},
    '/api/v1/coach/dashboard' => {
        'today': '2026-12-14', 'activeClients': 1, 'pausedClients': 0, 'maxClients': 50, 'pendingRequests': 1, 'invitesWaiting': 0, 'checkinsToReply': 1,
        'unreadMessages': 2, 'endingSoon': 1, 'expired': 0, 'inactive': 0, 'avgCompliancePct': 67, 'workoutsThisWeek': 2,
        'month': '2026-12', 'incomeApp': 1700, 'incomeOffApp': 2500, 'incomeTotal': 4200, 'attention': [rosterOmar],
      },
    '/api/v1/coach/roster' => {'items': [rosterOmar], 'tags': ['cutting']},
    '/api/v1/coach/clients/$coachId/notes' => {'items': [{'id': 'n1', 'body': 'Knee pain on squats', 'pinned': true, 'createdAt': '2026-12-10T18:00:00Z', 'updatedAt': '2026-12-10T18:00:00Z'}]},
    '/api/v1/coach/clients/$coachId/payments' => {'items': [coachPayment]},
    '/api/v1/coach/library' => {'items': [{...program, 'id': 'lib1', 'source': 'library', 'timesAssigned': 3}]},
    '/api/v1/coach/income' => {'month': '2026-12', 'app': 1700, 'offApp': 2500, 'total': 4200,
        'byMethod': {'cash': 0, 'instapay': 2500, 'wallet': 0, 'bank_transfer': 0, 'other': 0}, 'payments': [coachPayment]},
    '/api/v1/me/meal-plan' => {'plan': mealPlan, 'today': '2026-12-14', 'eatenToday': [0], 'adherence': mealAdherence},
    '/api/v1/coach/clients/$coachId/meal-plans' => {'items': [mealPlan], 'adherence': mealAdherence},
    '/api/v1/coach/meal-library' => {'items': [{...mealPlan, 'id': 'ml1', 'title': 'Bulk 2800', 'isActive': false, 'timesAssigned': 4}]},
    '/api/v1/me/habits' => {'today': '2026-12-14', 'pct': 60, 'items': [
        {'id': 'h1', 'title': 'اشرب مية', 'kind': 'count', 'target': 8, 'unit': 'كوباية', 'createdAt': '2026-12-01T10:00:00Z', 'days': [], 'today': 3, 'pct': 50, 'coachName': 'Karim Samir'},
        {'id': 'h2', 'title': 'من غير سكر', 'kind': 'check', 'target': 1, 'unit': '', 'createdAt': '2026-12-01T10:00:00Z', 'days': [], 'today': 1, 'pct': 70, 'coachName': 'Karim Samir'},
      ]},
    '/api/v1/coach/clients/$coachId/habits' => {'pct': 64, 'items': [
        {'id': 'h1', 'title': 'Steps', 'kind': 'count', 'target': 8000, 'unit': 'steps', 'createdAt': '2026-12-01T10:00:00Z', 'today': 5000, 'pct': 64,
          'days': [{'date': '2026-12-14', 'value': 5000, 'done': false}, {'date': '2026-12-13', 'value': 9000, 'done': true}]},
      ]},
    '/api/v1/coach/automations' => {'items': [
        {'kind': 'welcome', 'enabled': true, 'param': 0, 'body': 'Welcome {name}!', 'sentLast30d': 3},
        {'kind': 'inactive', 'enabled': false, 'param': 3, 'body': 'Where are you {name}?', 'sentLast30d': 0},
        {'kind': 'checkin_day', 'enabled': false, 'param': 5, 'body': 'Check-in day', 'sentLast30d': 0},
        {'kind': 'milestone', 'enabled': false, 'param': 10, 'body': '{count} workouts!', 'sentLast30d': 0},
      ]},
    '/api/v1/conversations/c1/messages' => {'nextCursor': null, 'items': [
        {'id': 'm2', 'conversationId': 'c1', 'senderId': uid, 'clientId': 'x2', 'body': '🎥 فيديو تكنيك: سكوات', 'createdAt': '2026-12-10T18:05:00Z',
          'attachment': {'kind': 'video', 'contentType': 'video/mp4', 'bytes': 900000, 'durationS': 20, 'url': 'http://test/v.mp4'}},
        {'id': 'm1', 'conversationId': 'c1', 'senderId': coachId, 'clientId': 'x1', 'body': '', 'createdAt': '2026-12-10T18:00:00Z',
          'attachment': {'kind': 'voice', 'contentType': 'audio/mp4', 'bytes': 48000, 'durationS': 12, 'url': 'http://test/a.m4a'}},
      ]},
    '/api/v1/coach/brand' => {'slug': 'karim-fit', 'instagram': 'karim.fit', 'whatsapp': '+201001234567', 'url': 'http://test/c/karim-fit', 'suggestedSlug': 'karim-samir'},
    '/api/v1/coach/reviews' => {'ratingAvg': 4.5, 'ratingCount': 2, 'items': [
        {'id': 'r1', 'rating': 5, 'body': 'Best coach in Cairo', 'clientName': 'Omar', 'coachReply': null, 'repliedAt': null, 'hidden': false, 'createdAt': '2026-12-10T18:00:00Z', 'updatedAt': '2026-12-10T18:00:00Z'},
      ]},
    '/api/v1/coach/transformations' => {'items': [transformation]},
    '/api/v1/me/transformations' => {'items': [{...transformation, 'status': 'pending_consent', 'coachName': 'Karim Samir'}]},
    '/api/v1/coaches/$coachId/reviews' => {'transformations': [], 'reviews': []},
    '/api/v1/coach/settings' => {'intakeQuestions': ['Any supplements?'], 'paymentInstructions': 'InstaPay karim@instapay'},
    '/api/v1/coach/discount-codes' => {'items': [{'id': 'dc1', 'code': 'SUMMER20', 'kind': 'percent', 'value': 20, 'packageIds': [], 'endsOn': null, 'maxUses': 50, 'uses': 7, 'status': 'active', 'createdAt': '2026-12-01T10:00:00Z'}]},
    '/api/v1/coach/clients/$coachId/intake' => {'answers': {'goal': 'lose_fat', 'injuries': 'Left knee', 'daysPerWeek': 4, 'custom': [{'question': 'Any supplements?', 'answer': 'Whey'}]},
        'submittedAt': '2026-12-02T10:00:00Z', 'updatedAt': '2026-12-02T10:00:00Z', 'questions': ['Any supplements?']},
    '/api/v1/me/coaches/l1/intake' => {'answers': null, 'submittedAt': null, 'updatedAt': null, 'questions': ['Any supplements?']},
    '/api/v1/coach/wallet' => {'available': 9200, 'pending': 500, 'lifetimeSales': 18700, 'holdDays': 7, 'openPayout': null, 'entries': []},
    '/api/v1/gyms/g1/reports/overview' => {
        'renewalRate': 0.71,
        'crowd': {'inside': 48, 'capacity': 70, 'level': 'moderate'},
        'today': '2026-12-14',
        'members': {'active': 12, 'frozen': 1, 'expiringIn7Days': 2, 'expiredLast30Days': 6, 'newThisMonth': 4},
        'checkIns': {'today': 3, 'last7Days': 40},
        'revenue': {'today': 650, 'thisMonth': 9100, 'byMonth': [{'month': '2026-12', 'amount': 9100}]},
        'peakHours': [{'hour': 7, 'visits': 5}, {'hour': 19, 'visits': 20}],
        'atRisk': [{'memberId': 'gm1', 'fullName': 'Hany Ramzy', 'phone': null, 'endsOn': '2026-12-20', 'daysSinceVisit': 15, 'score': 70, 'reasons': ['no_visit_14_days', 'ends_soon_not_renewed']}],
      },
    '/api/v1/gyms/g1/staff/me' => {'open': null, 'shifts': [{'id': 'sh1', 'userId': uid, 'name': 'Abo Salah', 'branchId': 'b1', 'startsAt': '2030-01-01T07:00:00Z', 'endsAt': '2030-01-01T15:00:00Z', 'note': ''}], 'minutesThisMonth': 600, 'lateMinThisMonth': 0, 'recent': []},
    '/api/v1/gyms/g1/billing' => {'status': 'due', 'trialEndsOn': '2026-11-01', 'activeMembers': 12, 'unpaid': 499,
        'tier': {'id': 't1', 'nameEn': 'Starter', 'nameAr': 'البداية', 'maxActiveMembers': 100, 'monthlyPrice': 499, 'status': 'active'}, 'nextTier': null, 'tiers': [],
        'invoices': [{'id': 'i1', 'gymId': 'g1', 'month': '2026-12', 'activeMembers': 12, 'tierNameEn': 'Starter', 'tierNameAr': 'البداية', 'amount': 499, 'dueOn': '2026-12-11', 'status': 'due', 'overdue': false, 'paidAt': null, 'method': null, 'reference': null}]},
    '/api/v1/gyms/g1/setup' => {'done': 3, 'total': 4, 'steps': [
        {'key': 'location', 'done': false, 'count': 0, 'optional': false}, {'key': 'plans', 'done': true, 'count': 1, 'optional': false},
        {'key': 'members', 'done': true, 'count': 1, 'optional': false}, {'key': 'team', 'done': true, 'count': 1, 'optional': false},
      ]},
    '/api/v1/gyms/g1/staff/day' => {'date': '2026-12-14', 'items': [
        {'userId': coachId, 'name': 'Rana Desk', 'roles': ['receptionist'], 'shifts': [], 'attendance': [{'id': 'a1', 'userId': coachId, 'name': 'Rana Desk', 'branchId': 'b1', 'shiftId': null, 'clockIn': '2026-12-14T07:20:00Z', 'clockOut': null, 'lateMin': 20, 'method': 'app', 'note': '', 'minutes': null}], 'status': 'in'},
      ]},
    '/api/v1/gyms/g1/shifts' => {'items': []},
    '/api/v1/gyms/g1/payroll' => {'month': '2026-12', 'total': 2600, 'paid': 0, 'adjustments': [], 'items': [
        {'userId': coachId, 'name': 'Rana Desk', 'roles': ['receptionist'], 'monthlySalary': 3000, 'hourlyRate': 0, 'ptCommissionPct': 0, 'classRate': 0, 'minutes': 600, 'hoursPay': 0,
          'shifts': 10, 'shiftsWorked': 9, 'shiftsMissed': 1, 'lateMin': 20, 'ptSessions': 0, 'ptValue': 0, 'ptCommission': 0, 'classesTaught': 0, 'classPay': 0,
          'bonuses': 100, 'deductions': 0, 'advances': 500, 'total': 2600, 'paid': null},
      ]},
    '/api/v1/gyms/g1/reports/branches' => {'month': '2026-12', 'items': [{'branchId': 'b1', 'name': 'Nasr City', 'activeMembers': 12, 'newMembers': 4, 'visits': 40, 'avgDailyVisits': 2.9, 'revenue': 9100, 'expenses': 4000, 'profit': 5100, 'renewalRate': 0.7}]},
    '/api/v1/gyms/g1/reports/retention' => {'avgMonthsStayed': 4.2, 'items': [{'month': '2026-12', 'ended': 10, 'renewed': 7, 'lapsed': 3, 'renewalRate': 0.7, 'newMembers': 4, 'activeAtEnd': 12}]},
    '/api/v1/gyms/g1/reports/heatmap' => {'days': 30, 'max': 5, 'cells': [{'weekday': 1, 'hour': 18, 'visits': 5}]},
    '/api/v1/gyms/g1/reports/staff' => {'month': '2026-12', 'items': [{'userId': coachId, 'name': 'Rana Desk', 'received': 6500, 'payments': 10, 'memberships': 9, 'newMembers': 3, 'ptSold': 1, 'leadsWon': 2}]},
    '/api/v1/gyms/g1/products' => {'items': [
        {'id': 'pr1', 'name': 'Water', 'category': 'drinks', 'price': 10, 'cost': 6, 'stock': 2, 'lowStockAt': 2, 'low': true, 'barcode': null, 'status': 'active'},
        {'id': 'pr2', 'name': 'Locker', 'category': 'services', 'price': 20, 'cost': 0, 'stock': null, 'lowStockAt': 5, 'low': false, 'barcode': null, 'status': 'active'},
      ]},
    '/api/v1/gyms/g1/classes/schedule' => {'items': [zumba()]},
    '/api/v1/gyms/g1/classes' => {'items': [zumba()]},
    '/api/v1/gyms/g1/classes/k1/roster' => {'class': zumba(), 'date': _todayIso(), 'cancelled': false, 'items': [
        {'bookingId': 'bk1', 'memberId': 'gm1', 'fullName': 'Hany Ramzy', 'phone': '+201011112222', 'status': 'booked', 'lateCancel': false, 'createdAt': '2026-12-14T10:00:00Z'},
        {'bookingId': 'bk2', 'memberId': 'gm2', 'fullName': 'Sara Wait', 'phone': null, 'status': 'waitlist', 'lateCancel': false, 'createdAt': '2026-12-14T11:00:00Z'},
      ]},
    '/api/v1/me/gyms/gm1/classes' => {'items': [{...zumba(), 'myBookingId': 'bk1', 'myStatus': 'booked', 'waitlistPosition': null, 'bookable': false}]},
    '/api/v1/me/gyms/gm1/pt' => {'items': [ptSub]},
    '/api/v1/gyms/g1/members/gm1/pt' => {'items': [ptSub]},
    '/api/v1/gyms/g1/pt/sessions' => {'items': [ptSession]},
    '/api/v1/gyms/g1/pt/clients' => {'items': [ptSub]},
    '/api/v1/gyms/g1/pt/coaches' => {'items': [{'userId': coachId, 'name': 'Karim Samir', 'role': 'gym_coach'}]},
    '/api/v1/gyms/g1/pt/packages' => {'items': [{'id': 'pk1', 'nameEn': '12 sessions', 'nameAr': '١٢ جلسة', 'sessions': 12, 'price': 2400, 'validDays': 45, 'status': 'active'}]},
    _ => null,
  };
}

class _SignedIn extends SessionNotifier {
  @override
  Future<Session> build() async => const Session(baseUrl: 'http://test', token: 't', userId: uid);
}

Widget app() {
  final client = MockClient((req) async {
    final body = route(req.method, req.url.path);
    if (body == null) return http.Response(jsonEncode({'error': {'code': 'not_found', 'message': 'nope ${req.url.path}'}}), 404);
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  });
  return ProviderScope(
    overrides: [
      ...platformOverrides,
      sessionProvider.overrideWith(_SignedIn.new),
      apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client)),
      liveEventsProvider.overrideWith((ref) => null),
      positionProvider.overrideWith((ref) async => (29.97, 31.25)),
    ],
    child: const PlatformApp(),
  );
}

void main() {
  setUpAll(() async => initializeDateFormatting());
  setUp(() => SharedPreferences.setMockInitialValues({'app.persona': 'member'}));

  testWidgets('member home, every tab, and a workout render from API data', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    expect(find.text('أهلاً Abo Salah،'), findsOneWidget);
    expect(find.text('رجل'), findsOneWidget); // today's workout
    expect(find.text('من الكوتش'), findsOneWidget);
    expect(find.text('عاداتك النهارده'), findsOneWidget);
    expect(find.text('3/8'), findsOneWidget);
    expect(find.text('1 من 2'), findsOneWidget);
    await t.scrollUntilVisible(find.text('تقدّمي'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('2'), findsWidgets); // unread coach messages
    await t.scrollUntilVisible(find.textContaining('Iron Club'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('زحمة'), findsOneWidget);

    await t.tap(find.byTooltip('أكل').last);
    await t.pumpAndSettle();
    expect(find.text('يومياتك النهارده'), findsOneWidget);
    await t.tap(find.text('يومياتك النهارده'));
    await t.pumpAndSettle();
    expect(find.text('يوميات الأكل'), findsOneWidget);
    expect(find.textContaining('920'), findsWidgets);
    expect(find.text('كشري · 350 ج'), findsOneWidget);
    expect(find.textContaining('المية: 750'), findsOneWidget);
    await t.tap(find.text('سجّل أكل'));
    await t.pumpAndSettle();
    expect(find.text('اوصف أكلك'), findsOneWidget);
    expect(find.text('بيض'), findsOneWidget);
    await t.tap(find.text('اوصف أكلك'));
    await t.pumpAndSettle();
    expect(find.text('صوّر الأكل'), findsOneWidget);
    await t.tapAt(const Offset(10, 10)); // close the sheet
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('Cut 1800'), findsOneWidget); // the coach's meal plan
    expect(find.text('النهارده: 1 من 2 وجبات'), findsOneWidget);
    await t.tap(find.text('Cut 1800'));
    await t.pumpAndSettle();
    expect(find.text('75%'), findsOneWidget);
    expect(find.text('• بيض — 100 جم'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    for (final tab in ['جيمات', 'حسابي', 'تمرين']) {
      await t.tap(find.byTooltip(tab).last);
      await t.pumpAndSettle();
    }
    expect(find.text('التحديات 🏆'), findsOneWidget);
    await t.tap(find.text('December workouts'));
    await t.pumpAndSettle();
    expect(find.text('Abo Salah (إنت)'), findsOneWidget);
    expect(find.text('🥇'), findsOneWidget);
    expect(find.text('انسحب من التحدي'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('جيمات').last);
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Iron Club').first);
    await t.pumpAndSettle();
    expect(find.text('450 ج'), findsOneWidget);
    // The gym's open offer, and the plan's price before and after it.
    expect(find.text('العروض'), findsOneWidget);
    expect(find.text('1200 ج'), findsOneWidget);
    expect(find.text('960 ج'), findsOneWidget);
    expect(find.text('افتح على الخريطة'), findsOneWidget);
    await t.scrollUntilVisible(find.text('اشترك أونلاين'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('اشترك أونلاين'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('الرئيسية').last);
    await t.pumpAndSettle();
    await t.tap(find.text('كوتش').last);
    await t.pumpAndSettle();
    expect(find.text('Karim Samir'), findsWidgets);
    expect(find.text('متابعة الأسبوع'), findsOneWidget);
    expect(find.text('قيّم الكوتش'), findsOneWidget);
    expect(find.text('صور التحوّل بتاعتك'), findsOneWidget);
    expect(find.text('Karim Samir عايز ينشرها على صفحته'), findsOneWidget);
    expect(find.text('وافق'), findsOneWidget);
    await t.tap(find.text('فورم البيانات'));
    await t.pumpAndSettle();
    expect(find.text('الهدف والتمرين'), findsOneWidget);
    await t.dragUntilVisible(find.text('Any supplements?'), find.byType(ListView).last, const Offset(0, -300));
    expect(find.text('Any supplements?'), findsOneWidget);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.text('شات'));
    await t.pumpAndSettle();
    expect(find.text('🎥 فيديو تكنيك: سكوات'), findsOneWidget);
    expect(find.text('شغّل الفيديو'), findsOneWidget);
    expect(find.text('0:12'), findsOneWidget); // the voice note
    expect(find.byTooltip('فويس نوت'), findsOneWidget);
    expect(find.byTooltip('صورة أو فيديو'), findsOneWidget);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();

    await t.tap(find.text('تقدّمي').last);
    await t.pumpAndSettle();
    expect(find.text('9'), findsWidgets);
    expect(find.text('سكوات'), findsOneWidget);
    await t.scrollUntilVisible(find.text('أمامية · 12 سِت'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('خريطة العضلات (آخر 7 أيام)'), findsOneWidget);
    await t.scrollUntilVisible(find.text('تقرير التقدم'), -200, scrollable: find.byType(Scrollable).last);
    await t.pumpAndSettle();
    await t.tap(find.text('تقرير التقدم'));
    await t.pumpAndSettle();
    expect(find.text('-1.5'), findsOneWidget);
    expect(find.text('2150'), findsOneWidget);
    expect(find.text('110 كجم'), findsOneWidget);
    expect(find.text('ابعته على واتساب'), findsOneWidget);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();

    await t.scrollUntilVisible(find.text('ابدأ التمرين'), -200, scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(find.text('ابدأ التمرين'));
    await t.pumpAndSettle();
    await t.tap(find.text('ابدأ التمرين'));
    await t.pumpAndSettle();
    expect(find.byType(WorkoutScreen), findsOneWidget);
    expect(find.text('بالكاميرا'), findsOneWidget);
    expect(find.text('آخر مرة: 12×60، 12×60'), findsOneWidget);
    expect(find.textContaining('جرّب 62.5 كجم × 8'), findsOneWidget);
    await t.tap(find.text('سجّل سِت'));
    await t.pumpAndSettle();
    expect(find.text('كل جنب: 20 + 1.25'), findsOneWidget);
    await t.tap(find.text('حفظ'));
    await t.pumpAndSettle();
    expect(find.text('راحة'), findsOneWidget);
    expect(find.text('1:30'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    expect(find.text('1:29'), findsOneWidget);
    await t.tap(find.byTooltip('تخطي'));
    await t.pump();
    expect(find.text('راحة'), findsNothing);
  });

  testWidgets('first open asks for a role; each role opens its own home', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    expect(find.text('صاحب جيم'), findsOneWidget);
    expect(find.text('سيلز الجيم'), findsOneWidget);

    // Gym owner: revenue, renewal rate, crowd, and the team.
    await t.tap(find.byKey(const ValueKey('persona-owner')));
    await t.pump();
    await t.scrollUntilVisible(find.text('كمّل كصاحب جيم'), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('كمّل كصاحب جيم'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('نسبة التجديد'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('نسبة التجديد'), findsOneWidget);
    expect(find.text('71%'), findsOneWidget);
    expect(find.text('48 جوه'), findsOneWidget);
    await t.tap(find.byTooltip('الفريق').last);
    await t.pumpAndSettle();
    expect(find.text('Rana Desk'), findsOneWidget);
    expect(find.text('ضيف سيلز'), findsOneWidget);

    // Switch to sales from the account page.
    await t.tap(find.byTooltip('حسابي'));
    await t.pumpAndSettle();
    await t.tap(find.text('غيّر دورك'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('persona-sales')));
    await t.pump();
    await t.scrollUntilVisible(find.text('كمّل كسيلز الجيم'), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('كمّل كسيلز الجيم'));
    await t.pumpAndSettle();
    expect(find.text('امسح كود العضو'), findsOneWidget);
    expect(find.text('اشتراك جديد'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Hany Ramzy'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('Hany Ramzy'), findsOneWidget); // latest entry
    expect(find.text('نظرة عامة'), findsNothing); // no revenue for the desk

    // Coach home.
    final container = ProviderScope.containerOf(t.element(find.byType(Scaffold).first));
    await container.read(personaProvider.notifier).choose(Persona.coach);
    await t.pumpAndSettle();
    expect(find.text('4200 ج.م'), findsOneWidget); // income this month
    expect(find.text('عندك 1 طلب تدريب جديد'), findsOneWidget);
    expect(find.text('Omar'), findsOneWidget); // needs attention
    expect(find.text('متابعة مستنية ردك'), findsOneWidget);
    expect(find.text('الاشتراك فاضل 4 يوم'), findsOneWidget);
    expect(find.text('67%'), findsOneWidget);
  });

  testWidgets('coach dashboard shows requests and clients', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('حسابي').last);
    await t.pumpAndSettle();
    await t.tap(find.text('لوحة الكوتش'));
    await t.pumpAndSettle();
    expect(find.byType(CoachDashboard), findsOneWidget);
    expect(find.text('طلبات جديدة'), findsOneWidget);
    expect(find.text('Mona'), findsOneWidget);
    expect(find.text('Omar'), findsOneWidget);
    expect(find.text('#cutting'), findsWidgets);
    expect(find.text('2/3 الأسبوع ده'), findsOneWidget);

    // A client's overview: numbers, private notes and payments.
    await t.tap(find.text('Omar'));
    await t.pumpAndSettle();
    expect(find.text('نظرة عامة'), findsOneWidget);
    expect(find.text('2026-12-18'), findsOneWidget); // paid until
    expect(find.text('فكّره بالتجديد'), findsOneWidget);
    expect(find.text('العادات اليومية · 64%'), findsOneWidget);
    expect(find.text('Steps · 8000 steps'), findsOneWidget);
    await t.dragUntilVisible(find.text('Whey'), find.byType(ListView).last, const Offset(0, -300));
    expect(find.text('Left knee'), findsOneWidget);
    await t.dragUntilVisible(find.text('Knee pain on squats'), find.byType(ListView).last, const Offset(0, -300));
    await t.dragUntilVisible(find.text('2500 ج.م · InstaPay'), find.byType(ListView).last, const Offset(0, -300));
    expect(find.byTooltip('ابعت الإيصال'), findsWidgets);
    await t.ensureVisible(find.text('التغذية'));
    await t.pumpAndSettle();
    await t.tap(find.text('التغذية'));
    await t.pumpAndSettle();
    expect(find.text('Cut 1800'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(find.text('1 يوم متسجل · متوسط 1850 سعر'), findsOneWidget);
    expect(find.byTooltip('تقرير التقدم'), findsOneWidget);
    await t.tap(find.text('اعمل نظام أكل للعميل'));
    await t.pumpAndSettle();
    await t.tap(find.text('نظام جديد من الأول'));
    await t.pumpAndSettle();
    await t.tap(find.text('اقترح نظام'));
    await t.pumpAndSettle();
    expect(find.textContaining('فطار'), findsOneWidget); // the planner filled a day
    expect(find.text('سعرات'), findsWidgets); // target field and the macro bar
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();

    // Program library and income.
    await t.tap(find.byTooltip('مكتبة البرامج'));
    await t.pumpAndSettle();
    expect(find.text('بلوك قوة'), findsOneWidget);
    expect(find.text('1 أيام · اتبعت 3 مرة'), findsOneWidget);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('أدوات البيزنس'));
    await t.pumpAndSettle();
    expect(find.text('SUMMER20'), findsOneWidget);
    await t.tap(find.text('الفورم والدفع'));
    await t.pumpAndSettle();
    expect(find.text('InstaPay karim@instapay'), findsOneWidget);
    await t.ensureVisible(find.text('رسايل أوتوماتيك').last);
    await t.pumpAndSettle();
    await t.tap(find.text('رسايل أوتوماتيك').last);
    await t.pumpAndSettle();
    expect(find.text('رسالة ترحيب'), findsOneWidget);
    expect(find.text('بعد 3 أيام من غير تمرين'), findsOneWidget);
    expect(find.text('اتبعتت 3 مرة في آخر 30 يوم'), findsOneWidget);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('الدخل'));
    await t.pumpAndSettle();
    expect(find.text('4200 ج.م'), findsOneWidget);
    expect(find.text('2500 ج.م'), findsWidgets);
    await t.tap(find.byType(BackButton).last);
    await t.pumpAndSettle();

    await t.tap(find.text('الرسايل'));
    await t.pumpAndSettle();
    expect(find.text('Karim Samir'), findsOneWidget);
    await t.tap(find.text('البروفايل'));
    await t.pumpAndSettle();
    expect(find.text('ظاهر في البحث'), findsOneWidget);
    expect(find.text('http://test/c/karim-fit'), findsOneWidget);
    await t.tap(find.text('صفحتك العامة'));
    await t.pumpAndSettle();
    expect(find.text('شارك صفحتك'), findsOneWidget);
    await t.tap(find.text('التحوّلات'));
    await t.pumpAndSettle();
    expect(find.text('-12 kg in 3 months'), findsOneWidget);
    expect(find.text('منشور'), findsOneWidget);
    await t.tap(find.text('التقييمات'));
    await t.pumpAndSettle();
    expect(find.text('4.5'), findsOneWidget);
    expect(find.text('Best coach in Cairo'), findsOneWidget);
  });

  testWidgets('gym: member strip, my gym, and the gym dashboard', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(app());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('تمرين').last);
    await t.pumpAndSettle();
    expect(find.text('Power Zone'), findsOneWidget); // gym strip on the Train tab
    expect(find.text('1'), findsWidgets); // unread notification
    await t.tap(find.byTooltip('حسابي').last);
    await t.pumpAndSettle();
    await t.tap(find.text('الجيم بتاعي'));
    await t.pumpAndSettle();
    expect(find.text('فاضل 17 يوم'), findsOneWidget);
    expect(find.text('كود الدخول'), findsOneWidget);
    expect(find.text('تدريب شخصي مع Karim Samir'), findsOneWidget);
    expect(find.text('فاضل 8'), findsOneWidget);
    expect(find.textContaining('حصتك الجاية: Zumba'), findsOneWidget);
    await t.tap(find.text('احجز حصة'));
    await t.pumpAndSettle();
    expect(find.text('حاجز ✓'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('لوحة الجيم'), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('لوحة الجيم'));
    await t.pumpAndSettle();
    expect(find.text('جهّز الجيم (3 من 4)'), findsOneWidget);
    expect(find.text('فاتورة GymMate الشهر ده: 499 ج.م'), findsOneWidget);
    expect(find.text('حضور'), findsOneWidget); // clock-in card
    await t.scrollUntilVisible(find.text('أعضاء سارين'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('أعضاء سارين'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Hany Ramzy'), 200,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('Hany Ramzy'), findsOneWidget); // at risk
    await t.tap(find.byTooltip('الأعضاء').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Hany Ramzy'));
    await t.pumpAndSettle();
    expect(find.text('ABCD2345'), findsOneWidget);
    expect(find.text('تجميد'), findsOneWidget);
    await t.scrollUntilVisible(find.text('نكلمه يوم 2026-12-20'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('مكالمة · هيجدد'), findsOneWidget);
    expect(find.text('١٢ جلسة'), findsOneWidget); // PT package in the member file
    expect(find.text('باقي عليه 400 ج.م'), findsOneWidget);
    // Renew with an offer, part paid with a due date for the rest.
    await t.scrollUntilVisible(find.text('تجديد'), -200, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('تجديد'));
    await t.pumpAndSettle();
    await t.tap(find.text('تجديد'));
    await t.pumpAndSettle();
    await t.tap(find.text('شهري'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Ramadan'));
    await t.pumpAndSettle();
    expect(find.text('- 130 ج.م'), findsOneWidget);
    expect(find.text('520 ج.م'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'المدفوع دلوقتي'), '300');
    await t.pumpAndSettle();
    expect(find.text('الباقي 220 ج.م (قسط)'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('الباقات').last);
    await t.pumpAndSettle();
    expect(find.text('شهري'), findsOneWidget);
    await t.tap(find.byTooltip('نظرة عامة').last);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('المبيعات: المهتمين والتجديدات والرسائل'), -200, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('المبيعات: المهتمين والتجديدات والرسائل'));
    await t.pumpAndSettle();
    expect(find.text('تحديات الأعضاء ولوحة المتصدرين'), findsOneWidget);
    await t.tap(find.text('المبيعات: المهتمين والتجديدات والرسائل'));
    await t.pumpAndSettle();
    expect(find.text('Youssef Lead'), findsOneWidget);
    await t.tap(find.text('التجديدات'));
    await t.pumpAndSettle();
    expect(find.text('Hany Ramzy'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    // Classes: today's schedule, then the roster with the waitlist.
    await t.ensureVisible(find.text('الحصص'));
    await t.pumpAndSettle();
    await t.tap(find.text('الحصص'));
    await t.pumpAndSettle();
    expect(find.text('Zumba'), findsOneWidget);
    expect(find.text('فاضل 2'), findsOneWidget);
    await t.tap(find.text('Zumba'));
    await t.pumpAndSettle();
    expect(find.text('Hany Ramzy'), findsOneWidget);
    expect(find.text('قائمة الانتظار'), findsOneWidget);
    expect(find.text('Sara Wait'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('تدريب شخصي'));
    await t.pumpAndSettle();
    await t.tap(find.text('تدريب شخصي'));
    await t.pumpAndSettle();
    expect(find.text('Hany Ramzy'), findsOneWidget); // a session
    await t.tap(find.text('العملاء'));
    await t.pumpAndSettle();
    expect(find.text('فاضل 8'), findsOneWidget); // a client with 8 sessions left
    await t.tap(find.text('الباقات').last);
    await t.pumpAndSettle();
    expect(find.text('١٢ جلسة'), findsOneWidget);    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    // Team: who's in today, then the payroll.
    await t.ensureVisible(find.text('الفريق والمرتبات'));
    await t.pumpAndSettle();
    await t.tap(find.text('الفريق والمرتبات'));
    await t.pumpAndSettle();
    expect(find.text('Rana Desk'), findsOneWidget);
    expect(find.text('موجود'), findsOneWidget);
    await t.tap(find.text('المرتبات'));
    await t.pumpAndSettle();
    expect(find.text('2600 ج.م'), findsWidgets);
    await t.tap(find.text('Rana Desk').last);
    await t.pumpAndSettle();
    expect(find.text('- 500 ج.م'), findsOneWidget);
    expect(find.text('اصرف المرتب'), findsOneWidget);
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('التقارير'));
    await t.pumpAndSettle();
    await t.tap(find.text('التقارير'));
    await t.pumpAndSettle();
    expect(find.text('5100 ج.م'), findsOneWidget);
    expect(find.text('العضو بيفضل في المتوسط 4.2 شهر'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    // Cashier: tap items into the cart.
    await t.ensureVisible(find.text('الكاشير والمخزون'));
    await t.pumpAndSettle();
    await t.tap(find.text('الكاشير والمخزون'));
    await t.pumpAndSettle();
    expect(find.text('متاح 2'), findsOneWidget);
    await t.tap(find.text('Water'));
    await t.tap(find.text('Locker'));
    await t.pumpAndSettle();
    expect(find.text('بيع 30 ج.م'), findsOneWidget);
    expect(find.text('متاح 1'), findsOneWidget);
  });
}
