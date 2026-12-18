import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coblux/ble_controller.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/main.dart';
import 'package:coblux/pair_link.dart';
import 'package:coblux/pages/single_control.dart';
import 'package:coblux/preview_main.dart' show PreviewBle, demoId;
import 'package:coblux/protocol.dart';
import 'package:coblux/ui_kit.dart';
import 'package:coblux/ui_theme.dart';
import 'package:coblux/wifi_networks.dart';
import 'package:shared_preferences/shared_preferences.dart';

const testRemoteId = 'AA:BB:CC:DD:EE:FF';

BleController fakeConnected(
  Map<String, dynamic> state, {
  String remoteId = testRemoteId,
  Duration? receivedAgo,
}) => BleController()
  ..ready = true
  ..device = BluetoothDevice.fromId(remoteId)
  ..receivedAt = DateTime.now().subtract(receivedAgo ?? Duration.zero)
  ..state = state;

Map<String, dynamic> fullState({
  num? power = 12.5,
  num? actual = 60,
  num? ledTemp = 31,
  num? mosTemp = 36,
  int thermalReason = 0,
}) => {
  'sn': 'SL-001',
  'firmware': 'v1.0',
  'revision': 3,
  'bri': 60,
  'cct': 4000,
  'actual': actual,
  'limit': 100,
  'thermal_reason': thermalReason,
  'power_w': power,
  'led_temp': ledTemp,
  'mos_temp': mosTemp,
  'adc_calibrated': true,
  'sound': true,
  'wifi': 'connected',
  'ssid': 'home',
  'time_valid': true,
  'weather_valid': false,
};

Future<void> seedPrefs() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

