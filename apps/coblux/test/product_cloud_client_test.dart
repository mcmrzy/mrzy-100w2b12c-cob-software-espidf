import 'dart:convert';
import 'dart:async';
import 'package:coblux/cloud/product_cloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response jsonResponse(String body, int status) => http.Response(
  body,
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test(
    'pending operations and workspace recover only for same account endpoint',
    () async {
      final vault = MemorySessionVault();
      await vault.write({
        '_endpoint': 'https://api.example.test',
        'access_token': 'a',
        'refresh_token': 'r',
        '_workspaceId': 'w',
        'user': {'id': 'u'},
        '_pending': {
          'claim': {'claim_id': 'c', 'status': 'owned_pending_sync'},
        },
      });
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: vault,
      );
      await cloud.restore();
      expect(cloud.workspaceId, 'w');
      expect(cloud.pending['claim']['claim_id'], 'c');
      cloud.configure('https://another.example.test');
      await cloud.restore();
      expect(cloud.authenticated, false);
      expect(cloud.pending, isEmpty);
    },
  );
  test(
    'account switch ignores an old response and refresh never replays network unknown',
    () async {
      final reply = Completer<http.Response>();
      var calls = 0;
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: MemorySessionVault(),
        client: MockClient((r) {
          calls++;
          return reply.future;
        }),
      );
      final request = cloud.request('GET', '/legal', authenticated: false);
      final assertion = expectLater(
        request,
        throwsA(
          isA<CloudException>().having(
            (e) => e.code,
            'code',
            'CONTEXT_CHANGED',
          ),
        ),
      );
      cloud.configure('https://another.example.test');
      reply.complete(jsonResponse(jsonEncode({'ok': true, 'data': {}}), 200));
      await assertion;
      expect(calls, 1);
    },
  );
  test(
    'production rejects loopback HTTP and debug local requires explicit opt in',
    () {
      expect(
        () => ProductCloud(
          endpoint: 'http://127.0.0.1:8090',
          debugMode: false,
          allowLocal: true,
        ),
        throwsArgumentError,
      );
      expect(
        () => ProductCloud(endpoint: 'http://127.0.0.1:8090', debugMode: true),
        throwsArgumentError,
      );
      expect(
        ProductCloud(
          endpoint: 'http://127.0.0.1:8090',
          debugMode: true,
          allowLocal: true,
        ).configured,
        true,
      );
    },
  );
  test(
    'OTP registration sends unchecked terms only after user consent and errors never authenticate',
    () async {
      final seen = <http.Request>[];
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: MemorySessionVault(),
        client: MockClient((r) async {
          seen.add(r);
          return jsonResponse(
            jsonEncode({
              'ok': false,
              'error': {'code': 'OTP_INVALID', 'message': '验证码错误'},
            }),
            400,
          );
        }),
      );
      await expectLater(
        cloud.register('c1', '123456', '摄影师', termsAccepted: false),
        throwsArgumentError,
      );
      expect(seen, isEmpty);
      await expectLater(
        cloud.register('c1', '123456', '摄影师', termsAccepted: true),
        throwsA(
          isA<CloudException>().having((e) => e.code, 'code', 'OTP_INVALID'),
        ),
      );
      expect(cloud.authenticated, false);
      expect(jsonDecode(seen.single.body)['terms_accepted'], true);
    },
  );
  test(
    'concurrent access expiry refreshes once and retries with rotated token',
    () async {
      var refreshes = 0;
      final vault = MemorySessionVault();
      await vault.write({
        '_endpoint': 'https://api.example.test',
        'access_token': 'old',
        'refresh_token': 'refresh',
        'user': {'id': 'u'},
      });
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: vault,
        client: MockClient((r) async {
          if (r.url.path.endsWith('/auth/refresh')) {
            refreshes++;
            return jsonResponse(
              jsonEncode({
                'ok': true,
                'data': {
                  'access_token': 'new',
                  'refresh_token': 'rotated',
                  'user': {'id': 'u'},
                },
              }),
              200,
            );
          }
          if (r.headers['authorization'] == 'Bearer old') {
            return jsonResponse(
              jsonEncode({
                'ok': false,
                'error': {'code': 'TOKEN_EXPIRED', 'message': 'expired'},
              }),
              401,
            );
          }
          return jsonResponse(
            jsonEncode({
              'ok': true,
              'data': {'id': 'u'},
            }),
            200,
          );
        }),
      );
      await cloud.restore();
      await Future.wait([
        cloud.request('GET', '/account'),
        cloud.request('GET', '/account'),
      ]);
      expect(refreshes, 1);
      expect((await vault.read())!['refresh_token'], 'rotated');
    },
  );
}
