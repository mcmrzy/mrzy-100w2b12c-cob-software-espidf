import 'dart:async';
import 'dart:convert';

import 'package:coblux/mesh_discovery.dart';
import 'package:coblux/mesh_gateway.dart';
import 'package:coblux/pages/mesh_control.dart';
import 'package:coblux/ui_theme.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _code = 'aabbccddeeff00112233445566778899';
final _binaryKey = List.generate(
  16,
  (i) => int.parse(_code.substring(i * 2, i * 2 + 2), radix: 16),
);
const _identity = MeshGatewayIdentity(id: 'abc123', group: 7);
final _gateway = MeshGatewayCandidate(
  address: MeshGatewayAddress.parse('192.168.1.25'),
  name: 'CobLux-abc123',
  identity: _identity,
);

MeshGatewayCandidate _movedGateway(String address) => MeshGatewayCandidate(
  address: MeshGatewayAddress.parse(address),
  name: _gateway.name,
  identity: _identity,
);

String _proof(String nonce, String address, int port) =>
    Hmac(sha256, _binaryKey)
        .convert(
          ascii.encode('coblux-mesh-proof:$nonce:abc123:7:$address:$port'),
        )
        .toString();

class _MemoryPairingStore extends MeshGatewayPairingStore {
  MeshPairedGateway? saved;

  @override
  Future<MeshGatewayCode?> codeFor(MeshGatewayIdentity identity) async =>
      identity.id == saved?.identity.id &&
          identity.group == saved?.identity.group
      ? saved?.code
      : null;

  @override
  Future<MeshPairedGateway?> last() async => saved;

  @override
  Future<void> remember(MeshPairedGateway gateway) async => saved = gateway;
}

