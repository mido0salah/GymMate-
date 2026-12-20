import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/api_client.dart';
import 'api/models.dart';
import 'auth/supabase_auth.dart';
import 'push.dart';

/// Server address (dev builds can set it at build time with
/// --dart-define=API_URL=http://192.168.1.20:8080, or type it on sign-in).
const defaultApiUrl = String.fromEnvironment('API_URL', defaultValue: '');

class Session {
  const Session({required this.baseUrl, this.token, this.userId});
  final String baseUrl;
  final String? token;
  final String? userId;
  bool get signedIn => token != null && userId != null;
}

/// Production sign-in when the build has a Supabase project; otherwise the dev email sign-in.
final supabaseAuthProvider = Provider<SupabaseAuth>((ref) => SupabaseAuth(url: supabaseUrl, anonKey: supabaseAnonKey));

class SessionNotifier extends AsyncNotifier<Session> {
  static const _kUrl = 'api.baseUrl', _kToken = 'api.token', _kUser = 'api.userId', _kRefresh = 'api.refresh', _kExpires = 'api.expires';
  Timer? _timer;

  @override
  Future<Session> build() async {
    ref.onDispose(() => _timer?.cancel());
    final p = await SharedPreferences.getInstance();
    var s = Session(baseUrl: p.getString(_kUrl) ?? defaultApiUrl, token: p.getString(_kToken), userId: p.getString(_kUser));
    final refresh = p.getString(_kRefresh);
    final expires = DateTime.tryParse(p.getString(_kExpires) ?? '');
    if (s.signedIn && refresh != null && expires != null) {
      if (expires.isBefore(DateTime.now().add(const Duration(minutes: 2)))) {
        try {
          s = await _store(await ref.read(supabaseAuthProvider).refresh(refresh), s.baseUrl);
        } on ApiException catch (e) {
          // Offline: keep the old token and try later. Refused: sign in again.
          if (!e.isNetwork) return Session(baseUrl: s.baseUrl);
          _schedule(DateTime.now().add(const Duration(minutes: 1)));
        }
      } else {
        _schedule(expires);
      }
    }
    return s;
  }

  void _schedule(DateTime expiresAt) {
    _timer?.cancel();
    final wait = expiresAt.difference(DateTime.now()) - const Duration(minutes: 2);
    _timer = Timer(wait.isNegative ? Duration.zero : wait, () => refreshToken());
  }

  Future<Session> _store(AuthTokens t, String baseUrl) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kUrl, baseUrl);
    await p.setString(_kToken, t.accessToken);
    await p.setString(_kUser, t.userId);
    await p.setString(_kRefresh, t.refreshToken);
    await p.setString(_kExpires, t.expiresAt.toIso8601String());
    _schedule(t.expiresAt);
    return Session(baseUrl: baseUrl, token: t.accessToken, userId: t.userId);
  }

  /// Gets a new access token. Returns false when the person must sign in again.
  Future<bool> refreshToken() async {
    final p = await SharedPreferences.getInstance();
    final refresh = p.getString(_kRefresh);
    if (refresh == null) return false;
    try {
      state = AsyncData(await _store(await ref.read(supabaseAuthProvider).refresh(refresh), state.value?.baseUrl ?? defaultApiUrl));
      return true;
    } on ApiException catch (e) {
      if (e.isNetwork) {
        _schedule(DateTime.now().add(const Duration(minutes: 3)));
        return false;
      }
      await signOut();
      return false;
    }
  }

  /// Production: send a one-time code to an email or phone.
  Future<void> sendCode(String target) => ref.read(supabaseAuthProvider).sendCode(target);

  /// Production: check the code and keep the session.
  Future<void> verifyCode(String target, String code) async {
    final t = await ref.read(supabaseAuthProvider).verify(target, code);
    state = AsyncData(await _store(t, defaultApiUrl));
  }

  /// Development sign-in: the server must run with DEV_LOGIN=true.
  Future<void> devSignIn({required String baseUrl, required String email, String? name}) async {
    final url = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final res = await ApiClient(baseUrl: url).post('/dev/login', {
      'email': email.trim(),
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
    }) as Map<String, dynamic>;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kUrl, url);
    await p.setString(_kToken, res['accessToken'] as String);
    await p.setString(_kUser, res['userId'] as String);
    state = AsyncData(Session(baseUrl: url, token: res['accessToken'] as String, userId: res['userId'] as String));
  }

  Future<void> signOut() async {
    _timer?.cancel();
    final p = await SharedPreferences.getInstance();
    final token = p.getString(_kToken);
    if (token != null && Push.ready) {
      final api = ApiClient(baseUrl: state.value?.baseUrl ?? defaultApiUrl, token: token);
      await Push.unregister(api);
      api.close();
    }
    if (token != null && p.getString(_kRefresh) != null) unawaited(ref.read(supabaseAuthProvider).signOut(token));
    for (final k in [_kToken, _kUser, _kRefresh, _kExpires]) {
      await p.remove(k);
    }
    state = AsyncData(Session(baseUrl: state.value?.baseUrl ?? defaultApiUrl));
  }
}

