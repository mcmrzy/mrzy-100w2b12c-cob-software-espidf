import 'dart:convert';

/// 设备屏幕配对二维码解析（内容约定见 docs/ble-protocol.md）。
///
/// 配对窗口开放期：`coblux://pair?sn=<设备SN>&p=<六位PIN>`；
/// 窗口结束后降级为 `coblux://pair?sn=<设备SN>`（屏幕旁显示 `------`）。
/// 扫码只用于识别目标灯具与判断配对窗口状态；六位配对码仍需在系统配对弹窗中输入。
class PairInfo {
  const PairInfo({required this.sn, this.pin});
  final String sn;
  final String? pin;

  bool get windowOpen => pin != null;
}

PairInfo? parsePairUri(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      uri.scheme.toLowerCase() != 'coblux' ||
      uri.host.toLowerCase() != 'pair') {
    return null;
  }
  final sn = (uri.queryParameters['sn'] ?? '').trim();
  // 协议对字符串字段按 UTF-8 字节计长（48 字节）。
  if (sn.isEmpty || utf8.encode(sn).length > 48) return null;
  final pinRaw = uri.queryParameters['p']?.trim();
  final pin = pinRaw != null && RegExp(r'^\d{6}$').hasMatch(pinRaw)
      ? pinRaw
      : null;
  return PairInfo(sn: sn, pin: pin);
}
