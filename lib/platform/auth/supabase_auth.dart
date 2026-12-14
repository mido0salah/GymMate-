import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api/api_client.dart';

/// Supabase project for production sign-in, set at build time:
/// --dart-define=SUPABASE_URL=https://xyz.supabase.co --dart-define=SUPABASE_ANON_KEY=...
const supabaseUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: '');
const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

class AuthTokens {
  const AuthTokens({required this.accessToken, required this.refreshToken, required this.expiresAt, required this.userId});
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String userId;

  factory AuthTokens.fromJson(Map<String, dynamic> j) => AuthTokens(
        accessToken: j['access_token'] as String,
        refreshToken: j['refresh_token'] as String,
        expiresAt: DateTime.now().add(Duration(seconds: (j['expires_in'] as num?)?.toInt() ?? 3600)),
        userId: (j['user'] as Map)['id'] as String,
      );
}

/// One-time-code sign-in against Supabase Auth's REST API (no SDK needed):
/// a 6-digit code by email or SMS, then short-lived access tokens that the
/// GymMate API verifies, refreshed with the refresh token.
class SupabaseAuth {
  SupabaseAuth({required this.url, required this.anonKey, http.Client? client}) : _http = client ?? http.Client();
  final String url;
  final String anonKey;
  final http.Client _http;

  bool get configured => url.isNotEmpty && anonKey.isNotEmpty;

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body, {String? bearer}) async {
    http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse('${url.replaceAll(RegExp(r'/+$'), '')}/auth/v1$path'),
            headers: {'apikey': anonKey, 'content-type': 'application/json', if (bearer != null) 'authorization': 'Bearer $bearer'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw ApiException(0, 'network', "Can't reach the sign-in server");
    }
    final text = utf8.decode(res.bodyBytes);
    final json = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    if (res.statusCode >= 200 && res.statusCode < 300) return json is Map<String, dynamic> ? json : <String, dynamic>{};
    final m = json is Map ? json : const {};
    final code = '${m['error_code'] ?? m['code'] ?? m['error'] ?? 'auth_error'}';
    throw ApiException(res.statusCode, code, '${m['msg'] ?? m['error_description'] ?? m['message'] ?? 'Sign-in failed'}');
  }

  /// Sends a 6-digit code. [target] is an email or a phone in +20... format.
  Future<void> sendCode(String target) =>
      _post('/otp', {if (target.contains('@')) 'email': target else 'phone': target, 'create_user': true});

  Future<AuthTokens> verify(String target, String code) async {
    final r = await _post('/verify', {
      if (target.contains('@')) ...{'email': target, 'type': 'email'} else ...{'phone': target, 'type': 'sms'},
      'token': code,
    });
    return AuthTokens.fromJson(r);
  }

  Future<AuthTokens> refresh(String refreshToken) async => AuthTokens.fromJson(await _post('/token?grant_type=refresh_token', {'refresh_token': refreshToken}));

  Future<void> signOut(String accessToken) async {
    try {
      await _post('/logout', {}, bearer: accessToken);
    } catch (_) {
      // Signing out locally is what matters.
    }
  }
}