final sessionProvider = AsyncNotifierProvider<SessionNotifier, Session>(SessionNotifier.new);

final apiProvider = Provider<ApiClient>((ref) {
  final s = ref.watch(sessionProvider).value;
  final c = ApiClient(baseUrl: s?.baseUrl ?? defaultApiUrl, token: s?.token);
  ref.onDispose(c.close);
  return c;
});

// ------------------------------------------------------------------ data

final meProvider = FutureProvider<Me?>((ref) async {
  final s = ref.watch(sessionProvider).value;
  if (s == null || !s.signedIn) return null;
  try {
    return Me(await ref.watch(apiProvider).get('/me') as Map<String, dynamic>);
  } on ApiException catch (e) {
    if (e.status == 401) {
      // An expired token is refreshed (which rebuilds this provider); otherwise sign in again.
      if (!await ref.read(sessionProvider.notifier).refreshToken()) await ref.read(sessionProvider.notifier).signOut();
      return null;
    }
    rethrow;
  }
});

final programsProvider = FutureProvider<List<Program>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/programs') as Map;
  return [for (final p in r['items'] as List) Program(p as Map<String, dynamic>)];
});

final programProvider = FutureProvider.family<Program, String>((ref, id) async {
  return Program(await ref.watch(apiProvider).get('/me/programs/$id') as Map<String, dynamic>);
});

final activeProgramProvider = FutureProvider<Program?>((ref) async {
  final list = await ref.watch(programsProvider.future);
  final active = list.where((p) => p.isActive).firstOrNull;
  if (active == null) return null;
  return ref.watch(programProvider(active.id).future);
});

final templatesProvider = FutureProvider<List<Program>>((ref) async {
  final r = await ref.watch(apiProvider).get('/program-templates') as Map;
  return [for (final p in r['items'] as List) Program(p as Map<String, dynamic>)];
});

/// Data about a member: their own (`/me`) or a coach's client's.
String subjectBase(String? clientId) => clientId == null ? '/me' : '/coach/clients/$clientId';

final workoutsProvider = FutureProvider.family<List<WorkoutItem>, String?>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('${subjectBase(clientId)}/workouts', query: {'limit': 30}) as Map;
  return [for (final w in r['items'] as List) WorkoutItem(w as Map<String, dynamic>)];
});

final summaryProvider = FutureProvider.family<ProgressSummary, String?>((ref, clientId) async {
  final tz = DateTime.now().timeZoneOffset;
  return ProgressSummary(await ref.watch(apiProvider).get('${subjectBase(clientId)}/progress/summary', query: {
    'weeks': 8,
    'tz': _ianaGuess(tz),
  }) as Map<String, dynamic>);
});

final recordsProvider = FutureProvider.family<List<PersonalRecord>, String?>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('${subjectBase(clientId)}/personal-records') as Map;
  return [for (final x in r['items'] as List) PersonalRecord(x as Map<String, dynamic>)];
});

final measurementsProvider = FutureProvider.family<List<Measurement>, String?>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('${subjectBase(clientId)}/measurements') as Map;
  return [for (final x in r['items'] as List) Measurement(x as Map<String, dynamic>)];
});

