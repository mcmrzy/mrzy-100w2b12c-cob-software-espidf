import 'dart:convert';
import 'package:coblux/cloud/product_cloud.dart';
import 'package:coblux/pages/app_update_page.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  testWidgets(
    'untrusted release is hidden and switching service clears old update state',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      PackageInfo.setMockInitialValues(
        appName: 'CobLux',
        packageName: 'com.mrzy.coblux',
        version: '1.1.0',
        buildNumber: '2',
        buildSignature: 'test',
      );
      var untrusted = true;
      final cloud = ProductCloud(
        endpoint: 'https://old.example.test',
        vault: MemorySessionVault(),
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'ok': true,
              'data': {
                'release': untrusted
                    ? {
                        'platform': 'android',
                        'channel': 'direct',
                        'package_id': 'other.app',
                        'build': 3,
                        'version': '9.0',
                        'url': 'https://old.example.test/update',
                      }
                    : null,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await tester.pumpWidget(
        CloudScope(
          cloud: cloud,
          child: MaterialApp(
            theme: cobluxTheme(Brightness.light),
            home: const AppUpdatePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查 App 更新'));
      await tester.pumpAndSettle();
      expect(find.textContaining('发布信息与当前 App'), findsOneWidget);
      expect(find.text('前往原渠道更新'), findsNothing);
      untrusted = false;
      await tester.tap(find.text('检查 App 更新'));
      await tester.pumpAndSettle();
      expect(find.text('当前渠道没有可用的新版本'), findsOneWidget);
      cloud.configure('https://new.example.test');
      await tester.pumpAndSettle();
      expect(find.text('当前渠道没有可用的新版本'), findsNothing);
      expect(find.text('前往原渠道更新'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
