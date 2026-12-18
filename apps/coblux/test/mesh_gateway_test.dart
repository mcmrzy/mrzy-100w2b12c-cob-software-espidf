import 'dart:convert';

import 'package:coblux/mesh_gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final address = MeshGatewayAddress.parse('192.168.1.25');
  final code = MeshGatewayCode.parse('AABBCCDDEEFF00112233445566778899');

  test(
    'limits the authorization header to an explicit private IPv4 gateway',
    () {
      expect(address.uri.toString(), 'http://192.168.1.25:8080');
      expect(
        MeshGatewayAddress.parse('https://10.20.1.25:8443/').uri.port,
        8443,
      );
      for (final value in [
        'https://example.com',
        'http://8.8.8.8',
        'http://172.32.1.1',
        'http://user@192.168.1.25',
        'http://192.168.1.25/other',
        'http://192.168.1.25:65536',
        'http://192.168.1.25/#fragment',
      ]) {
        expect(() => MeshGatewayAddress.parse(value), throwsFormatException);
      }
      expect(() => MeshGatewayCode.parse('short'), throwsFormatException);
    },
  );

  test('reads gateway health and submits an HSL effect on port 8080', () async {
    final messages = <http.Request>[];
    final client = MeshGatewayClient(
      httpClient: MockClient((request) async {
        messages.add(request);
        expect(
          request.headers['authorization'],
          'Bearer aabbccddeeff00112233445566778899',
        );
        expect(request.followRedirects, isFalse);
        if (request.method == 'GET') {
          return http.Response(
            '{"ok":true,"group":7,"enabled":true,"active":false,"channel":6,"effect":"steady","sequence":0}',
            200,
          );
        }
        return http.Response('{"ok":true,"accepted":true,"sequence":52}', 202);
      }),
    );
    addTearDown(client.close);

    final status = await client.status(address, code);
    expect(status.group, 7);
    expect(status.channel, 6);
    expect(status.active, isFalse);
    final receipt = await client.send(
      address,
      code,
      const MeshLightCommand(
        group: 7,
        mode: MeshLightMode.hsl,
        brightness: 25,
        cct: 4700,
        hue: 216,
        saturation: 76,
        lightness: 50,
        effect: MeshEffect.rainbow,
        periodMs: 4000,
      ),
    );
    expect(receipt.sequence, 52);
    expect(
      messages[0].url.toString(),
      'http://192.168.1.25:8080/api/mesh/status',
    );
    expect(messages[1].url.path, '/api/mesh/lights');
    expect(jsonDecode(messages[1].body), {
      'group': 7,
      'mode': 'hsl',
      'brightness': 25,
      'cct': 4700,
      'hue': 216,
      'saturation': 76,
      'lightness': 50,
      'effect': 'rainbow',
      'period_ms': 4000,
    });
  });

  test(
    'distinguishes authorization errors from missing acknowledgements',
    () async {
      final client = MeshGatewayClient(
        httpClient: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response('Unauthorized', 401);
          }
          return http.Response('{"ok":true,"sequence":5}', 202);
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.status(address, code),
        throwsA(
          isA<MeshGatewayException>().having(
            (e) => e.message,
            'message',
            contains('授权码'),
          ),
        ),
      );
      await expectLater(
        client.send(address, code, const MeshLightCommand(group: 7)),
        throwsA(
          isA<MeshGatewayException>().having(
            (e) => e.message,
            'message',
            contains('受理'),
          ),
        ),
      );
    },
  );
}
