import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:coblux/command_exchange.dart';
import 'package:coblux/ble_controller.dart';
import 'package:coblux/dispatch.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/lamp_color.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter/material.dart';
import 'package:coblux/pages/single_control.dart';
import 'package:coblux/pages/group_control.dart';
import 'package:coblux/pages/scenes_page.dart';
import 'package:coblux/ui_theme.dart';

class ControlBle extends BleController {
  int reads = 0;
  final writes = <Map<String, dynamic>>[];
  CommandFailure? failure;
  final disconnects = <bool>[];
  Completer<void>? pending;
  Map<String, dynamic>? acknowledgement;
  Map<String, dynamic> readback = {'bri': 25, 'cct': 4300};
  @override
  Future<void> connect(BluetoothDevice target) async {
    automaticConnectionAllowed = true;
    device = target;
    ready = true;
  }

  @override
  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'get') {
      reads++;
      return readback;
    }
    writes.add(Map.of(args));
    await pending?.future;
    if (failure != null) throw failure!;
    return acknowledgement ?? Map.of(args);
  }

  @override
  Future<void> disconnect({bool automatic = false}) async {
    disconnects.add(automatic);
    if (!automatic) automaticConnectionAllowed = false;
    ready = false;
    device = null;
  }
}

AppStore sampleStore() => AppStore.seeded(
  devices: const [
    KnownDevice(
      remoteId: 'AA:BB:CC:DD:EE:01',
      name: '主光',
      sn: 'SN',
      lastConnectedAt: 1,
      lastBri: 25,
      lastCct: 4300,
      lastOn: false,
    ),
  ],
);

class SceneBle extends ControlBle {
  final remoteWrites = <String>[];
  bool rejectedOnce = false;
  bool notSentOnce = false;
  Completer<void>? queryGate;
  @override
  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'get') {
      await queryGate?.future;
      return {'bri': 25, 'cct': 4300};
    }
    final id = device!.remoteId.str;
    remoteWrites.add(id);
    if (id.endsWith('02') && !rejectedOnce) {
      rejectedOnce = true;
      throw const CommandFailure('failed', 'RANGE');
    }
    if (id.endsWith('03')) throw const CommandFailure('unknown', 'lost');
    if (id.endsWith('04') && !notSentOnce) {
      notSentOnce = true;
      throw const CommandFailure('notSent', 'busy');
    }
    return args;
  }
}

AppStore sceneStore() => AppStore.seeded(
  devices: [
    for (var i = 1; i <= 4; i++)
      KnownDevice(
        remoteId: 'AA:BB:CC:DD:EE:0$i',
        name: '灯$i',
        sn: '$i',
        lastConnectedAt: 1,
      ),
  ],
  scenes: [
    Scene(
      id: 'scene',
      name: '采访',
      updatedAt: 1,
      entries: [
        for (var i = 1; i <= 4; i++)
          SceneEntry(
            remoteId: 'AA:BB:CC:DD:EE:0$i',
            bri: 25,
            cct: 4300,
            on: true,
          ),
      ],
    ),
  ],
);

