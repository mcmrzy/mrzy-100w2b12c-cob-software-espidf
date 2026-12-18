// Actual Flutter implementation preview. Demo device data never enters main.dart.
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'ble_controller.dart';
import 'cloud/product_cloud.dart';
import 'local_store.dart';
import 'main.dart';
import 'ui_theme.dart';

const demoId = 'AA:BB:CC:DD:EE:01';

class PreviewBle extends BleController {
  PreviewBle({bool connected = false, bool thermal = false}) {
    records = {
      demoId: {
        'sn': 'ME-MY120WY-001122334455',
        'firmware': '1.2.4',
        'bri': 45,
        'cct': 4300,
        'actual': thermal ? 30 : 45,
        'limit': thermal ? 30 : 100,
        'thermal_reason': thermal ? 1 : 0,
        'revision': 1,
        'sound': true,
      },
      'AA:BB:CC:DD:EE:02': {
        'sn': 'ME-MY120WY-001122334466',
        'firmware': '1.2.4',
        'bri': 25,
        'cct': 4300,
        'revision': 1,
      },
      'AA:BB:CC:DD:EE:03': {
        'sn': 'ME-MY120WY-001122334477',
        'firmware': '1.2.4',
        'bri': 15,
        'cct': 3200,
        'revision': 1,
      },
    };
    if (connected) {
      device = BluetoothDevice.fromId(demoId);
      ready = true;
      receivedAt = DateTime.now();
      state = Map.of(records[demoId]!);
    }
  }
  late final Map<String, Map<String, dynamic>> records;
  @override
  Stream<BluetoothAdapterState> get adapterStates => const Stream.empty();
  @override
  BluetoothAdapterState get adapterState => BluetoothAdapterState.on;
  @override
  Future<void> connect(BluetoothDevice target) async {
    device = target;
    ready = true;
    receivedAt = DateTime.now();
    state = Map.of(records[target.remoteId.str]!);
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (!ready) throw StateError('演示灯具未连接');
    if (op == 'product.identity') {
      return {
        ...state,
        'device_id': '',
        'model_id': 'MY-COB-120W-WY',
        'hw_revision': '',
        'cloud_configured': false,
        'capabilities': <String>[],
      };
    }
    if (op.startsWith('product.')) {
      throw StateError('演示灯具无法完成实体绑定或固件升级，请使用已配置的真实灯具');
    }
    if (op == 'set') {
      state = {
        ...state,
        ...args,
        if (args.containsKey('hsl')) 'mode': 'hsl',
        if (args.containsKey('cct')) 'mode': 'cct',
        'revision': (state['revision'] as int? ?? 0) + 1,
      };
      records[device!.remoteId.str] = Map.of(state);
    }
    receivedAt = DateTime.now();
    notifyListeners();
    return Map.of(state);
  }

  @override
  Future<void> disconnect({bool automatic = false}) async {
    ready = false;
    device = null;
    state = {};
    receivedAt = null;
    if (!automatic) automaticConnectionAllowed = false;
    notifyListeners();
  }
}

void main() {
  final params = Uri.base.queryParameters;
  final controller = PreviewBle(
    connected: params['v'] != 'offline',
    thermal: params['v'] == 'thermal',
  );
  final store = AppStore.seeded(
    themeMode: params['theme'] == 'dark' ? ThemeMode.dark : ThemeMode.light,
    studioName: '我的工作室',
    groups: const [LampGroup(id: 'studio', name: '直播间')],
    presets: const [LightPreset(name: '柔和主光', bri: 45, cct: 4300)],
    devices: const [
      KnownDevice(
        remoteId: demoId,
        name: '左侧主光',
        sn: 'ME-MY120WY-001122334455',
        role: '主光',
        groupId: 'studio',
        lastConnectedAt: 3,
        lastBri: 45,
        lastCct: 4300,
        lastOn: true,
        firmwareVersion: '1.2.4',
      ),
      KnownDevice(
        remoteId: 'AA:BB:CC:DD:EE:02',
        name: '右侧辅光',
        sn: 'ME-MY120WY-001122334466',
        role: '辅光',
        groupId: 'studio',
        lastConnectedAt: 2,
        lastBri: 25,
        lastCct: 4300,
        lastOn: true,
        firmwareVersion: '1.2.4',
      ),
      KnownDevice(
        remoteId: 'AA:BB:CC:DD:EE:03',
        name: '背景光',
        sn: 'ME-MY120WY-001122334477',
        role: '背景光',
        groupId: 'studio',
        lastConnectedAt: 1,
        lastBri: 15,
        lastCct: 3200,
        lastOn: true,
        firmwareVersion: '1.2.4',
      ),
    ],
    scenes: [
      Scene(
        id: 'live',
        name: '桌面直播',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        entries: const [
          SceneEntry(remoteId: demoId, bri: 45, cct: 4300, on: true),
          SceneEntry(
            remoteId: 'AA:BB:CC:DD:EE:02',
            bri: 25,
            cct: 4300,
            on: true,
          ),
          SceneEntry(
            remoteId: 'AA:BB:CC:DD:EE:03',
            bri: 15,
            cct: 3200,
            on: true,
          ),
        ],
      ),
    ],
  );
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: cobluxTheme(Brightness.light),
      home: Scaffold(
        backgroundColor: const Color(0xFFEAF4FF),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.all(8),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    const Text('蓝牙演示 · 账号本地服务', style: TextStyle(fontSize: 12)),
                    ListenableBuilder(
                      listenable: controller,
                      builder: (_, _) => TextButton(
                        onPressed: controller.ready
                            ? controller.disconnect
                            : null,
                        child: const Text('模拟断线'),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 430,
                      maxHeight: 850,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: CobLuxApp(
                        controller: controller,
                        store: store,
                        cloud: ProductCloud(
                          endpoint: 'http://127.0.0.1:8090',
                          allowLocal: true,
                          debugMode: true,
                          vault: MemorySessionVault(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
