import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmate/platform/api/api_client.dart';
import 'package:gymmate/platform/gym/offline.dart';
import 'package:gymmate/platform/state.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('scans saved offline are kept, then sent with their time once back online', () async {
    var online = false;
    final sent = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      if (!online) throw http.ClientException('offline');
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      sent.add(body);
      return http.Response(jsonEncode({'result': body['code'] == 'BAD' ? 'invalid_code' : 'ok'}), 200, headers: {'content-type': 'application/json'});
    });
    final c = ProviderContainer(overrides: [apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client))]);
    addTearDown(c.dispose);
    final q = c.read(deskQueueProvider.notifier);
    await Future<void>.delayed(Duration.zero);
    await q.add(gymId: 'g1', branchId: 'b1', code: 'GM1.a.b.c');
    await q.add(gymId: 'g1', branchId: 'b1', code: 'BAD');
    expect(c.read(deskQueueProvider), hasLength(2));

    // Still offline: nothing is lost.
    expect(await q.flush(), (sent: 0, ok: 0, refused: 0));
    expect(c.read(deskQueueProvider), hasLength(2));

    // A fresh app start reads the saved scans back.
    final c2 = ProviderContainer(overrides: [apiProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test', token: 't', client: client))]);
    addTearDown(c2.dispose);
    c2.read(deskQueueProvider);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c2.read(deskQueueProvider), hasLength(2));

    online = true;
    expect(await c2.read(deskQueueProvider.notifier).flush(), (sent: 2, ok: 1, refused: 0));
    expect(c2.read(deskQueueProvider), isEmpty);
    expect(sent.first['offlineAt'], isA<String>());
    expect(sent.first['branchId'], 'b1');
  });
}