void main() {
  testWidgets('Workbench shows empty state without remembered devices', (
    tester,
  ) async {
    await seedPrefs();
    await tester.pumpWidget(const CobLuxApp());
    expect(find.text('添加第一盏灯'), findsOneWidget);
    expect(find.text('我的工作室'), findsOneWidget);
    expect(find.text('实测功率'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Workbench keeps offline devices with last snapshot', (
    tester,
  ) async {
    await seedPrefs();
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: testRemoteId,
          name: '主光 · Key',
          sn: 'SL-009',
          role: '主光',
          lastConnectedAt: 1760000000000,
          lastBri: 45,
          lastCct: 4300,
          lastOn: true,
        ),
      ],
      groups: const [LampGroup(id: 'g1', name: '直播间')],
    );
    // 归组后再 seeded 不会自动关联，用接口设置。
    store.setDeviceGroup(testRemoteId, 'g1');
    await tester.pumpWidget(CobLuxApp(store: store));
    expect(find.text('主光 · Key'), findsOneWidget);
    expect(find.text('上次 45% · 4300 K'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(Card, '主光 · Key'),
        matching: find.text('未连接'),
      ),
      findsOneWidget,
    );
    expect(find.text('直播间'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Single control page keeps shooting semantics and telemetry', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: testRemoteId,
          name: 'CobLux 灯具',
          sn: 'SL-001',
          lastConnectedAt: 1760000000000,
        ),
      ],
    );
    await tester.pumpWidget(
      CobLuxApp(controller: fakeConnected(fullState()), store: store),
    );
    // 从工作台进入单灯控制。
    await tester.tap(find.text('CobLux 灯具'));
    await tester.pumpAndSettle();
    expect(find.text('亮度'), findsOneWidget);
    expect(find.text('色温'), findsOneWidget);
    expect(find.text('60'), findsWidgets);
    expect(find.text('保存方案'), findsOneWidget);
    expect(find.text('设备状态'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '关灯'), findsOneWidget);
    await tester.ensureVisible(find.text('设备状态'));
    await tester.tap(find.text('设备状态'));
    await tester.pumpAndSettle();
    expect(find.textContaining('关闭输出，不断开蓝牙'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'single lamp keeps other lamps’ readings out and reconnects in place',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const otherId = 'AA:BB:CC:DD:EE:02';
      final ble = PreviewBle(connected: true)
        ..device = BluetoothDevice.fromId(otherId)
        ..state = fullState(power: 99.9);
      final store = AppStore.seeded(
        devices: const [
          KnownDevice(
            remoteId: demoId,
            name: '直播间左侧超长名称主灯',
            sn: 'SL-001',
            lastConnectedAt: 1,
            lastBri: 45,
            lastCct: 4300,
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: SingleControlPage(ble: ble, store: store, remoteId: demoId),
        ),
      );
      await tester.ensureVisible(find.text('设备状态'));
      await tester.tap(find.text('设备状态'));
      await tester.pumpAndSettle();
      expect(find.text('99.9 W'), findsNothing);
      expect(find.text('连接后可查看实时读数'), findsOneWidget);
      expect(
        tester.widget<Slider>(find.byType(Slider).first).onChanged,
        isNull,
      );
      final reconnect = find.text('重新连接');
      await tester.ensureVisible(reconnect);
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(ble.connectedRemoteId, demoId);
      expect(find.text('蓝牙已连接'), findsOneWidget);
      expect(
        tester.widget<Slider>(find.byType(Slider).first).onChanged,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('PWR keeps full range and gates plus/minus at limits', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: testRemoteId,
          name: 'CobLux 灯具',
          sn: 'SL-001',
          lastConnectedAt: 1760000000000,
        ),
      ],
    );
    await tester.pumpWidget(
      CobLuxApp(
        controller: fakeConnected(fullState()..['bri'] = 0),
        store: store,
      ),
    );
    await tester.tap(find.text('CobLux 灯具'));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    expect(slider.min, 0);
    expect(slider.max, 100);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.remove),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    // 输出为 0 时开关仍然可以打开（展示将应用的值）。
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '开灯'))
          .onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox());

    await tester.pumpWidget(
      CobLuxApp(
        controller: fakeConnected(fullState()..['bri'] = 100),
        store: store,
      ),
    );
    await tester.tap(find.text('CobLux 灯具'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.add),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Thermal banner shows target vs limited output', (tester) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: testRemoteId,
          name: 'CobLux 灯具',
          sn: 'SL-001',
          lastConnectedAt: 1760000000000,
        ),
      ],
    );
    final state = fullState(power: null, ledTemp: null, mosTemp: null)
      ..['bri'] = 100
      ..['actual'] = 60
      ..['thermal_reason'] = 2;
    await tester.pumpWidget(
      CobLuxApp(controller: fakeConnected(state), store: store),
    );
    await tester.tap(find.text('CobLux 灯具'));
    await tester.pumpAndSettle();
    expect(find.text('温度保护中，输出已限制'), findsOneWidget);
    expect(find.text('目标输出 100% · 当前输出设定 60%'), findsOneWidget);
    await tester.ensureVisible(find.text('设备状态'));
    await tester.tap(find.text('设备状态'));
    await tester.pumpAndSettle();
    expect(find.text('60%'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Device settings hosts wifi, sound and diagnostics', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: testRemoteId,
          name: 'CobLux 灯具',
          sn: 'SL-001',
          lastConnectedAt: 1760000000000,
        ),
      ],
    );
    await tester.pumpWidget(
      CobLuxApp(controller: fakeConnected(fullState()), store: store),
    );
    await tester.tap(find.text('CobLux 灯具'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设备设置'));
    await tester.pumpAndSettle();
    expect(find.text('当前网络'), findsOneWidget);
    expect(find.textContaining('2.4 GHz'), findsOneWidget);
    expect(find.text('操作提示音'), findsOneWidget);
    expect(find.text('诊断信息'), findsOneWidget);
    await tester.tap(find.text('编辑 Wi-Fi'));
    await tester.pumpAndSettle();
    expect(find.text('Wi-Fi 名称'), findsOneWidget);
    // Android 显示扫描入口；密码不可从系统读取，界面有诚实说明。
    expect(find.byTooltip('扫描附近 Wi-Fi'), findsOneWidget);
    expect(find.textContaining('系统不向应用提供已存 Wi-Fi 的密码'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Group control dispatches per light with honest results', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      groups: const [LampGroup(id: 'g1', name: '直播间')],
    );
    store.rememberDevice(
      remoteId: testRemoteId,
      advName: '主光 · Key',
      sn: 'SL-1',
    );
    store.setDeviceGroup(testRemoteId, 'g1');
    store.setDeviceRole(testRemoteId, '主光');
    await tester.pumpWidget(
      CobLuxApp(controller: fakeConnected(fullState()), store: store),
    );
    await tester.tap(find.text('直播间'));
    await tester.pumpAndSettle();
    expect(find.text('统一色温'), findsOneWidget);
    expect(find.text('统一亮度'), findsOneWidget);
    expect(find.text('主光 · Key'), findsOneWidget);
    // 无 BLE 链路时逐灯派发如实失败。
    await tester.tap(find.text('暖光 2700 K'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1/1 已应用'), findsNothing);
    expect(find.textContaining('未确认'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Scenes list, detail and honest apply results', (tester) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final store = AppStore.seeded(
      scenes: const [
        Scene(
          id: 's1',
          name: '双人访谈',
          note: '访谈机位',
          updatedAt: 1760000000000,
          entries: [
            SceneEntry(remoteId: testRemoteId, bri: 45, cct: 4300, on: true),
          ],
        ),
      ],
    );
    store.rememberDevice(
      remoteId: testRemoteId,
      advName: '主光 · Key',
      sn: 'SL-1',
    );
    await tester.pumpWidget(
      CobLuxApp(controller: fakeConnected(fullState()), store: store),
    );
    // 切到布光页。
    await tester.tap(find.text('布光'));
    await tester.pumpAndSettle();
    expect(find.text('双人访谈'), findsOneWidget);
    await tester.tap(find.text('双人访谈'));
    await tester.pumpAndSettle();
    expect(find.text('逐灯参数'), findsOneWidget);
    expect(find.textContaining('开 · 45% · 4300 K'), findsOneWidget);
    await tester.tap(find.textContaining('应用方案'));
    await tester.pumpAndSettle();
    // 无 BLE 链路：结果如实失败，不伪装成功。
    expect(find.textContaining('应用结果：0/1'), findsOneWidget);
    expect(find.textContaining(': 未发送'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Mine page hosts appearance, studio and truthful services', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(800, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      CobLuxApp(store: AppStore.seeded(themeMode: ThemeMode.light)),
    );
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('附近使用 · 方案保存在本机'), findsOneWidget);
    expect(find.text('灯具固件升级'), findsOneWidget);
    expect(find.text('阶段 C'), findsNothing);
    expect(find.text('阶段 D'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Workbench survives small screens and large fonts', (
    tester,
  ) async {
    await seedPrefs();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(CobLuxApp(controller: fakeConnected(fullState())));
    expect(find.text('我的工作室'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('Pair QR links parse SN and window state', () {
    final open = parsePairUri('coblux://pair?sn=SL-0012345&p=123456');
    expect(open, isNotNull);
    expect(open!.sn, 'SL-0012345');
    expect(open.windowOpen, isTrue);
    final closed = parsePairUri('coblux://pair?sn=SL-0012345');
    expect(closed!.windowOpen, isFalse);
    final placeholder = parsePairUri('coblux://pair?sn=SL-0012345&p=------');
    expect(placeholder!.windowOpen, isFalse);
    expect(parsePairUri('https://example.com/pair'), isNull);
    expect(parsePairUri('coblux://pair'), isNull);
    expect(parsePairUri('coblux://pair?sn=${'长' * 30}'), isNull);
  });

  test(
    'AppStore manages studios, groups, presets, scenes and devices',
    () async {
      await seedPrefs();
      final store = AppStore();
      expect(store.studioName, '我的工作室');
      store.setStudioName('片场 A');
      expect(store.studioName, '片场 A');
      store.setShootingDark(false);
      expect(store.shootingDark, isFalse);
      store.setShootingDark(true);
      expect(store.themeMode, ThemeMode.light);
      store.setThemeMode(ThemeMode.light);
      expect(store.themeMode, ThemeMode.light);

      expect(store.addPreset('夜间', 20, 2700), isTrue);
      for (var i = 0; i < AppStore.maxPresets + 1; i++) {
        store.addPreset('p$i', 10, 2700);
      }
      expect(store.presets.length, AppStore.maxPresets);
      store.removePreset(0);
      expect(store.presets.length, AppStore.maxPresets - 1);

      final groupId = store.addGroup('直播间');
      store.rememberDevice(
        remoteId: 'AA:BB',
        advName: '',
        sn: 'SL-1',
        role: '主光',
      );
      store.setDeviceGroup('AA:BB', groupId);
      expect(store.devices.single.groupId, groupId);
      expect(store.devices.single.role, '主光');
      store.renameDevice('AA:BB', '台灯');
      expect(store.devices.single.name, '台灯');
      store.updateDeviceParams('AA:BB', bri: 40, cct: 3200, on: true);
      expect(store.devices.single.lastBri, 40);
      store.forgetDevice('AA:BB');
      expect(store.devices, isEmpty);

      store.saveScene(
        const Scene(
          id: 's1',
          name: '双人访谈',
          entries: [
            SceneEntry(remoteId: 'AA:BB', bri: 45, cct: 4300, on: true),
          ],
          updatedAt: 5,
        ),
      );
      store.saveScene(store.scenes.first.copyWith(name: '双人访谈 v2'));
      expect(store.scenes.single.name, '双人访谈 v2');
      store.removeScene('s1');
      expect(store.scenes, isEmpty);
      await AppStore.resetPersisted();
    },
  );

  test('SSID cleanup strips quotes and placeholders', () {
    expect(stripSsid('"home-2g"'), 'home-2g');
    expect(stripSsid('home-2g'), 'home-2g');
    expect(stripSsid('<unknown ssid>'), '');
    expect(stripSsid(null), '');
  });

  test('Signal strength uses plain words', () {
    expect(signalWord(-45), '强');
    expect(signalWord(-70), '中');
    expect(signalWord(-90), '弱');
  });

  test('MTU 23 fragments preserve unicode Wi-Fi and numeric IDs', () {
    final fragments = encodeRequest(7, 'wifi', {
      'ssid': '测试灯具',
      'password': '12345678',
    });
    expect(fragments.every((f) => f.length <= 20), isTrue);
    final messages = fragments.expand(LineDecoder().add).toList();
    expect(messages.single['id'], 7);
    expect(messages.single['args']['ssid'], '测试灯具');
  });

  test('Decoder separates events and response; rejects oversized frames', () {
    final decoder = LineDecoder();
    final messages = decoder.add(
      utf8.encode('{"v":1,"event":"state"}\n{"v":1,"id":2,"ok":true}\n'),
    );
    expect(messages.length, 2);
    expect(messages.last['id'], 2);
    expect(() => decoder.add(List.filled(2049, 65)), throwsFormatException);
    expect(decoder.add(utf8.encode('{"v":1}\n')).single['v'], 1);
  });

  test('Limits use bytes and cap large MTU writes', () {
    expect(
      () => encodeRequest(1, 'wifi', {'ssid': '中' * 700}),
      throwsFormatException,
    );
    expect(
      encodeRequest(1, 'get', {
        'x': 'a' * 600,
      }, mtu: 512).every((f) => f.length <= 180),
      isTrue,
    );
  });
}