// Coaching, member side
final myCoachesProvider = FutureProvider<List<CoachLink>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/coaches') as Map;
  return [for (final x in r['items'] as List) CoachLink(x as Map<String, dynamic>)];
});

final coachSearchProvider = FutureProvider.family<List<CoachProfile>, String?>((ref, specialty) async {
  final r = await ref.watch(apiProvider).get('/coaches', query: {'specialty': specialty}) as Map;
  return [for (final x in r['items'] as List) CoachProfile(x as Map<String, dynamic>)];
});

final myCheckinsProvider = FutureProvider.family<List<Checkin>, String>((ref, linkId) async {
  final r = await ref.watch(apiProvider).get('/me/coaches/$linkId/checkins') as Map;
  return [for (final x in r['items'] as List) Checkin(x as Map<String, dynamic>)];
});

// Coaching, coach side
final myCoachProfileProvider = FutureProvider<CoachProfile?>((ref) async {
  try {
    return CoachProfile(await ref.watch(apiProvider).get('/coach/profile') as Map<String, dynamic>);
  } on ApiException catch (e) {
    if (e.status == 404) return null;
    rethrow;
  }
});

final coachClientsProvider = FutureProvider<List<CoachLink>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/clients') as Map;
  return [for (final x in r['items'] as List) CoachLink(x as Map<String, dynamic>)];
});

final clientCheckinsProvider = FutureProvider.family<List<Checkin>, String>((ref, clientId) async {
  final r = await ref.watch(apiProvider).get('/coach/clients/$clientId/checkins') as Map;
  return [for (final x in r['items'] as List) Checkin(x as Map<String, dynamic>)];
});

// Chat
final conversationsProvider = FutureProvider<List<Conversation>>((ref) async {
  final r = await ref.watch(apiProvider).get('/conversations') as Map;
  return [for (final x in r['items'] as List) Conversation(x as Map<String, dynamic>)];
});

final unreadCountProvider = Provider<int>((ref) {
  final list = ref.watch(conversationsProvider).value ?? const [];
  return list.fold(0, (a, c) => a + c.unread);
});

/// The server needs an IANA zone for weekly buckets; Egypt is the default
/// market, so fall back to Africa/Cairo when the offset matches it.
String _ianaGuess(Duration offset) {
  final h = offset.inMinutes / 60;
  if (h == 2 || h == 3) return 'Africa/Cairo';
  if (h == 0) return 'UTC';
  if (h == 4) return 'Asia/Dubai';
  return 'Africa/Cairo';
}

// ------------------------------------------------------------- real time

/// Keeps one live connection to `/events` while signed in and refreshes the
/// affected data when something changes. Reconnects with backoff.
class LiveEvents {
  LiveEvents(this.ref);
  final Ref ref;
  final _controller = StreamController<(String, Map<String, dynamic>)>.broadcast();
  StreamSubscription<void>? _sub;
  bool _stopped = false;
  int _attempt = 0;

  Stream<(String, Map<String, dynamic>)> get stream => _controller.stream;

  void start() {
    if (_stopped) return;
    final api = ref.read(apiProvider);
    _sub = api.events().listen(
      (e) {
        _attempt = 0;
        _controller.add(e);
        switch (e.$1) {
          case 'message.created':
            ref.invalidate(conversationsProvider);
          case 'program.assigned' || 'program.updated':
            ref.invalidate(programsProvider);
          case 'checkin.replied':
            ref.invalidate(myCheckinsProvider);
          case 'checkin.submitted':
            ref.invalidate(clientCheckinsProvider);
          case 'notification.created':
            ref.invalidate(notificationsProvider);
            ref.invalidate(myGymsProvider);
          case 'coach.invited' || 'coach.requested' || 'coach.link_changed':
            ref.invalidate(myCoachesProvider);
            ref.invalidate(coachClientsProvider);
            ref.invalidate(conversationsProvider);
        }
      },
      onError: (_) => _retry(),
      onDone: _retry,
      cancelOnError: true,
    );
  }

  void _retry() {
    if (_stopped) return;
    final secs = min(30, 1 << min(_attempt++, 5));
    Future.delayed(Duration(seconds: secs), start);
  }

