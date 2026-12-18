import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coblux/ble_controller.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/main.dart';
import 'package:coblux/pages/single_control.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

class TestBle extends BleController {
  final attempts = <String>[];
  bool fail = false;
  @override
  Stream<BluetoothAdapterState> get adapterStates => const Stream.empty();
  @override
  BluetoothAdapterState get adapterState => BluetoothAdapterState.on;
  @override
  Future<void> connect(BluetoothDevice target) async {
    attempts.add(target.remoteId.str);
    if (fail) throw StateError('out of range');
    ready = true;
    notifyListeners();
  }
}

void main() {
  testWidgets('unreachable lamp opens its control page with a retry action', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: 'AA:BB:CC:DD:EE:01',
          name: '离线背景灯',
          sn: 'SN',
          lastConnectedAt: 1,
          lastBri: 15,
          lastCct: 4300,
        ),
      ],
    );
    final ble = TestBle()..fail = true;
    await tester.pumpWidget(CobLuxApp(controller: ble, store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('离线背景灯'));
    await tester.pumpAndSettle();
    expect(ble.attempts, ['AA:BB:CC:DD:EE:01']);
    expect(find.byType(SingleControlPage), findsOneWidget);
    expect(find.text('重新连接'), findsOneWidget);
    expect(find.text('4300'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Remembered lamp connects on launch and retries only when permitted',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'devices': [
          jsonEncode(
            const KnownDevice(
              remoteId: 'AA:BB:CC:DD:EE:01',
              name: 'Older',
              sn: '1',
              lastConnectedAt: 1,
            ).toJson(),
          ),
          jsonEncode(
            const KnownDevice(
              remoteId: 'AA:BB:CC:DD:EE:02',
              name: 'Recent',
              sn: '2',
              lastConnectedAt: 2,
            ).toJson(),
          ),
        ],
      });
      final store = AppStore();
      await store.load();
      final ble = TestBle();
      await tester.pumpWidget(CobLuxApp(controller: ble, store: store));
      await tester.pump();
      expect(ble.attempts, ['AA:BB:CC:DD:EE:02']);
      ble.ready = false;
      ble.fail = true;
      ble.notifyListeners();
      await tester.pump(const Duration(seconds: 5));
      expect(ble.attempts.length, 2);
      ble.connecting = true;
      await tester.pump(const Duration(seconds: 5));
      expect(ble.attempts.length, 2);
      ble.connecting = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 5));
      expect(ble.attempts.length, 2);
      ble.fail = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(ble.attempts.length, 3);
      // No physical device in this fake: exercise the actual disconnect opt-out.
      await ble.disconnect();
      await tester.pump(const Duration(seconds: 5));
      expect(ble.attempts.length, 3);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
