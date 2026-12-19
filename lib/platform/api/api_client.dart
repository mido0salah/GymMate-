import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Sent as x-app-version; keep in step with `version:` in pubspec.yaml.
const appVersion = '1.0.0';

/// An error from the GymMate API, with the server's code and readable message.
class ApiException implements Exception {
  ApiException(this.status, this.code, this.message);
  final int status;
  final String code;
  final String message;

  /// No response at all (offline, server down, wrong address).
  bool get isNetwork => status == 0;

  @override
  String toString() => message;
}

/// Thin JSON client for `/api/v1`. Every call sends the bearer token.
class ApiClient {
  ApiClient({required this.baseUrl, this.token, http.Client? client}) : _http = client ?? http.Client();

  final String baseUrl;
  final String? token;
  final http.Client _http;

  static const _timeout = Duration(seconds: 20);

  /// Set when the server says this app version is too old (HTTP 426).
  static final updateRequired = ValueNotifier<bool>(false);

  Uri uri(String path, [Map<String, Object?>? query]) {
    final q = <String, String>{
      for (final e in (query ?? const {}).entries)
        if (e.value != null) e.key: '${e.value}',
    };
    final base = baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;
    return Uri.parse('$base/api/v1$path').replace(queryParameters: q.isEmpty ? null : q);
  }

  Map<String, String> get headers => {
        'accept': 'application/json',
        'x-app-version': appVersion,
        if (token != null) 'authorization': 'Bearer $token',
      };

  Future<dynamic> get(String path, {Map<String, Object?>? query}) => _send('GET', path, query: query);
  Future<dynamic> post(String path, [Object? body]) => _send('POST', path, body: body);
  Future<dynamic> put(String path, [Object? body]) => _send('PUT', path, body: body);
  Future<dynamic> patch(String path, [Object? body]) => _send('PATCH', path, body: body);
  Future<dynamic> delete(String path, [Object? body]) => _send('DELETE', path, body: body);

  /// PUTs file bytes to a one-time storage URL the API handed out.
  Future<void> uploadTo(String url, List<int> bytes, String contentType) async {
    final req = http.Request('PUT', Uri.parse(url))
      ..headers['content-type'] = contentType
      ..bodyBytes = bytes;
    http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(const Duration(minutes: 3)));
    } on TimeoutException {
      throw ApiException(0, 'timeout', 'The upload took too long');
    } catch (_) {
      throw ApiException(0, 'network', "Can't reach the server");
    }
    if (res.statusCode < 200 || res.statusCode >= 300) throw ApiException(res.statusCode, 'upload_failed', 'The upload failed (${res.statusCode})');
  }

  Future<dynamic> _send(String method, String path, {Object? body, Map<String, Object?>? query}) async {
    final req = http.Request(method, uri(path, query))..headers.addAll(headers);
    if (body != null) {
      req.headers['content-type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(_timeout));
    } on TimeoutException {
      throw ApiException(0, 'timeout', 'The server took too long to answer');
    } catch (_) {
      throw ApiException(0, 'network', "Can't reach the server");
    }
    final text = utf8.decode(res.bodyBytes);
    final json = text.isEmpty ? null : jsonDecode(text);
    if (res.statusCode >= 200 && res.statusCode < 300) return json;
    if (res.statusCode == 426) updateRequired.value = true;
    final err = json is Map && json['error'] is Map ? json['error'] as Map : const {};
    throw ApiException(res.statusCode, '${err['code'] ?? 'error'}', '${err['message'] ?? 'Request failed (${res.statusCode})'}');
  }

  /// Server-sent events from `/events`, as (type, data) pairs. Ends when the
  /// connection drops; the caller reconnects.
  Stream<(String, Map<String, dynamic>)> events() async* {
    final req = http.Request('GET', uri('/events'))
      ..headers.addAll(headers)
      ..headers['accept'] = 'text/event-stream';
    final res = await _http.send(req);
    if (res.statusCode != 200) throw ApiException(res.statusCode, 'events', 'Live updates unavailable');
    var type = 'message';
    final data = StringBuffer();
    await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (data.isNotEmpty) {
          final decoded = jsonDecode(data.toString());
          if (decoded is Map<String, dynamic>) yield (type, decoded);
        }
        type = 'message';
        data.clear();
      } else if (line.startsWith('event:')) {
        type = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        data.write(line.substring(5).trim());
      }
    }
  }

  void close() => _http.close();
}
