import 'dart:convert';
import 'package:coblux/cloud/product_cloud.dart';
import 'package:coblux/pages/account_page.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late ProductCloud cloud;
  late List<http.Request> requests;
  setUp(() {
    requests = [];
    cloud = ProductCloud(
      endpoint: 'https://old.example.test',
      vault: MemorySessionVault(),
      client: MockClient((r) async {
        requests.add(r);
        dynamic data;
        if (r.url.path.endsWith('/auth/login')) {
          final account = jsonDecode(r.body)['challenge_id'];
          data = {
            'access_token': account,
            'refresh_token': 'refresh',
            'user': {'id': account, 'nickname': account},
          };
        } else if (r.url.path.endsWith('/account/sessions')) {
          data = [
            {'id': 'old-private-session', 'created_at': 1},
          ];
        } else if (r.url.path.endsWith('/legal')) {
          data = {'version': 'old-terms', 'terms': '测试条款', 'privacy': '测试隐私说明'};
        } else {
          data = {'challenge_id': 'challenge', 'retry_after': 60};
        }
        return http.Response(
          jsonEncode({'ok': true, 'data': data}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
  });
  Future<void> show(WidgetTester tester) => tester.pumpWidget(
    CloudScope(
      cloud: cloud,
      child: MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: const AccountPage(),
      ),
    ),
  );
  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.scrollUntilVisible(
      target,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('switching account removes previous private sessions', (
    tester,
  ) async {
    await cloud.login('old-user', '123456');
    await show(tester);
    await tap(tester, '查看登录会话');
    expect(find.text('old-private-session'), findsOneWidget);
    await cloud.login('new-user', '123456');
    await tester.pumpAndSettle();
    expect(find.text('old-private-session'), findsNothing);
    expect(find.text('new-user'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'switching service clears OTP and terms and permits a fresh challenge',
    (tester) async {
      await show(tester);
      await tap(tester, '创建账号');
      await tester.enterText(
        find.widgetWithText(TextField, '手机号（含国家代码）'),
        '+8613800000000',
      );
      await tap(tester, '获取验证码');
      await tester.enterText(find.widgetWithText(TextField, '验证码'), '123456');
      final legal = find.text('阅读服务条款与隐私政策');
      await tester.scrollUntilVisible(
        legal,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(legal);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      cloud.configure('https://new.example.test');
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      final code = tester.widget<TextField>(
        find.widgetWithText(TextField, '验证码'),
      );
      expect(code.controller!.text, isEmpty);
      await tap(tester, '获取验证码');
      expect(
        requests.where(
          (r) =>
              r.url.host == 'new.example.test' &&
              r.url.path.endsWith('/auth/challenges'),
        ),
        hasLength(1),
      );
      await tester.enterText(find.widgetWithText(TextField, '验证码'), '654321');
      await tap(tester, '确认注册');
      await tester.scrollUntilVisible(
        find.text('请先打开并阅读服务条款与隐私政策'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('请先打开并阅读服务条款与隐私政策'), findsOneWidget);
      expect(
        requests.where((r) => r.url.path.endsWith('/auth/register')),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