  void stop() {
    _stopped = true;
    _sub?.cancel();
    _controller.close();
  }
}

final liveEventsProvider = Provider<LiveEvents?>((ref) {
  final s = ref.watch(sessionProvider).value;
  if (s == null || !s.signedIn) return null;
  final live = LiveEvents(ref)..start();
  ref.onDispose(live.stop);
  return live;
});

// ------------------------------------------------------- offline outbox

/// Finished workouts wait here until the server confirms them. Each has a
/// clientId, so sending twice never creates a duplicate.
class Outbox {
  static const _k = 'outbox.workouts';

  static Future<List<Map<String, dynamic>>> pending() async {
    final p = await SharedPreferences.getInstance();
    return [for (final s in p.getStringList(_k) ?? const <String>[]) jsonDecode(s) as Map<String, dynamic>];
  }

  static Future<void> add(String clientId, Map<String, dynamic> body) async {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList(_k) ?? <String>[];
    list.removeWhere((s) => (jsonDecode(s) as Map)['clientId'] == clientId);
    list.add(jsonEncode({'clientId': clientId, 'body': body}));
    await p.setStringList(_k, list);
  }

  static Future<void> remove(String clientId) async {
    final p = await SharedPreferences.getInstance();
    final list = p.getStringList(_k) ?? <String>[];
    list.removeWhere((s) => (jsonDecode(s) as Map)['clientId'] == clientId);
    await p.setStringList(_k, list);
  }

  /// Sends one workout. Returns the server's answer, or null if it's queued
  /// for later because the phone is offline.
  static Future<Map<String, dynamic>?> send(ApiClient api, String clientId, Map<String, dynamic> body) async {
    await add(clientId, body);
    try {
      final res = await api.put('/me/workouts/$clientId', body) as Map<String, dynamic>;
      await remove(clientId);
      return res;
    } on ApiException catch (e) {
      if (e.isNetwork || e.status >= 500) return null;
      await remove(clientId); // rejected for good; don't retry forever
      rethrow;
    }
  }

  /// Retries everything queued. Returns how many were sent.
  static Future<int> flush(ApiClient api) async {
    var sent = 0;
    for (final item in await pending()) {
      try {
        await send(api, item['clientId'] as String, (item['body'] as Map).cast<String, dynamic>());
        sent++;
      } catch (_) {}
    }
    return sent;
  }
}

String newId() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

// ------------------------------------------------------------------ gyms

final myGymsProvider = FutureProvider<List<MyGym>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/gyms') as Map;
  return [for (final x in r['items'] as List) MyGym(x as Map<String, dynamic>)];
});

final notificationsProvider = FutureProvider<(List<AppNotification>, int)>((ref) async {
  final lang = ref.watch(meProvider).value?.language ?? 'ar';
  final r = await ref.watch(apiProvider).get('/me/notifications', query: {'lang': lang}) as Map;
  return ([for (final x in r['items'] as List) AppNotification(x as Map<String, dynamic>)], r['unread'] as int);
});

final staffGymsProvider = FutureProvider<List<GymInfo>>((ref) async {
  final r = await ref.watch(apiProvider).get('/gyms') as Map;
  return [for (final x in r['items'] as List) GymInfo(x as Map<String, dynamic>)];
});

final branchesProvider = FutureProvider.family<List<Branch>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/branches') as Map;
  return [for (final x in r['items'] as List) Branch(x as Map<String, dynamic>)];
});

final plansProvider = FutureProvider.family<List<Plan>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/plans') as Map;
  return [for (final x in r['items'] as List) Plan(x as Map<String, dynamic>)];
});

typedef MemberQuery = ({String gymId, String filter, String q});
final gymMembersProvider = FutureProvider.family<List<GymMember>, MemberQuery>((ref, q) async {
  final r = await ref.watch(apiProvider).get('/gyms/${q.gymId}/members', query: {
    'filter': q.filter,
    'q': q.q.isEmpty ? null : q.q,
    'limit': 100,
  }) as Map;
  return [for (final x in r['items'] as List) GymMember(x as Map<String, dynamic>)];
});

