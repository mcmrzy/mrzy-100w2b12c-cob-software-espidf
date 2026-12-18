import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';

/// 扫描到的 Wi-Fi 条目。系统不向应用暴露任何网络的密码，
/// 因此这里只有名称与信号——密码始终由用户输入。
class WifiEntry {
  const WifiEntry({
    required this.ssid,
    required this.rssi,
    required this.secure,
  });
  final String ssid;
  final int rssi;
  final bool secure;

  String get signalWord => rssi >= -60 ? '强' : (rssi >= -75 ? '中' : '弱');
}

bool get isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
bool get isIos => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// 系统返回的 SSID 常带引号或为占位符，统一清洗。
String stripSsid(String? raw) {
  if (raw == null) return '';
  var value = raw.trim();
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    value = value.substring(1, value.length - 1);
  }
  if (value.toLowerCase() == '<unknown ssid>') return '';
  return value;
}

/// 读取手机当前连接 Wi-Fi 的 SSID。
/// Android 8.1+ 需要定位授权；iOS 受系统能力限制可能返回 null。
/// 任何失败都安静地返回 null，由界面回退到手动输入。
Future<String?> currentWifiSsid() async {
  if (kIsWeb) return null;
  try {
    if (isAndroid) {
      final status = await Permission.locationWhenInUse.status;
      if (!status.isGranted) return null;
    }
    final ssid = stripSsid(await NetworkInfo().getWifiName());
    return ssid.isEmpty ? null : ssid;
  } catch (_) {
    return null;
  }
}

/// 扫描附近 Wi-Fi（仅 Android；iOS 公开 API 不提供附近网络列表）。
/// 返回按信号从强到弱、按 SSID 去重后的列表；失败抛出可读错误。
Future<List<WifiEntry>> scanWifiNetworks() async {
  if (!isAndroid) {
    throw StateError('此系统不提供附近 Wi-Fi 列表，请手动输入名称');
  }
  final status = await Permission.locationWhenInUse.request();
  if (!status.isGranted) {
    throw StateError('需要定位权限才能扫描 Wi-Fi；也可以直接手动输入名称');
  }
  final scanner = WiFiScan.instance;
  if (await scanner.canStartScan() != CanStartScan.yes) {
    throw StateError('当前无法发起扫描（系统限流或权限不足），请稍后重试');
  }
  await scanner.startScan();
  // 系统扫描有节流，给结果留一点到达时间。
  await Future<void>.delayed(const Duration(milliseconds: 900));
  if (await scanner.canGetScannedResults() != CanGetScannedResults.yes) {
    throw StateError('无法读取扫描结果（权限不足），请检查定位授权');
  }
  final accessPoints = await scanner.getScannedResults();
  final bySsid = <String, WifiEntry>{};
  for (final ap in accessPoints) {
    final ssid = ap.ssid.trim();
    if (ssid.isEmpty) continue;
    final entry = WifiEntry(
      ssid: ssid,
      rssi: ap.level,
      secure: ap.capabilities.contains('WPA') ||
          ap.capabilities.contains('WEP') ||
          ap.capabilities.contains('RSN'),
    );
    final existing = bySsid[ssid];
    if (existing == null || entry.rssi > existing.rssi) {
      bySsid[ssid] = entry;
    }
  }
  final list = bySsid.values.toList()
    ..sort((a, b) => b.rssi.compareTo(a.rssi));
  return list;
}