void main() {
  testWidgets('shows a group picker when multiple gateways are visible', (
    tester,
  ) async {
    final client = MeshGatewayClient(
      httpClient: MockClient((_) async {
        fail('A group without authorization should not trigger a request.');
      }),
    );
    addTearDown(client.close);
    final second = MeshGatewayCandidate.fromDiscovery({
      'address': '192.168.1.26',
      'port': 8080,
      'name': 'CobLux-DEF456',
      'id': 'DEF456',
      'group': 8,
    })!;
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: MeshControlPage(
          client: client,
          pairingStore: _MemoryPairingStore(),
          discover: () async => [_gateway, second],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mesh-key')), findsNothing);
    await tester.tap(find.byKey(const Key('mesh-gateway-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('组 8 · CobLux-def456').last);
    await tester.pumpAndSettle();
    expect(find.text('灯组 8 · CobLux-def456'), findsOneWidget);
    expect(find.byKey(const Key('mesh-key')), findsOneWidget);
  });

  testWidgets(
    'discovers one group, authorizes once, and resumes without editing fields',
    (tester) async {
      final requests = <http.Request>[];
      final store = _MemoryPairingStore();
      var moved = false;
      final client = MeshGatewayClient(
        httpClient: MockClient((request) async {
          requests.add(request);
          switch (request.url.path) {
            case '/api/mesh/proof':
              expect(request.headers['authorization'], isNull);
              if (moved && request.url.host == '192.168.1.25') {
                return http.Response('', 503);
              }
              final nonce = request.url.queryParameters['nonce']!;
              expect(nonce, matches(r'^[0-9a-f]{32}$'));
              final proof = _proof(nonce, request.url.host, request.url.port);
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'id': 'abc123',
                  'group': 7,
                  'proof': proof,
                }),
                200,
              );
            case '/api/mesh/status':
              expect(request.headers['authorization'], 'Bearer $_code');
              return http.Response(
                '{"ok":true,"group":7,"enabled":true,"active":false,"channel":6,"effect":"steady","sequence":0}',
                200,
              );
            case '/api/mesh/lights':
              expect(request.headers['authorization'], 'Bearer $_code');
              return http.Response(
                '{"ok":true,"accepted":true,"sequence":45}',
                202,
              );
            default:
              fail('Unexpected request $request');
          }
        }),
      );
      addTearDown(client.close);
      Widget app(int page) => MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: MeshControlPage(
          key: ValueKey(page),
          client: client,
          pairingStore: store,
          discover: () async => [
            if (page == 1) _gateway else _movedGateway('192.168.1.26'),
          ],
        ),
      );
      await tester.pumpWidget(app(1));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mesh-address')), findsNothing);
      expect(find.byKey(const Key('mesh-gateway-picker')), findsNothing);
      expect(find.byKey(const Key('mesh-group')), findsNothing);
      await tester.enterText(find.byKey(const Key('mesh-key')), _code);
      await tester.tap(find.byKey(const Key('mesh-pair')));
      await tester.pumpAndSettle();
      expect(find.text('已连接灯组 7'), findsOneWidget);
      expect(store.saved?.identity.group, 7);
      expect(requests.map((r) => r.url.path), [
        '/api/mesh/proof',
        '/api/mesh/status',
      ]);

      moved = true;
      await tester.pumpWidget(app(2));
      await tester.pumpAndSettle();
      expect(find.text('已连接灯组 7'), findsOneWidget);
      expect(find.byKey(const Key('mesh-key')), findsNothing);
      expect(requests[2].url.host, '192.168.1.25');
      expect(requests[3].url.host, '192.168.1.26');
      expect(store.saved?.address.uri.host, '192.168.1.26');
      expect(
        requests[3].url.queryParameters['nonce'],
        isNot(requests[0].url.queryParameters['nonce']),
      );
      await tester.tap(find.byKey(const Key('mesh-off')));
      await tester.pumpAndSettle();
      final payload = jsonDecode(requests.last.body) as Map<String, dynamic>;
      expect(requests[requests.length - 2].url.path, '/api/mesh/proof');
      expect(payload['group'], 7);
      expect(payload['brightness'], 0);
      expect(payload['effect'], 'steady');
      expect(find.text('关灯指令已由网关受理 · #45'), findsOneWidget);
    },
  );

  testWidgets('reconnects before discovery and a preset waits for send', (
    tester,
  ) async {
    final discovery = Completer<List<MeshGatewayCandidate>>();
    final requests = <http.Request>[];
    final store = _MemoryPairingStore()
      ..saved = MeshPairedGateway(
        address: _gateway.address,
        identity: _identity,
        code: MeshGatewayCode.parse(_code),
      );
    final client = MeshGatewayClient(
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/mesh/proof') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'id': 'abc123',
              'group': 7,
              'proof': _proof(
                request.url.queryParameters['nonce']!,
                request.url.host,
                request.url.port,
              ),
            }),
            200,
          );
        }
        if (request.url.path == '/api/mesh/status') {
          return http.Response(
            '{"ok":true,"group":7,"enabled":true,"active":false,"channel":6,"effect":"steady","sequence":0}',
            200,
          );
        }
        return http.Response('{"ok":true,"accepted":true,"sequence":46}', 202);
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: MeshControlPage(
          client: client,
          pairingStore: store,
          discover: () => discovery.future,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(discovery.isCompleted, isFalse);
    expect(find.text('已连接灯组 7'), findsOneWidget);
    expect(find.byKey(const Key('mesh-address')), findsNothing);
    await tester.tap(find.text('青色 180°'));
    await tester.pumpAndSettle();
    expect(find.text('色相 180°'), findsOneWidget);
    expect(requests.where((r) => r.url.path == '/api/mesh/lights'), isEmpty);
    await tester.tap(find.byKey(const Key('mesh-send')));
    await tester.pumpAndSettle();
    final payload = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(payload, containsPair('group', 7));
    expect(payload, containsPair('hue', 180));
    expect(payload, containsPair('brightness', 10));
    await tester.tap(find.byKey(const Key('mesh-refresh')));
    await tester.pump();
    expect(find.text('已连接灯组 7'), findsOneWidget);
    final requestCount = requests.length;
    discovery.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('已连接灯组 7'), findsOneWidget);
    expect(requests, hasLength(requestCount));
  });

  testWidgets('spoofed discovery gets no bearer and cannot save a pair', (
    tester,
  ) async {
    final store = _MemoryPairingStore()
      ..saved = MeshPairedGateway(
        address: _gateway.address,
        identity: _identity,
        code: MeshGatewayCode.parse(_code),
      );
    final client = MeshGatewayClient(
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api/mesh/proof');
        expect(request.headers['authorization'], isNull);
        if (request.url.host == '192.168.1.25') return http.Response('', 503);
        return http.Response(
          jsonEncode({
            'ok': true,
            'id': 'abc123',
            'group': 7,
            'proof': _proof(
              request.url.queryParameters['nonce']!,
              '192.168.1.25',
              8080,
            ),
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.dark),
        home: MeshControlPage(
          client: client,
          pairingStore: store,
          discover: () async => [_movedGateway('192.168.1.99')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('网关身份验证失败'), findsOneWidget);
    expect(store.saved?.address.uri.host, '192.168.1.25');
    expect(
      tester.widget<FilledButton>(find.byKey(const Key('mesh-send'))).onPressed,
      isNull,
    );
  });

  testWidgets('manual IP is collapsed and rejects a public destination', (
    tester,
  ) async {
    final client = MeshGatewayClient(
      httpClient: MockClient((_) async {
        fail('An invalid address should never reach the transport.');
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.dark),
        home: MeshControlPage(
          client: client,
          pairingStore: _MemoryPairingStore(),
          discover: () async => [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mesh-address')), findsNothing);
    await tester.tap(find.byKey(const Key('mesh-manual')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('mesh-address')),
      'https://example.com',
    );
    await tester.ensureVisible(find.byKey(const Key('mesh-pair')));
    await tester.tap(find.byKey(const Key('mesh-pair')));
    await tester.pumpAndSettle();
    expect(find.textContaining('请输入局域网 IP'), findsOneWidget);
  });
}