final gymMemberProvider = FutureProvider.family<GymMember, ({String gymId, String memberId})>((ref, k) async {
  return GymMember(await ref.watch(apiProvider).get('/gyms/${k.gymId}/members/${k.memberId}') as Map<String, dynamic>);
});

final gymReportProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, gymId) async {
  return await ref.watch(apiProvider).get('/gyms/$gymId/reports/overview') as Map<String, dynamic>;
});

// ------------------------------------------------------------------ payments

final coachPackagesProvider = FutureProvider.family<(List<CoachPackage>, bool), String>((ref, coachId) async {
  final r = await ref.watch(apiProvider).get('/coaches/$coachId/packages') as Map;
  return ([for (final x in r['items'] as List) CoachPackage(x as Map<String, dynamic>)], r['paymentsEnabled'] as bool);
});

final myPackagesProvider = FutureProvider<List<CoachPackage>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/packages') as Map;
  return [for (final x in r['items'] as List) CoachPackage(x as Map<String, dynamic>)];
});

final onlinePlansProvider = FutureProvider.family<(List<OnlinePlan>, bool), String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/online-plans') as Map;
  return ([for (final x in r['items'] as List) OnlinePlan(x as Map<String, dynamic>)], r['paymentsEnabled'] as bool);
});

final myOrdersProvider = FutureProvider<List<Order>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/orders', query: {'limit': 50}) as Map;
  return [for (final x in r['items'] as List) Order(x as Map<String, dynamic>)];
});

/// `coach` or a gym id.
final walletProvider = FutureProvider.family<Wallet, String>((ref, account) async {
  final path = account == 'coach' ? '/coach/wallet' : account == 'seller' ? '/seller/wallet' : '/gyms/$account/wallet';
  return Wallet(await ref.watch(apiProvider).get(path) as Map<String, dynamic>);
});

// ------------------------------------------------------------------ discovery

/// One branch in the public gym list.
class GymCard {
  GymCard(this.json);
  final Map<String, dynamic> json;
  String get gymId => json['gymId'] as String;
  String get gymName => json['gymName'] as String;
  String get branchName => json['branchName'] as String;
  String get title => gymName == branchName ? gymName : '$gymName · $branchName';
  String get address => json['address'] as String? ?? '';
  String get city => json['city'] as String? ?? '';
  double? get latitude => (json['latitude'] as num?)?.toDouble();
  double? get longitude => (json['longitude'] as num?)?.toDouble();
  int? get distanceM => (json['distanceM'] as num?)?.toInt();
  List<String> get photoUrls => [for (final u in json['photoUrls'] as List? ?? const []) u as String];
  String get crowdLevel => (json['crowd'] as Map)['level'] as String;
  int get inside => ((json['crowd'] as Map)['inside'] as num).toInt();
  List<Map<String, dynamic>> get plans => [for (final p in json['plans'] as List? ?? const []) p as Map<String, dynamic>];
  /// Lowest price, after any open offer.
  num? get fromPrice => plans.isEmpty ? null : plans.map(planPrice).reduce((a, b) => a < b ? a : b);

  /// Open offers the gym runs today (no code needed).
  List<Map<String, dynamic>> get offers => [for (final o in json['offers'] as List? ?? const []) o as Map<String, dynamic>];
  bool get sellsOnline => plans.any((p) => p['sellOnline'] == true);

  /// A plan's price after its offer, if it has one.
  static num planPrice(Map<String, dynamic> p) => (p['offerPrice'] as num?) ?? p['price'] as num;
}

final discoverGymsProvider = FutureProvider.family<List<GymCard>, ({double? lat, double? lng, String q})>((ref, k) async {
  final r = await ref.watch(apiProvider).get('/discover/gyms', query: {
    if (k.lat != null) 'lat': k.lat,
    if (k.lng != null) 'lng': k.lng,
    if (k.q.isNotEmpty) 'q': k.q,
  }) as Map;
  return [for (final x in r['items'] as List) GymCard(x as Map<String, dynamic>)];
});

final gymStaffProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/staff') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

final gymCheckInsProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, gymId) async {
  final r = await ref.watch(apiProvider).get('/gyms/$gymId/check-ins', query: {'limit': 20}) as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
