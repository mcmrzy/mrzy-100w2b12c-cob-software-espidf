import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:coblux/mesh_discovery.dart';
import 'package:coblux/mesh_gateway.dart';
import 'package:coblux/pages/mesh_control.dart';
import 'package:coblux/ui_theme.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class PreviewStore extends MeshGatewayPairingStore {
  PreviewStore(this.paired);
  final MeshPairedGateway paired;

  @override
  Future<MeshPairedGateway?> last() async => paired;

  @override
  Future<MeshGatewayCode?> codeFor(MeshGatewayIdentity identity) async => paired.code;

  @override
  Future<void> remember(MeshPairedGateway gateway) async {}
}

void main() {
  testWidgets('mobile viewport preview', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    await tester.runAsync(() async {
      final font = FontLoader('Noto Sans SC')
        ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf'));
      await font.load();
      final icons = FontLoader('MaterialIcons')..addFont(
        rootBundle.load('fonts/MaterialIcons-Regular.otf'),
      );
      await icons.load();
    });
    final code = '10101010101010101010101010101010';
    final paired = MeshPairedGateway(
      address: MeshGatewayAddress.parse('192.168.1.25'),
      identity: const MeshGatewayIdentity(id: 'abc123', group: 7),
      code: MeshGatewayCode.parse(code),
    );
    final client = MeshGatewayClient(httpClient: MockClient((request) async {
      final nonce = request.url.queryParameters['nonce'];
      if (nonce != null) {
        final proof = Hmac(sha256, List<int>.filled(16, 16)).convert(
          ascii.encode('coblux-mesh-proof:$nonce:abc123:7:192.168.1.25:8080'),
        );
        return http.Response(jsonEncode({'ok': true, 'id': 'abc123', 'group': 7, 'proof': '$proof'}), 200);
      }
      return http.Response('{"ok":true,"group":7,"enabled":true,"active":false,"channel":6,"effect":"steady","sequence":0}', 200);
    }));
    addTearDown(client.close);
    final boundary = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: cobluxTheme(Brightness.light),
        home: MeshControlPage(client: client, pairingStore: PreviewStore(paired), discover: () async => []),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('青色 180°'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final image = await (boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('mesh-mobile-preview.png').writeAsBytes(data.buffer.asUint8List());
      image.dispose();
    });
  });
}
