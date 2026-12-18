import 'package:coblux/local_store.dart';
import 'package:coblux/ble_controller.dart';
import 'package:coblux/ui_theme.dart';
import 'package:coblux/ui_kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('new installation uses the approved light theme', () async {
    final store = AppStore();
    await store.load();
    expect(store.themeMode, ThemeMode.light);
    expect(store.shootingDark, false);
  });

  test('existing global theme choice survives loading', () async {
    SharedPreferences.setMockInitialValues({
      'themeMode': 'dark',
      'shootingDark': true,
    });
    final store = AppStore();
    await store.load();
    expect(store.themeMode, ThemeMode.dark);
  });

  test(
    'legacy shooting preference does not select a global dark theme',
    () async {
      SharedPreferences.setMockInitialValues({'shootingDark': true});
      final store = AppStore();
      await store.load();
      expect(store.themeMode, ThemeMode.light);
    },
  );

  test('remembered BLE identity persists and loads into a new store', () async {
    final store = AppStore();
    store.rememberDevice(
      remoteId: 'lamp',
      advName: 'Lamp',
      sn: 'SN-B',
      modelId: 'MODEL-B',
      hardwareRevision: 'B2',
      firmwareVersion: '2.0.1',
    );
    // rememberDevice queues asynchronous persistence; wait for all writes to settle.
    await Future<void>.delayed(Duration.zero);
    final reloaded = AppStore();
    await reloaded.load();
    expect(reloaded.devices.single.modelId, 'MODEL-B');
    expect(reloaded.devices.single.hardwareRevision, 'B2');
    expect(reloaded.devices.single.firmwareVersion, '2.0.1');
  });

  test('studio theme keeps the warm selection and high-contrast controls', () {
    final theme = cobluxTheme(Brightness.light);
    expect(theme.scaffoldBackgroundColor, const Color(0xFFF5F5F2));
    expect(theme.colorScheme.primary, const Color(0xFF202122));
    expect(theme.navigationBarTheme.backgroundColor, Colors.white);
    expect(theme.navigationBarTheme.indicatorColor, const Color(0xFFFFD275));
    expect(
      theme.navigationBarTheme.iconTheme!.resolve({
        WidgetState.selected,
      })!.color,
      theme.colorScheme.primary,
    );
  });

  test(
    'legacy identities stay unknown except for the exact supported SN pattern',
    () {
      KnownDevice old(String sn) =>
          KnownDevice.fromJson({'remoteId': 'lamp', 'sn': sn});
      expect(old('ME-MY120WY-001122aAbBcC').displayModel, 'MY-COB-120W-WY');
      expect(old('ME-MY120WY-00112233445').displayModel, '尚未提供');
      expect(old('xME-MY120WY-001122334455').displayModel, '尚未提供');
      expect(old('').firmwareVersion, '');
    },
  );

  test(
    'device identity survives serialization and a reconnect without metadata',
    () {
      final original = KnownDevice.fromJson({'remoteId': 'lamp', 'sn': ''})
          .copyWith(
            modelId: 'MODEL-B',
            hardwareRevision: 'B2',
            firmwareVersion: '2.0.1',
          );
      final decoded = KnownDevice.fromJson(original.toJson());
      expect(decoded.displayModel, 'MODEL-B');
      expect(decoded.hardwareRevision, 'B2');
      expect(decoded.firmwareVersion, '2.0.1');
      final store = AppStore.seeded(devices: [decoded]);
      store.rememberDevice(remoteId: 'lamp', advName: 'Lamp', sn: '');
      expect(store.devices.single.firmwareVersion, '2.0.1');
      store.rememberDevice(
        remoteId: 'lamp',
        advName: 'Lamp',
        sn: '',
        firmwareVersion: '2.0.2',
      );
      expect(store.devices.single.firmwareVersion, '2.0.2');
      expect(store.devices.single.modelId, 'MODEL-B');
    },
  );

  test('safeRemember records identity from actual BLE state field names', () {
    final store = AppStore();
    final ble = BleController()
      ..device = BluetoothDevice.fromId('AA:BB:CC:DD:EE:01')
      ..ready = true
      ..state = {
        'sn': 'ME-MY120WY-001122334455',
        'model': 'MY-COB-120W-WY',
        'hw_revision': 'Rev B',
        'firmware': '1.2.4',
      };
    ble.safeRemember(store);
    final saved = store.devices.single;
    expect(saved.modelId, 'MY-COB-120W-WY');
    expect(saved.hardwareRevision, 'Rev B');
    expect(saved.firmwareVersion, '1.2.4');
    ble.state = {'sn': saved.sn};
    ble.safeRemember(store);
    expect(store.devices.single.firmwareVersion, '1.2.4');
    ble.dispose();
  });

  testWidgets('shared studio components work in both global themes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(brightness),
          home: const Scaffold(
            body: StudioBackdrop(
              child: StudioHero(
                title: '工作室',
                subtitle: '开始布光',
                child: RoleLampIcon(role: '辅光'),
              ),
            ),
          ),
        ),
      );
      expect(find.text('工作室'), findsOneWidget);
      expect(find.text('开始布光'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
