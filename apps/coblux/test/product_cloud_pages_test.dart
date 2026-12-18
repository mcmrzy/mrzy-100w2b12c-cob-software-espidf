import 'package:coblux/cloud/product_cloud.dart';
import 'package:coblux/pages/account_page.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:coblux/pages/workspace_page.dart';
import 'package:coblux/pages/ownership_page.dart';
import 'package:coblux/pages/upgrade_center.dart';
import 'package:coblux/pages/cloud_presets_page.dart';
import 'package:package_info_plus/package_info_plus.dart';

http.Response jsonResponse(String body, int status) => http.Response(
  body,
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  testWidgets(
    'partial snapshot failure does not prevent remaining lamps and queued IDs restore without resend',
    (tester) async {
      final requests = <http.Request>[];
      final vault = MemorySessionVault();
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: vault,
        client: MockClient((r) async {
          requests.add(r);
          dynamic data = [];
          if (r.url.path.endsWith('/auth/login')) {
            data = {
              'access_token': 'a',
              'refresh_token': 'r',
              'user': {'id': 'u'},
            };
          }
          if (r.url.path.endsWith('/presets')) {
            data = [
              {
                'id': 'p',
                'name': '直播',
                'revision': 1,
                'entries': [
                  {'device_id': 'a', 'bri': 30, 'cct': 4300, 'on': true},
                  {'device_id': 'b', 'bri': 20, 'cct': 4300, 'on': true},
                ],
              },
            ];
          }
          if (r.url.path == '/v1/devices/a') {
            return jsonResponse(
              jsonEncode({
                'ok': false,
                'error': {'code': 'FORBIDDEN', 'message': 'forbidden'},
              }),
              403,
            );
          }
          if (r.url.path == '/v1/devices/b') {
            data = {
              'device_id': 'b',
              'boot_id': 'boot',
              'state': {'revision': 4},
            };
          }
          if (r.url.path.endsWith('/commands') && r.method == 'POST') {
            data = {
              'status': 'queued',
              'command_id': jsonDecode(r.body)['command_id'],
            };
          }
          if (r.url.path.contains('/commands/')) data = {'status': 'unknown'};
          return jsonResponse(jsonEncode({'ok': true, 'data': data}), 200);
        }),
      );
      await cloud.login('c', '123456');
      cloud.selectWorkspace('w');
      Future<void> show() => tester.pumpWidget(
        CloudScope(
          cloud: cloud,
          child: MaterialApp(
            theme: cobluxTheme(Brightness.light),
            home: const CloudPresetsPage(),
          ),
        ),
      );
      await show();
      await tester.pumpAndSettle();
      final apply = find.text('预览并应用到云灯具');
      await tester.scrollUntilVisible(
        apply,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(apply);
      // The action intentionally stays busy while waiting for the user's
      // confirmation; its indeterminate progress animation cannot settle yet.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('确认'), findsOneWidget);
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        requests
            .where(
              (r) => r.method == 'POST' && r.url.path.endsWith('/commands'),
            )
            .length,
        1,
      );
      expect(cloud.pending['commands']['b'], isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      await show();
      await tester.pumpAndSettle();
      expect(
        requests
            .where(
              (r) => r.method == 'POST' && r.url.path.endsWith('/commands'),
            )
            .length,
        1,
      );
      expect(
        requests.any((r) => r.url.path.contains('/devices/b/commands/')),
        true,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'authenticated service pages restore real operations and never fake upgrade',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'CobLux',
        packageName: 'com.mrzy.coblux',
        version: '1.1.0',
        buildNumber: '2',
        buildSignature: 'test',
      );
      final requests = <String>[];
      final cloud = ProductCloud(
        endpoint: 'https://api.example.test',
        vault: MemorySessionVault(),
        client: MockClient((r) async {
          requests.add(r.url.path);
          dynamic data = [];
          if (r.url.path.endsWith('/auth/login')) {
            data = {
              'access_token': 'a',
              'refresh_token': 'r',
              'user': {'id': 'u', 'nickname': '摄影师'},
            };
          }
          if (r.url.path.endsWith('/workspaces')) {
            data = [
              {'id': 'w', 'name': '摄影工作室', 'role': 'owner'},
            ];
          }
          if (r.url.path.endsWith('/ownership-operations')) {
            data = [
              {'id': 'op', 'type': 'unbind', 'status': 'pending_sync'},
            ];
          }
          if (r.url.path.endsWith('/ota-jobs')) {
            data = [
              {'id': 'job', 'status': 'rebooting', 'progress': 100},
            ];
          }
          return jsonResponse(jsonEncode({'ok': true, 'data': data}), 200);
        }),
      );
      await cloud.login('c', '123456');
      for (final page in [
        const WorkspacePage(),
        const OwnershipPage(),
        const UpgradeCenterPage(),
      ]) {
        await tester.pumpWidget(
          CloudScope(
            cloud: cloud,
            child: MaterialApp(
              theme: cobluxTheme(Brightness.light),
              home: page,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('升级成功'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
      expect(
        requests,
        containsAll([
          '/v1/workspaces',
          '/v1/ownership-operations',
          '/v1/ota-jobs',
        ]),
      );
    },
  );
  testWidgets('unconfigured cloud retains guest route and never requests OTP', (
    tester,
  ) async {
    final cloud = ProductCloud(vault: MemorySessionVault());
    await tester.pumpWidget(
      CloudScope(
        cloud: cloud,
        child: MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: const AccountPage(),
        ),
      ),
    );
    expect(find.text('设置服务地址'), findsOneWidget);
    expect(find.textContaining('附近控制'), findsWidgets);
    expect(find.text('登录成功'), findsNothing);
  });
  testWidgets('registration terms are never preselected', (tester) async {
    final cloud = ProductCloud(
      endpoint: 'https://api.example.test',
      vault: MemorySessionVault(),
    );
    await tester.pumpWidget(
      CloudScope(
        cloud: cloud,
        child: MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: const AccountPage(),
        ),
      ),
    );
    await tester.tap(find.text('创建账号'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byType(CheckboxListTile),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      false,
    );
  });
}
