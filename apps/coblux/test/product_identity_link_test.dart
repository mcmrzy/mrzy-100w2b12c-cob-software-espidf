import 'package:coblux/local_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('legacy SN is not silently promoted to cloud identity', () {
    final old = KnownDevice.fromJson({
      'remoteId': 'nearby',
      'sn': 'ME-MY120WY-001122334455',
    });
    expect(old.deviceId, isEmpty);
  });
  test('confirmed product identity persists without binding by SN', () async {
    final store = AppStore();
    store.rememberDevice(
      remoteId: 'nearby',
      advName: '灯具',
      sn: 'SN',
      deviceId: 'random-device',
    );
    await Future<void>.delayed(Duration.zero);
    final restored = AppStore();
    await restored.load();
    expect(restored.devices.single.deviceId, 'random-device');
    store.rememberDevice(remoteId: 'nearby', advName: '灯具', sn: 'SN');
    expect(store.devices.single.deviceId, 'random-device');
    expect(store.devices.single.copyWith(name: '主光').deviceId, 'random-device');
  });
}
