import 'brand.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'protocol.dart';
import 'command_exchange.dart';

class BleController extends ChangeNotifier {
  Stream<BluetoothAdapterState> get adapterStates =>
      FlutterBluePlus.adapterState;
  BluetoothAdapterState get adapterState => FlutterBluePlus.adapterStateNow;
  BluetoothDevice? device;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _values;
  StreamSubscription<BluetoothConnectionState>? _connection;
  final _decoder = LineDecoder();
  Completer<Map<String, dynamic>>? _pending;
  int _id = 0;
  int _generation = 0;
  int get connectionGeneration => _generation;
  bool _eventRefreshScheduled = false;
  Map<String, dynamic> state = {};
  DateTime? receivedAt;
  bool ready = false;
  bool busy = false;
  bool connecting = false;
  bool automaticConnectionAllowed = true;

  /// 最近一次 `wifi.status` 结果；协议要求重连后重新查询，
  /// 用于提示上一段连接中未完成的配网操作。
  Map<String, dynamic>? lastWifiStatus;

  /// 当前在途指令的 op（用于卡内局部提交反馈）。
  String? pendingOp;
  String message = '连接灯具后可调节';

  Future<void> connect(BluetoothDevice target) async {
    if (connecting) throw StateError('正在连接灯具，请稍候');
    connecting = true;
    automaticConnectionAllowed = true;
    try {
      await disconnect(automatic: true);
      device = target;
      final generation = _generation;
      message = '正在连接灯具，请在系统配对弹窗中输入屏幕上的六位配对码';
      notifyListeners();
      await target.connect(timeout: const Duration(seconds: 25), mtu: null);
      _connection = target.connectionState.listen((value) {
        if (value == BluetoothConnectionState.disconnected) {
          ready = false;
          _rx = null;
          _generation++;
          _decoder.clear();
          if (_pending != null && !_pending!.isCompleted) {
            _pending!.completeError(StateError('蓝牙已断开，命令结果未知'));
          }
          message = '连接已断开，正在等待自动重连';
          notifyListeners();
        }
      });
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await target.createBond(timeout: 60);
      }
      final services = await target.discoverServices();
      final service = services.firstWhere((s) => s.uuid == Guid(serviceUuid));
      _rx = service.characteristics.firstWhere((c) => c.uuid == Guid(rxUuid));
      final tx = service.characteristics.firstWhere(
        (c) => c.uuid == Guid(txUuid),
      );
      _values = tx.onValueReceived.listen(
        (bytes) {
          if (generation == _generation) _receive(bytes);
        },
        onError: (Object error) {
          message = '状态接收失败，请重新连接';
          notifyListeners();
        },
      );
      await tx.setNotifyValue(true);
      if (generation != _generation) throw StateError('连接已失效');
      ready = true;
      await command('get');
      try {
        lastWifiStatus = await command('wifi.status');
      } catch (_) {
        // 查询失败不视为连接失败，保持旧值为空即可。
        lastWifiStatus = null;
      }
      if (generation != _generation || !ready) throw StateError('连接已失效');
      message = '已安全连接 · ${state['sn'] ?? AppBrand.name}';
    } catch (_) {
      await disconnect(automatic: true);
      rethrow;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  void _receive(List<int> bytes) {
    try {
      for (final frame in _decoder.add(bytes)) {
        final result = frame['result'];
        if (frame['event'] == 'state' && result is Map<String, dynamic>) {
          if (ready &&
              result['revision'] != state['revision'] &&
              !_eventRefreshScheduled) {
            _eventRefreshScheduled = true;
            _scheduleStateRefresh(_generation);
          }
          continue;
        }
        if (frame['id'] == _id && _pending != null && !_pending!.isCompleted) {
          if (frame['ok'] == true &&
              (pendingOp == 'get' || pendingOp == 'set') &&
              result is Map<String, dynamic> &&
              result['sn'] is String &&
              result['bri'] is int &&
              result['cct'] is int) {
            state = result;
            receivedAt = DateTime.now();
          }
          _pending!.complete(frame);
        }
      }
      notifyListeners();
    } catch (_) {
      _decoder.clear();
      message = '设备数据损坏，请重新连接';
      unawaited(disconnect(automatic: true));
    }
  }

  /// 事件提示 revision 变化后补拉完整状态。忙碌时保留"需要刷新"标志并
  /// 推迟重试，在控制请求完成后追赶，避免状态停留在旧快照；有界重试，
  /// 超出后由后续事件重新触发。
  void _scheduleStateRefresh(int generation, {int attempt = 0}) {
    Future<void>.delayed(
      attempt == 0
          ? const Duration(milliseconds: 120)
          : const Duration(milliseconds: 250),
      () async {
        if (generation != _generation) return;
        if (!ready) {
          _eventRefreshScheduled = false;
          return;
        }
        if (busy) {
          if (attempt < 40) {
            _scheduleStateRefresh(generation, attempt: attempt + 1);
          } else {
            _eventRefreshScheduled = false;
          }
          return;
        }
        _eventRefreshScheduled = false;
        try {
          await command('get');
        } catch (error) {
          message = '状态刷新失败：$error';
          notifyListeners();
        }
      },
    );
  }

  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (!ready || _rx == null) throw const CommandFailure('notSent', '请先连接设备');
    if (busy) throw const CommandFailure('notSent', '上一条指令处理中，请稍候');
    busy = true;
    pendingOp = op;
    final completer = Completer<Map<String, dynamic>>();
    _pending = completer;
    _id = _id >= 2147483647 ? 1 : _id + 1;
    // Install the error handler before the first asynchronous write/disconnect.
    final response = completer.future.timeout(const Duration(seconds: 15));
    unawaited(response.catchError((Object _) => <String, dynamic>{}));
    notifyListeners();
    try {
      final result = await exchangeCommand(
        ready: true,
        busy: false,
        write: () async {
          for (final fragment in encodeRequest(
            _id,
            op,
            args,
            mtu: device!.mtuNow,
          )) {
            await _rx!.write(fragment, withoutResponse: false);
          }
        },
        waitResponse: () => response,
      );
      // Firmware clears its one-command gate after indication acknowledgement.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return result;
    } on CommandFailure catch (error) {
      // 不宣告指令未执行，也不自动重放；引导用户重连后读取实际状态。
      if (error.status == 'unknown') await disconnect(automatic: true);
      rethrow;
    } finally {
      _pending = null;
      busy = false;
      pendingOp = null;
      notifyListeners();
    }
  }

  Future<void> disconnect({bool automatic = false}) async {
    if (!automatic) automaticConnectionAllowed = false;
    _generation++;
    _eventRefreshScheduled = false;
    ready = false;
    _rx = null;
    await _values?.cancel();
    await _connection?.cancel();
    _values = null;
    _connection = null;
    if (_pending != null && !_pending!.isCompleted) {
      _pending!.completeError(StateError('蓝牙已断开，命令结果未知'));
    }
    final old = device;
    device = null;
    _decoder.clear();
    state = {};
    receivedAt = null;
    lastWifiStatus = null;
    pendingOp = null;
    message = '连接灯具后可调节';
    await old?.disconnect();
    notifyListeners();
  }
}
