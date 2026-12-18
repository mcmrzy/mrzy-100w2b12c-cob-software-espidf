import 'package:flutter/material.dart' show BuildContext;

import 'pair_link.dart';

/// Web/桌面端扫码占位：这些平台不显示扫码入口，此文件仅为条件导入兜底。
/// 返回类型必须与 qr_page.dart 的同名函数一致。
Future<PairInfo?> openQrScanner(BuildContext context) async {
  assert(false, '扫码入口仅应在支持相机的平台打开');
  return null;
}
