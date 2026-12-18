/// A transport failure records whether the write was attempted, independently
/// of translated messages. Unknown requests must never be blindly replayed.
class CommandFailure implements Exception {
  const CommandFailure(this.status, this.detail);
  final String status;
  final String detail;
  @override
  String toString() => detail;
}

Future<Map<String, dynamic>> exchangeCommand({
  required bool ready,
  required bool busy,
  required Future<void> Function() write,
  required Future<Map<String, dynamic>> Function() waitResponse,
}) async {
  if (!ready) throw const CommandFailure('notSent', '请先连接设备');
  if (busy) throw const CommandFailure('notSent', '上一条指令处理中，请稍候');
  Map<String, dynamic> response;
  try {
    await write();
    response = await waitResponse();
  } catch (error) {
    throw CommandFailure('unknown', '操作结果待确认，请读取当前状态（$error）');
  }
  if (response['ok'] is! bool) {
    throw const CommandFailure('unknown', '灯具回执缺少有效结果，请读取当前状态');
  }
  if (response['ok'] == false) {
    if (response['error'] == 'ALREADY_ON') {
      throw const CommandFailure('failed', '灯具已开启，已保留当前亮度。请刷新状态。');
    }
    if (response['error'] == 'CALIBRATION_BUSY') {
      throw const CommandFailure('failed', '灯具正在校准，请在校准结束后重试。仍可关灯。');
    }
    throw CommandFailure('failed', '设备拒绝指令：${response['error'] ?? 'UNKNOWN'}');
  }
  return (response['result'] as Map?)?.cast<String, dynamic>() ?? {};
}
