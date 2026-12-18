import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'ble_controller.dart';
import 'command_exchange.dart';
import 'local_store.dart';
import 'lamp_color.dart';
import 'ui_kit.dart';

class DispatchOutcome {
  const DispatchOutcome(this.remoteId, this.status, this.detail);
  final String remoteId;
  final String status;
  final String detail;
  bool get canRetry => status == 'notSent' || status == 'failed';
}

extension DispatchOutcomeText on DispatchOutcome {
  String get statusText => switch (status) {
    'applied' => '已应用',
    'unknown' => '结果未知',
    'notSent' => '未发送',
    'matched' => '当前状态符合目标',
    _ => '失败',
  };
}

// Older CCT-only lamps omit both mode and outputReady. Every requested
// value still has to be present in the reply, including zero brightness.
bool _confirmsPatch(Map<String, dynamic> patch, Map<String, dynamic> state) {
  if (state.containsKey('outputReady') && state['outputReady'] != true) {
    return false;
  }
  if (patch.containsKey('bri') && state['bri'] != patch['bri']) return false;
  if (patch.containsKey('cct')) {
    if (state.containsKey('mode') && state['mode'] != 'cct') return false;
    return !patch.containsKey('hsl') && state['cct'] == patch['cct'];
  }
  if (patch.containsKey('hsl')) {
    final color = LampHsl.fromState(patch['hsl']);
    return color != null && color == LampHsl.active(state);
  }
  return patch.containsKey('bri');
}

Future<DispatchOutcome> dispatchPatch({
  required BleController ble,
  required AppStore store,
  required String remoteId,
  required Map<String, dynamic> patch,
}) async {
  final wasConnected = ble.connectedRemoteId == remoteId;
  final allowed = ble.automaticConnectionAllowed;
  var attemptingCommand = false;
  try {
    if (store.deviceByRemoteId(remoteId) == null) {
      return DispatchOutcome(remoteId, 'notSent', '灯具已移除，请重新映射方案');
    }
    if (ble.busy || ble.connecting) {
      return DispatchOutcome(remoteId, 'notSent', '上一条操作处理中');
    }
    if (!wasConnected) await ble.connect(BluetoothDevice.fromId(remoteId));
    attemptingCommand = true;
    final confirmed = await ble.command('set', patch);
    if (!_confirmsPatch(patch, confirmed)) {
      return DispatchOutcome(
        remoteId,
        'unknown',
        confirmed['outputReady'] == false
            ? '灯具输出未就绪，请检查灯具后读取当前状态'
            : '灯具回传参数不完整或与设置不符，请读取当前状态',
      );
    }
    final confirmedColor = LampHsl.active(confirmed);
    if (ble.state['sn'] is String && (ble.state['sn'] as String).isNotEmpty) {
      ble.safeRemember(store);
    }
    final previous = store.deviceByRemoteId(remoteId);
    final bri = (confirmed['bri'] as num?)?.toInt();
    final cct = (confirmed['cct'] as num?)?.toInt();
    store.updateDeviceParams(
      remoteId,
      bri: bri ?? previous?.lastBri,
      cct: cct ?? previous?.lastCct,
      on: bri == null ? previous?.lastOn : bri > 0,
      hsl: confirmed['mode'] == 'hsl'
          ? confirmedColor
          : confirmed['mode'] == 'cct' || patch.containsKey('cct')
          ? null
          : previous?.lastHsl,
    );
    return DispatchOutcome(remoteId, 'applied', '已应用');
  } catch (error) {
    return DispatchOutcome(
      remoteId,
      error is CommandFailure
          ? error.status
          : attemptingCommand
          ? 'unknown'
          : 'notSent',
      friendly(error.toString()),
    );
  } finally {
    try {
      if (!wasConnected && ble.connectedRemoteId == remoteId) {
        await ble.disconnect(automatic: true);
      }
    } catch (_) {
    } finally {
      ble.automaticConnectionAllowed = allowed;
    }
  }
}

Future<DispatchOutcome> dispatchOne({
  required BleController ble,
  required AppStore store,
  required String remoteId,
  required int bri,
  required int cct,
  required bool on,
}) => dispatchPatch(
  ble: ble,
  store: store,
  remoteId: remoteId,
  patch: {'bri': on ? bri : 0, 'cct': cct},
);

Future<DispatchOutcome> querySceneEntry({
  required BleController ble,
  required AppStore store,
  required SceneEntry entry,
}) async {
  final wasConnected = ble.connectedRemoteId == entry.remoteId;
  final allowed = ble.automaticConnectionAllowed;
  try {
    if (store.deviceByRemoteId(entry.remoteId) == null) {
      return DispatchOutcome(entry.remoteId, 'notSent', '灯具已移除，请重新映射方案');
    }
    if (ble.busy || ble.connecting) {
      return DispatchOutcome(entry.remoteId, 'unknown', '上一条操作处理中，请稍后读取当前状态');
    }
    if (!wasConnected) {
      await ble.connect(BluetoothDevice.fromId(entry.remoteId));
    }
    final current = await ble.command('get');
    if (current.containsKey('outputReady') && current['outputReady'] != true) {
      return DispatchOutcome(entry.remoteId, 'unknown', '灯具输出未就绪，请检查灯具');
    }
    if (current['bri'] is! int ||
        (current['mode'] == 'hsl'
            ? LampHsl.active(current) == null
            : current['cct'] is! int ||
                  (current.containsKey('mode') && current['mode'] != 'cct'))) {
      return DispatchOutcome(entry.remoteId, 'unknown', '灯具回传的状态不完整，请重新读取');
    }
    if (ble.state['sn'] is String && (ble.state['sn'] as String).isNotEmpty) {
      ble.safeRemember(store);
    }
    final previous = store.deviceByRemoteId(entry.remoteId);
    final bri = (current['bri'] as num?)?.toInt();
    final hsl = LampHsl.active(current);
    store.updateDeviceParams(
      entry.remoteId,
      bri: bri ?? previous?.lastBri,
      cct: (current['cct'] as num?)?.toInt() ?? previous?.lastCct,
      on: bri == null ? previous?.lastOn : bri > 0,
      hsl: hsl,
    );
    final matches = _confirmsPatch(entry.controlPatch, current);
    return DispatchOutcome(
      entry.remoteId,
      matches ? 'matched' : 'unknown',
      matches ? '当前状态符合目标；原命令仍未确认' : '当前状态与目标不同，请检查现场',
    );
  } catch (error) {
    return DispatchOutcome(entry.remoteId, 'unknown', '读取当前状态失败：$error');
  } finally {
    try {
      if (!wasConnected && ble.connectedRemoteId == entry.remoteId) {
        await ble.disconnect(automatic: true);
      }
    } catch (_) {
    } finally {
      ble.automaticConnectionAllowed = allowed;
    }
  }
}

Future<List<DispatchOutcome>> dispatchAll({
  required BleController ble,
  required AppStore store,
  required List<SceneEntry> entries,
  required void Function(String deviceName) onProgress,
  bool Function()? shouldContinue,
}) async {
  final outcomes = <DispatchOutcome>[];
  for (final entry in entries) {
    if (shouldContinue != null && !shouldContinue()) break;
    onProgress(store.deviceByRemoteId(entry.remoteId)?.name ?? '灯具');
    outcomes.add(
      await dispatchPatch(
        ble: ble,
        store: store,
        remoteId: entry.remoteId,
        patch: entry.controlPatch,
      ),
    );
  }
  return outcomes;
}
