import 'dart:async';
import 'package:coblux/ble_controller.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/main.dart';
import 'package:coblux/pages/device_settings.dart';
import 'package:coblux/pages/product_services.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const identity = 'ME-MY120WY-001122334455';

class SettingsBle extends BleController {
  final requests = <String>[];
  final accepted = Completer<Map<String, dynamic>>();
  @override
  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    requests.add(op);
    return op == 'wifi'
        ? accepted.future
        : {
            'operation': 1,
            'pending': false,
            'state': 'connected',
            'operation_error': 0,
            'credentials_saved': true,
            'ssid': 'studio',
          };
  }
}

AppStore productStore() => AppStore.seeded(
  devices: const [
    KnownDevice(
      remoteId: 'AA:BB:CC:DD:EE:FF',
      name: '左侧主光',
      sn: identity,
      role: '主光',
      lastConnectedAt: 1,
      lastBri: 45,
      lastCct: 4300,
      lastOn: true,
    ),
  ],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
    'offline snapshot is labelled historical, details require no connection',
    (tester) async {
      await tester.pumpWidget(
        CobLuxApp(controller: BleController(), store: productStore()),
      );
      expect(find.text('上次 45% · 4300 K'), findsOneWidget);
      await tester.tap(find.byTooltip('设备详情'));
      await tester.pumpAndSettle();
      expect(find.text(identity), findsOneWidget);
      expect(find.text('MY-COB-120W-WY'), findsOneWidget);
      expect(find.text('尚未读取'), findsWidgets);
      expect(find.text('复制 SN'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('mine offers useful help without development stage labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      CobLuxApp(controller: BleController(), store: productStore()),
    );
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(find.text('阶段 C'), findsNothing);
    expect(find.text('阶段 D'), findsNothing);
    final help = find.text('帮助与连接指南');
    await tester.scrollUntilVisible(
      help,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(help);
    await tester.pumpAndSettle();
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('首次连接'), findsOneWidget);
    expect(find.textContaining('六位配对码'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('settings for an offline lamp never show another lamp identity', (
    tester,
  ) async {
    final other = BleController()
      ..ready = true
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
      ..state = {'sn': 'OTHER-LAMP', 'firmware': '9.9'}
      ..lastWifiStatus = {'pending': true};
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: DeviceSettingsPage(
          ble: other,
          store: productStore(),
          remoteId: 'AA:BB:CC:DD:EE:FF',
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.textContaining('固件版本'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final sn = find.text('SN  $identity');
    expect(sn, findsOneWidget);
    expect(find.textContaining('OTHER-LAMP'), findsNothing);
    expect(find.textContaining('9.9'), findsNothing);
    expect(find.text('上一次配网仍在进行中，结果待确认。'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('pending provisioning never polls a different lamp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = SettingsBle()
      ..ready = true
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:FF');
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: DeviceSettingsPage(
          ble: ble,
          store: productStore(),
          remoteId: 'AA:BB:CC:DD:EE:FF',
        ),
      ),
    );
    await tester.tap(find.text('编辑 Wi-Fi'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Wi-Fi 名称'),
      'studio',
    );
    await tester.tap(find.text('连接 Wi-Fi'));
    await tester.pump();
    expect(ble.requests, ['wifi']);
    ble.device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01');
    ble.accepted.complete({'operation': 1});
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(ble.requests, ['wifi']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  for (final leave in [false, true]) {
    testWidgets(
      'weather lookup stops after ${leave ? 'leaving page' : 'switching lamps'}',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2300);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final weather = Completer<Map<String, dynamic>>();
        final ble = SettingsBle()
          ..ready = true
          ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:FF');
        await tester.pumpWidget(
          MaterialApp(
            theme: cobluxTheme(Brightness.light),
            home: DeviceSettingsPage(
              ble: ble,
              store: productStore(),
              remoteId: 'AA:BB:CC:DD:EE:FF',
              citySearch: (_) async => [
                {'name': 'Shenzhen'},
              ],
              weatherLookup: (_) => weather.future,
            ),
          ),
        );
        await tester.enterText(
          find.widgetWithText(TextField, '天气城市'),
          'Shenzhen',
        );
        await tester.tap(find.text('获取并同步天气'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Shenzhen ·  · '));
        await tester.pump();
        if (leave) {
          await tester.pumpWidget(const SizedBox());
        } else {
          ble.device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01');
        }
        weather.complete({'city': 'Shenzhen', 'temperature': 20});
        await tester.pump();
        await tester.pump();
        expect(ble.requests, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final width in [320.0, 390.0, 430.0]) {
    testWidgets('product pages remain usable at $width with large text', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        CobLuxApp(controller: BleController(), store: productStore()),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('设备详情'));
      await tester.pumpAndSettle();
      expect(find.text(identity), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      for (final service in ProductService.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: cobluxTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.6)),
              child: child!,
            ),
            home: ProductServicePage(service: service, store: productStore()),
          ),
        );
        expect(find.byType(TextField), findsNothing);
        expect(find.text('绑定成功'), findsNothing);
        expect(find.text('升级成功'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  }
}
