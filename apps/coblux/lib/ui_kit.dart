import 'package:flutter/material.dart';
import 'brand.dart';

import 'ble_controller.dart';
import 'local_store.dart';
import 'ui_theme.dart';

/// RSSI 转通俗信号描述；原始 dBm 只出现在详情里（产品设计 §4）。
String signalWord(int rssi) => rssi >= -60 ? '强' : (rssi >= -75 ? '中' : '弱');

String pct(num? value) => value == null ? '—' : '$value%';

String hhmmss(DateTime? time) {
  if (time == null) return '—';
  String part(int value) => value.toString().padLeft(2, '0');
  return '${part(time.hour)}:${part(time.minute)}:${part(time.second)}';
}

String friendly(String message) => message.split('\n').first;

CobLuxColors cobluxOf(BuildContext context) =>
    Theme.of(context).extension<CobLuxColors>()!;

TextStyle numStyle(
  BuildContext context,
  double size, {
  Color? color,
  FontWeight weight = FontWeight.w700,
}) => TextStyle(
  fontSize: size,
  height: 1.15,
  fontWeight: weight,
  color: color ?? cobluxOf(context).textMain,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// 工作台卡片容器：两种主题共享布局与语义。
class Panel extends StatelessWidget {
  const Panel({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return Card(
      elevation: 0,
      color: cx.card,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: cx.textMain,
                letterSpacing: 0.2,
              ),
            ),
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// 横幅：图标/文字/颜色共同表达；detail 折叠为"技术详情"。
class StatusBanner extends StatelessWidget {
  const StatusBanner({
    super.key,
    required this.text,
    required this.color,
    required this.background,
    this.icon,
    this.sub,
    this.action,
    this.detail,
  });
  final String text;
  final Color color;
  final Color background;
  final IconData? icon;
  final String? sub;
  final Widget? action;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon ?? Icons.info_outline, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
            ),
            ?action,
          ],
        ),
        if (sub != null)
          Padding(
            padding: const EdgeInsets.only(left: 30, top: 4),
            child: Text(
              sub!,
              style: TextStyle(color: cx.textSub, fontSize: 14),
            ),
          ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: detail == null
          ? body
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                body,
                Material(
                  type: MaterialType.transparency,
                  child: Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: const EdgeInsets.only(left: 30),
                      childrenPadding: const EdgeInsets.only(
                        left: 30,
                        bottom: 8,
                      ),
                      dense: true,
                      title: Text(
                        '技术详情',
                        style: TextStyle(color: cx.textSub, fontSize: 13),
                      ),
                      iconColor: cx.textSub,
                      collapsedIconColor: cx.textSub,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SelectableText(
                            detail!,
                            style: TextStyle(
                              color: cx.textSub,
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class ProgressRow extends StatelessWidget {
  const ProgressRow({super.key, required this.text, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 10),
      Text(
        text,
        style: TextStyle(
          color: color ?? cobluxOf(context).textSub,
          fontSize: 14,
        ),
      ),
    ],
  );
}

ButtonStyle workbenchButton(BuildContext context) => OutlinedButton.styleFrom(
  minimumSize: const Size(64, 48),
  padding: const EdgeInsets.symmetric(horizontal: 16),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
);

/// 连接成功后的记忆与查询辅助。
extension BleRemember on BleController {
  void safeRemember(AppStore store) {
    final device = this.device;
    if (device == null || !ready) return;
    store.rememberDevice(
      remoteId: device.remoteId.str,
      advName: device.platformName,
      sn: '${state['sn'] ?? ''}',
      deviceId: state['device_id'] is String
          ? state['device_id'] as String
          : '',
      modelId: state['model_id'] is String
          ? state['model_id'] as String
          : state['model'] is String
          ? state['model'] as String
          : '',
      hardwareRevision: state['hw_revision'] is String
          ? state['hw_revision'] as String
          : '',
      firmwareVersion: state['firmware'] is String
          ? state['firmware'] as String
          : '',
    );
  }

  String? get connectedRemoteId => ready ? device?.remoteId.str : null;
}

class StudioBackdrop extends StatelessWidget {
  const StudioBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      Material(color: cobluxOf(context).bg, child: child);
}

class RoleLampIcon extends StatelessWidget {
  const RoleLampIcon({super.key, required this.role, this.size = 48});
  final String role;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = switch (role) {
      '主光' => dark ? const Color(0xFFFFCB65) : const Color(0xFFA16A13),
      '辅光' => dark ? const Color(0xFFFFC180) : const Color(0xFFB66A16),
      '背景光' => dark ? const Color(0xFFFFABBD) : const Color(0xFFC34379),
      _ => dark ? const Color(0xFFBAD2C6) : const Color(0xFF57635D),
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: dark ? 0.16 : 0.1),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(Icons.light_mode_rounded, color: color, size: size * 0.5),
    );
  }
}

class StudioHero extends StatelessWidget {
  const StudioHero({
    super.key,
    required this.title,
    required this.subtitle,
    this.child,
    this.illustration,
  });
  final String title;
  final String subtitle;
  final Widget? child;
  final String? illustration;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(colors: [cx.infoBg, cx.card]),
        border: Border.all(color: cx.cardBorder),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final copy = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: cx.textMain,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: TextStyle(fontSize: 14, height: 1.5, color: cx.textSub),
              ),
              if (child != null) ...[const SizedBox(height: 16), child!],
            ],
          );
          if (illustration == null) return copy;
          final art = BrandIllustration(asset: illustration!, height: 116);
          if (constraints.maxWidth >= 280 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18) {
            return Row(
              children: [
                Expanded(child: copy),
                const SizedBox(width: 8),
                SizedBox(
                  width: (constraints.maxWidth * 0.3).clamp(88.0, 128.0),
                  child: art,
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              copy,
              const SizedBox(height: 12),
              Center(child: art),
            ],
          );
        },
      ),
    );
  }
}

/// 通用文本输入对话框；取消返回 null。
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String? initial,
  int maxLength = 20,
}) => showDialog<String>(
  context: context,
  builder: (context) {
    final controller = TextEditingController(text: initial);
    return AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLength: maxLength,
        decoration: InputDecoration(labelText: label),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('保存'),
        ),
      ],
    );
  },
);
