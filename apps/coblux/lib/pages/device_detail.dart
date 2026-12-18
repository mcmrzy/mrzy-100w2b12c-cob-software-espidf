import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../ble_controller.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import 'device_settings.dart';
import 'product_services.dart';
import 'single_control.dart';
import 'ownership_page.dart';

class DeviceDetailPage extends StatefulWidget {
  const DeviceDetailPage({
    super.key,
    required this.ble,
    required this.store,
    required this.remoteId,
  });
  final BleController ble;
  final AppStore store;
  final String remoteId;
  @override
  State<DeviceDetailPage> createState() => _DeviceDetailPageState();
}

class _DeviceDetailPageState extends State<DeviceDetailPage> {
  bool connecting = false;
  String? error;
  bool get live =>
      widget.ble.ready && widget.ble.connectedRemoteId == widget.remoteId;
  Future<void> openControl() async {
    if (connecting || widget.ble.busy || widget.ble.connecting) return;
    setState(() {
      connecting = true;
      error = null;
    });
    try {
      if (!live) {
        await widget.ble.connect(BluetoothDevice.fromId(widget.remoteId));
      }
      if (!mounted || !live) return;
      widget.ble.safeRemember(widget.store);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SingleControlPage(
            ble: widget.ble,
            store: widget.store,
            remoteId: widget.remoteId,
          ),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => error = friendly(e.toString()));
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([widget.ble, widget.store]),
    builder: (context, _) {
      final device = widget.store.deviceByRemoteId(widget.remoteId);
      if (device == null) {
        return Scaffold(
          appBar: AppBar(title: const Text('设备详情')),
          body: const Center(child: Text('本机已移除这盏灯')),
        );
      }
      final cx = cobluxOf(context);
      String value(String key, String cached) =>
          live &&
              widget.ble.state[key] is String &&
              (widget.ble.state[key] as String).isNotEmpty
          ? widget.ble.state[key] as String
          : cached.isEmpty
          ? '尚未读取'
          : cached;
      final sn = value('sn', device.sn);
      return Scaffold(
        appBar: AppBar(title: const Text('设备详情')),
        body: StudioBackdrop(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              StudioHero(
                title: device.name,
                subtitle:
                    '${device.role.isEmpty ? '灯具' : device.role} · ${live ? '附近可控制' : '未连接'}',
                child: RoleLampIcon(role: device.role, size: 64),
              ),
              const SizedBox(height: 20),
              if (error != null) ...[
                StatusBanner(
                  text: error!,
                  color: cx.errorBannerText,
                  background: cx.errorBg,
                ),
                const SizedBox(height: 14),
              ],
              Panel(
                title: '设备身份',
                children: [
                  info('型号', device.displayModel),
                  info('SN · 设备序列号', sn),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: sn == '尚未读取'
                          ? null
                          : () async {
                              await Clipboard.setData(ClipboardData(text: sn));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('SN 已复制')),
                                );
                              }
                            },
                      icon: const Icon(Icons.copy_outlined, size: 18),
                      label: const Text('复制 SN'),
                    ),
                  ),
                  info('硬件版本', value('hw_revision', device.hardwareRevision)),
                  info(
                    live ? '当前固件' : '最近读取的固件',
                    value('firmware', device.firmwareVersion),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Panel(
                title: '管理与服务',
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tune),
                    title: const Text('名称、角色与设备设置'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => DeviceSettingsPage(
                          ble: widget.ble,
                          store: widget.store,
                          remoteId: widget.remoteId,
                        ),
                      ),
                    ),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.verified_user_outlined),
                    title: const Text('设备归属与换手机'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => OwnershipPage(
                          ble: widget.ble,
                          store: widget.store,
                          remoteId: widget.remoteId,
                        ),
                      ),
                    ),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.system_update_alt),
                    title: const Text('灯具固件与升级'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openProductService(
                      context,
                      ProductService.firmware,
                      widget.store,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                '附近配对与账号归属是独立资格。SN 用于识别，绑定需要设备身份和设备旁的实体确认。',
                style: TextStyle(color: cx.textSub, height: 1.7),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: FilledButton.icon(
              onPressed: connecting || widget.ble.busy || widget.ble.connecting
                  ? null
                  : openControl,
              icon: connecting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.tune),
              label: Text(
                connecting
                    ? '正在连接…'
                    : live
                    ? '开始调光'
                    : '连接并调光',
              ),
            ),
          ),
        ),
      );
    },
  );
  Widget info(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: cobluxOf(context).textSub, fontSize: 12),
        ),
        const SizedBox(height: 5),
        SelectableText(
          value,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );
}