void main() {
  Future<ControlBle> showOffLamp(
    WidgetTester tester,
    Map<String, dynamic> readback,
  ) async {
    final ble = ControlBle()
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
      ..ready = true
      ..state = {'bri': 0, 'cct': 4300}
      ..readback = readback;
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SingleControlPage(
          ble: ble,
          store: sampleStore(),
          remoteId: 'AA:BB:CC:DD:EE:01',
        ),
      ),
    );
    await tester.tap(find.widgetWithText(FilledButton, '开灯'));
    await tester.pumpAndSettle();
    return ble;
  }

  testWidgets(
    'invalid resume brightness never falls back to a stale cached setting',
    (tester) async {
      final ble = await showOffLamp(tester, {
        'bri': 0,
        'cct': 5600,
        'resumeBri': 101,
      });
      expect(find.byType(AlertDialog), findsNothing);
      expect(ble.writes, isEmpty);
    },
  );

  testWidgets(
    'RGB power-on preserves the lamp colour and supports cancellation',
    (tester) async {
      final ble = await showOffLamp(tester, {
        'bri': 0,
        'resumeBri': 10,
        'mode': 'hsl',
        'hsl': const LampHsl(180, 90, 50).toJson(),
      });
      expect(find.textContaining('10% 开启当前彩光'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(ble.writes, isEmpty);
    },
  );

  testWidgets('scene list blocks saving unready live output', (tester) async {
    final store = sampleStore();
    final ble = ControlBle()
      ..device = BluetoothDevice.fromId(store.devices.single.remoteId)
      ..ready = true
      ..state = {'bri': 90, 'cct': 5400, 'outputReady': false};
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: Scaffold(
          body: ScenesPage(ble: ble, store: store),
        ),
      ),
    );
    await tester.tap(find.text('保存当前现场').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('当前灯具输出未就绪'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.scenes, isEmpty);
  });

  testWidgets('power on uses lamp memory and preserves its current colour', (
    tester,
  ) async {
    final ble = await showOffLamp(tester, {
      'bri': 0,
      'resumeBri': 62,
      'cct': 5600,
      'mode': 'cct',
      'outputReady': true,
    });
    expect(ble.reads, 1);
    expect(find.textContaining('62%'), findsOneWidget);
    expect(find.textContaining('5600 K'), findsOneWidget);
    expect(ble.writes, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '开灯').last);
    await tester.pumpAndSettle();
    expect(ble.writes, [
      {'bri': 62, 'ifOff': true},
    ]);
  });

  testWidgets(
    'legacy lamp keeps its live colour and receives brightness only',
    (tester) async {
      final ble = await showOffLamp(tester, {'bri': 0, 'cct': 3200});
      expect(find.textContaining('3200 K'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '开灯').last);
      await tester.pumpAndSettle();
      expect(ble.writes, [
        {'bri': 25},
      ]);
    },
  );

  testWidgets('power on stops when a panel button already turned on the lamp', (
    tester,
  ) async {
    final ble = await showOffLamp(tester, {
      'bri': 18,
      'cct': 5000,
      'resumeBri': 18,
    });
    expect(ble.reads, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(ble.writes, isEmpty);
  });

  testWidgets(
    'disconnect during power confirmation never reconnects to write',
    (tester) async {
      final ble = await showOffLamp(tester, {
        'bri': 0,
        'cct': 5600,
        'resumeBri': 10,
      });
      await ble.disconnect();
      ble.notifyListeners();
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '开灯').last);
      await tester.pumpAndSettle();
      expect(ble.writes, isEmpty);
      expect(ble.ready, isFalse);
    },
  );

  test('only an explicit rejection makes a write eligible for retry', () async {
    for (final reply in <Map<String, dynamic>>[
      {},
      {'ok': 'false'},
      {'ok': false, 'error': 'CALIBRATION_BUSY'},
    ]) {
      await expectLater(
        exchangeCommand(
          ready: true,
          busy: false,
          write: () async {},
          waitResponse: () async => reply,
        ),
        throwsA(
          isA<CommandFailure>().having(
            (failure) => failure.status,
            'status',
            reply['ok'] == false ? 'failed' : 'unknown',
          ),
        ),
      );
    }
  });

  testWidgets(
    'unready output warns and disables scene saving until refreshed',
    (tester) async {
      final ble = ControlBle()
        ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
        ..ready = true
        ..state = {'bri': 25, 'cct': 4300, 'outputReady': false};
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: SingleControlPage(
            ble: ble,
            store: sampleStore(),
            remoteId: 'AA:BB:CC:DD:EE:01',
          ),
        ),
      );
      expect(find.textContaining('灯具输出未就绪'), findsOneWidget);
      final save = find.widgetWithText(OutlinedButton, '保存方案').first;
      expect(tester.widget<OutlinedButton>(save).onPressed, isNull);
      ble.state = {...ble.state, 'outputReady': true};
      ble.notifyListeners();
      await tester.pump();
      expect(find.textContaining('灯具输出未就绪'), findsNothing);
      expect(tester.widget<OutlinedButton>(save).onPressed, isNotNull);
    },
  );

  test(
    'unconfirmed changes never update cache or qualify for replay',
    () async {
      final color = const LampHsl(120, 90, 50).toJson();
      for (final reply in <Map<String, dynamic>>[
        {},
        {'bri': 80},
        {'cct': 5000},
        {'bri': 79, 'cct': 5000},
        {'bri': 80, 'cct': 4900},
        {'bri': 80, 'cct': 5000, 'mode': 'hsl'},
        {'bri': 80, 'cct': 5000, 'mode': 'invalid'},
        {'bri': 80, 'cct': 5000, 'outputReady': false},
        {'bri': 10, 'mode': 'hsl', 'hsl': color},
      ]) {
        final ble = ControlBle()..acknowledgement = reply;
        final store = sampleStore();
        final result = await dispatchPatch(
          ble: ble,
          store: store,
          remoteId: store.devices.single.remoteId,
          patch: reply.containsKey('hsl')
              ? {'bri': 0, 'hsl': color}
              : {'bri': 80, 'cct': 5000},
        );
        expect(result.status, 'unknown', reason: '$reply');
        expect(result.canRetry, isFalse);
        expect(ble.writes, hasLength(1));
        expect(store.devices.single.lastBri, 25);
        expect(store.devices.single.lastCct, 4300);
        expect(store.devices.single.lastHsl, isNull);
      }
    },
  );

  test('unready output cannot match a scene on readback', () async {
    final ble = ControlBle()
      ..readback = {'bri': 25, 'cct': 4300, 'outputReady': false};
    final store = sampleStore();
    final result = await querySceneEntry(
      ble: ble,
      store: store,
      entry: SceneEntry(
        remoteId: store.devices.single.remoteId,
        bri: 25,
        cct: 4300,
        on: true,
      ),
    );
    expect(result.status, 'unknown');
    expect(ble.writes, isEmpty);
    expect(store.devices.single.lastOn, isFalse);
  });

  test(
    'brightness patch sends no color field and waits for ACK before cache mutation',
    () async {
      final ble = ControlBle()..pending = Completer<void>();
      final store = sampleStore();
      final future = dispatchPatch(
        ble: ble,
        store: store,
        remoteId: 'AA:BB:CC:DD:EE:01',
        patch: {'bri': 80},
      );
      await Future<void>.delayed(Duration.zero);
      expect(ble.writes, [
        {'bri': 80},
      ]);
      expect(store.devices.single.lastBri, 25);
      expect(store.devices.single.lastOn, false);
      ble.pending!.complete();
      await future;
      expect(store.devices.single.lastBri, 80);
      expect(store.devices.single.lastCct, 4300);
    },
  );
  testWidgets('scene partial retry keeps applied and unknown out of replay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = SceneBle();
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SceneDetailPage(ble: ble, store: sceneStore(), sceneId: 'scene'),
      ),
    );
    await tester.tap(find.textContaining('应用方案'));
    await tester.pumpAndSettle();
    expect(ble.remoteWrites.length, 4);
    await tester.tap(find.text('仅重试未执行的项'));
    await tester.pumpAndSettle();
    expect(ble.remoteWrites, [
      'AA:BB:CC:DD:EE:01',
      'AA:BB:CC:DD:EE:02',
      'AA:BB:CC:DD:EE:03',
      'AA:BB:CC:DD:EE:04',
      'AA:BB:CC:DD:EE:02',
      'AA:BB:CC:DD:EE:04',
    ]);
    expect(tester.takeException(), null);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    // Unknown remains separately recoverable after the retry's subset dialog.
    expect(find.text('读取当前状态'), findsOneWidget);
  });
  testWidgets('scene query locks full apply after result dialog closes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = SceneBle()..queryGate = Completer<void>();
    addTearDown(() {
      if (!ble.queryGate!.isCompleted) ble.queryGate!.complete();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SceneDetailPage(ble: ble, store: sceneStore(), sceneId: 'scene'),
      ),
    );
    await tester.tap(find.textContaining('应用方案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取当前状态').last);
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '应用方案（逐灯确认）'))
          .onPressed,
      null,
    );
    expect(ble.remoteWrites.length, 4);
    ble.queryGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('当前状态读取'), findsOneWidget);
    expect(find.textContaining('当前状态符合目标'), findsWidgets);
  });
  testWidgets('full scene replay warns before resending an unknown request', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ble = SceneBle();
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SceneDetailPage(ble: ble, store: sceneStore(), sceneId: 'scene'),
      ),
    );
    await tester.tap(find.textContaining('应用方案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('应用方案'));
    await tester.pumpAndSettle();
    expect(find.text('有灯具结果尚未确认'), findsOneWidget);
    expect(ble.remoteWrites.length, 4);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(ble.remoteWrites.length, 4);
  });
  test('preflight rejects without sending', () async {
    var writes = 0;
    await expectLater(
      exchangeCommand(
        ready: false,
        busy: false,
        write: () async {
          writes++;
        },
        waitResponse: () async => {'ok': true},
      ),
      throwsA(
        isA<CommandFailure>().having((e) => e.status, 'status', 'notSent'),
      ),
    );
    expect(writes, 0);
  });
  test('write errors and lost replies remain unknown', () async {
    for (final failsAtWrite in [true, false]) {
      await expectLater(
        exchangeCommand(
          ready: true,
          busy: false,
          write: () async {
            if (failsAtWrite) throw StateError('disconnect');
          },
          waitResponse: () async => throw TimeoutException('lost'),
        ),
        throwsA(
          isA<CommandFailure>().having((e) => e.status, 'status', 'unknown'),
        ),
      );
    }
  });
  test('negative response fails and positive response applies', () async {
    await expectLater(
      exchangeCommand(
        ready: true,
        busy: false,
        write: () async {},
        waitResponse: () async => {'ok': false, 'error': 'RANGE'},
      ),
      throwsA(
        isA<CommandFailure>().having((e) => e.status, 'status', 'failed'),
      ),
    );
    expect(
      await exchangeCommand(
        ready: true,
        busy: false,
        write: () async {},
        waitResponse: () async => {
          'ok': true,
          'result': {'bri': 30},
        },
      ),
      {'bri': 30},
    );
  });
  test(
    'color patch preserves brightness and output; temporary connections preserve prohibition',
    () async {
      final ble = ControlBle()..automaticConnectionAllowed = false;
      final store = sampleStore();
      final result = await dispatchPatch(
        ble: ble,
        store: store,
        remoteId: 'AA:BB:CC:DD:EE:01',
        patch: {'cct': 6500},
      );
      expect(result.status, 'applied');
      expect(ble.writes, [
        {'cct': 6500},
      ]);
      final cached = store.devices.single;
      expect(cached.lastBri, 25);
      expect(cached.lastOn, false);
      expect(cached.lastCct, 6500);
      expect(ble.disconnects, [true]);
      expect(ble.automaticConnectionAllowed, false);
    },
  );
  test('full acknowledged state overrides stale untouched cache', () async {
    final ble = ControlBle()..acknowledgement = {'bri': 70, 'cct': 6500};
    final store = sampleStore();
    await dispatchPatch(
      ble: ble,
      store: store,
      remoteId: 'AA:BB:CC:DD:EE:01',
      patch: {'cct': 6500},
    );
    expect(ble.writes, [
      {'cct': 6500},
    ]);
    expect(store.devices.single.lastBri, 70);
    expect(store.devices.single.lastOn, true);
  });
  test('busy query keeps ongoing connection intact', () async {
    final ble = ControlBle()
      ..busy = true
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:02')
      ..ready = true;
    final result = await querySceneEntry(
      ble: ble,
      store: sampleStore(),
      entry: const SceneEntry(
        remoteId: 'AA:BB:CC:DD:EE:01',
        bri: 25,
        cct: 4300,
        on: true,
      ),
    );
    expect(result.status, 'unknown');
    expect(ble.device!.remoteId.str, 'AA:BB:CC:DD:EE:02');
    expect(ble.disconnects, isEmpty);
  });
  test('unknown write does not alter cache or qualify for retry', () async {
    final ble = ControlBle()..failure = const CommandFailure('unknown', 'lost');
    final store = sampleStore();
    final result = await dispatchPatch(
      ble: ble,
      store: store,
      remoteId: 'AA:BB:CC:DD:EE:01',
      patch: {'bri': 80},
    );
    expect(result.status, 'unknown');
    expect(result.canRetry, false);
    expect(store.devices.single.lastBri, 25);
    expect(store.devices.single.lastOn, false);
  });
  test('removed entries never connect or send', () async {
    final ble = ControlBle();
    final result = await dispatchOne(
      ble: ble,
      store: sampleStore(),
      remoteId: 'removed',
      bri: 80,
      cct: 6500,
      on: true,
    );
    expect(result.status, 'notSent');
    expect(ble.writes, isEmpty);
    expect(ble.device, null);
  });
  test('query only matches present state and never calls set', () async {
    final ble = ControlBle();
    final result = await querySceneEntry(
      ble: ble,
      store: sampleStore(),
      entry: const SceneEntry(
        remoteId: 'AA:BB:CC:DD:EE:01',
        bri: 25,
        cct: 4300,
        on: true,
      ),
    );
    expect(result.status, 'matched');
    expect(result.statusText, '当前状态符合目标');
    expect(result.canRetry, false);
    expect(ble.writes, isEmpty);
  });

  test(
    'local RGB scene round-trips and matches mode and colour on readback',
    () async {
      const hsl = LampHsl(240, 90, 50);
      const entry = SceneEntry(
        remoteId: 'AA:BB:CC:DD:EE:01',
        bri: 25,
        cct: 4300,
        on: true,
        hsl: hsl,
      );
      final reloaded = SceneEntry.fromJson(entry.toJson());
      expect(reloaded.hsl, hsl);
      final patch = {'bri': 25, 'hsl': hsl.toJson()};
      expect(reloaded.controlPatch, patch);
      final legacy = SceneEntry.fromJson({
        'remoteId': entry.remoteId,
        'bri': 25,
        'cct': 4300,
        'on': true,
      });
      expect(legacy.controlPatch, {'bri': 25, 'cct': 4300});

      final store = sampleStore();
      final ble = ControlBle()
        ..acknowledgement = {
          'bri': 25,
          'cct': 4300,
          'mode': 'hsl',
          'hsl': hsl.toJson(),
        };
      final outcomes = await dispatchAll(
        ble: ble,
        store: store,
        entries: [reloaded],
        onProgress: (_) {},
      );
      expect(outcomes.single.status, 'applied');
      expect(ble.writes.single, patch);
      expect(store.devices.single.lastHsl, hsl);
      final savedDevice = KnownDevice.fromJson(store.devices.single.toJson());
      expect(savedDevice.lastHsl, hsl);
      ble.readback = {
        'bri': 25,
        'cct': 4300,
        'mode': 'hsl',
        'hsl': hsl.toJson(),
      };
      expect(
        (await querySceneEntry(ble: ble, store: store, entry: reloaded)).status,
        'matched',
      );
      expect(
        (await querySceneEntry(ble: ble, store: store, entry: legacy)).status,
        'unknown',
      );
      ble.readback = {
        'bri': 25,
        'cct': 4300,
        'mode': 'cct',
        'hsl': hsl.toJson(),
      };
      expect(
        (await querySceneEntry(ble: ble, store: store, entry: reloaded)).status,
        'unknown',
      );
      expect(store.devices.single.lastHsl, isNull);
    },
  );
  testWidgets(
    'single control disables every slider and fixed actions while busy',
    (tester) async {
      final ble = ControlBle()
        ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
        ..ready = true
        ..state = {'bri': 25, 'cct': 4300}
        ..busy = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: SingleControlPage(
            ble: ble,
            store: sampleStore(),
            remoteId: 'AA:BB:CC:DD:EE:01',
          ),
        ),
      );
      expect(
        tester
            .widgetList<Slider>(find.byType(Slider))
            .every((s) => s.onChanged == null),
        true,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '保存方案'))
            .onPressed,
        null,
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '关灯'))
            .onPressed,
        null,
      );
      ble.busy = false;
      ble.notifyListeners();
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '关灯'))
            .onPressed,
        isNotNull,
      );
    },
  );

  test('unconfirmed RGB reply is not presented as applied', () async {
    final store = sampleStore();
    final ble = ControlBle()..acknowledgement = {'bri': 25, 'cct': 4300};
    final result = await dispatchPatch(
      ble: ble,
      store: store,
      remoteId: 'AA:BB:CC:DD:EE:01',
      patch: {'hsl': const LampHsl(240, 100, 50).toJson()},
    );
    expect(result.status, 'unknown');
    expect(store.devices.single.lastHsl, isNull);
    expect(ble.writes, hasLength(1));
  });
  testWidgets('leaving group waits current write and stops later lamps', (
    tester,
  ) async {
    final ble = ControlBle()..pending = Completer<void>();
    final store = AppStore.seeded(
      groups: const [LampGroup(id: 'g', name: '采访')],
      devices: const [
        KnownDevice(
          remoteId: 'AA:BB:CC:DD:EE:01',
          name: '主光',
          sn: '1',
          lastConnectedAt: 1,
          groupId: 'g',
        ),
        KnownDevice(
          remoteId: 'AA:BB:CC:DD:EE:02',
          name: '辅光',
          sn: '2',
          lastConnectedAt: 1,
          groupId: 'g',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: GroupControlPage(ble: ble, store: store, groupId: 'g'),
      ),
    );
    await tester.tap(find.text('暖光 2700 K'));
    await tester.pump();
    expect(ble.writes, [
      {'cct': 2700},
    ]);
    await tester.pumpWidget(const SizedBox());
    ble.pending!.complete();
    await tester.pump();
    expect(ble.writes.length, 1);
    expect(store.devices.first.lastCct, 2700);
    expect(store.devices.last.lastCct, null);
    expect(tester.takeException(), null);
  });

  testWidgets(
    'RGB control uses confirmed device HSL and sends a colour patch',
    (tester) async {
      final ble = ControlBle()
        ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
        ..ready = true
        ..state = {
          'bri': 25,
          'cct': 4300,
          'mode': 'hsl',
          'hsl': {'hue': 0, 'saturation': 80, 'lightness': 50},
        };
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: SingleControlPage(
            ble: ble,
            store: sampleStore(),
            remoteId: 'AA:BB:CC:DD:EE:01',
          ),
        ),
      );
      await tester.scrollUntilVisible(find.byTooltip('蓝色'), 220);
      await tester.tap(find.byTooltip('蓝色'));
      await tester.pumpAndSettle();
      expect(ble.writes, [
        {
          'hsl': {'hue': 240, 'saturation': 100, 'lightness': 50},
        },
      ]);
    },
  );

  testWidgets('single-light RGB page saves the confirmed colour as a scene', (
    tester,
  ) async {
    const hsl = LampHsl(262, 86, 60);
    final store = sampleStore();
    final ble = ControlBle()
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
      ..ready = true
      ..state = {'bri': 25, 'cct': 4300, 'mode': 'hsl', 'hsl': hsl.toJson()};
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SingleControlPage(
          ble: ble,
          store: store,
          remoteId: 'AA:BB:CC:DD:EE:01',
        ),
      ),
    );
    await tester.tap(find.text('保存方案'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '紫色背景光');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.scenes.single.name, '紫色背景光');
    expect(store.scenes.single.entries.single.hsl, hsl);
    expect(ble.writes, isEmpty);
  });

  testWidgets('colour mode remains on CCT until the lamp confirms RGB', (
    tester,
  ) async {
    final ble = ControlBle()
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
      ..ready = true
      ..state = {'bri': 25, 'cct': 4300};
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.light),
        home: SingleControlPage(
          ble: ble,
          store: sampleStore(),
          remoteId: 'AA:BB:CC:DD:EE:01',
        ),
      ),
    );
    final rgbTab = find.text('彩光 RGB');
    expect(rgbTab, findsNothing);

    const hsl = {'hue': 10, 'saturation': 80, 'lightness': 50};
    ble.state = {...ble.state, 'mode': 'cct', 'hsl': hsl};
    ble.notifyListeners();
    await tester.pump();
    await tester.scrollUntilVisible(rgbTab, 180);
    await tester.tap(rgbTab);
    await tester.pumpAndSettle();
    expect(ble.writes, [
      {'hsl': hsl},
    ]);
    expect(find.byTooltip('蓝色'), findsNothing);

    ble.state = {...ble.state, 'mode': 'hsl'};
    ble.notifyListeners();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byTooltip('蓝色'), 180);
    expect(find.byTooltip('蓝色'), findsOneWidget);
  });
}
