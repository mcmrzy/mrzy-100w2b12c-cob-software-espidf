import '../brand.dart';
import '../studio_surfaces.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble_controller.dart';
import '../local_store.dart';
import '../protocol.dart';
import '../ui_kit.dart';
import '../qr_page.dart' if (dart.library.js_interop) '../qr_page_stub.dart';
import 'single_control.dart';
import '../ui_theme.dart';

/// 添加向导：扫码或发现附近灯 → 实体配对确认 → 命名并指定角色 → 立即调光
/// （设计稿 §3.2）。Wi-Fi 与账号归属是后续可选步骤，不阻塞首次控制。
class AddWizardPage extends StatefulWidget {
  const AddWizardPage({
    super.key,
    required this.ble,
    required this.store,
    required this.qrSupported,
  });
  final BleController ble;
  final AppStore store;
  final bool qrSupported;

  @override
  State<AddWizardPage> createState() => _AddWizardPageState();
}

class _AddWizardPageState extends State<AddWizardPage> {
  String step = 'pick'; // pick | scanning | naming
  StreamSubscription<List<ScanResult>>? scans;
  Timer? scanTimeout;
  List<ScanResult> results = [];
  bool scanning = false;
  bool busy = false;
  String? pairingId;
  String? error;
  KnownDevice? paired;
  final nameController = TextEditingController();
  String role = '';
  String groupId = '';
  bool newGroup = false;

  BleController get ble => widget.ble;
  AppStore get store => widget.store;

  @override
  void dispose() {
    scanTimeout?.cancel();
    scans?.cancel();
    nameController.dispose();
    unawaited(stopScan());
    super.dispose();
  }

  Future<void> stopScan() async {
    scanTimeout?.cancel();
    scanTimeout = null;
    final wasScanning = scanning;
    scanning = false;
    if (wasScanning) await FlutterBluePlus.stopScan();
  }

  void guard(FutureOr<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await Future<void>.sync(task);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> startScan() async {
    if (!await FlutterBluePlus.isSupported) throw StateError('此设备不支持蓝牙');
    await stopScan();
    await scans?.cancel();
    if (!mounted) return;
    scans = FlutterBluePlus.onScanResults.listen(
      (list) {
        if (mounted && scanning) {
          setState(
            () => results = [...list]..sort((a, b) => b.rssi.compareTo(a.rssi)),
          );
        }
      },
      onError: (Object e) {
        if (mounted && scanning) {
          setState(() {
            scanning = false;
            error = '扫描失败：$e';
          });
        }
      },
    );
    setState(() {
      results = [];
      scanning = true;
      step = 'scanning';
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [Guid(serviceUuid)],
        timeout: const Duration(seconds: 8),
        androidUsesFineLocation: false,
      );
    } catch (_) {
      if (mounted) setState(() => scanning = false);
      rethrow;
    }
    if (!mounted) return;
    scanTimeout = Timer(const Duration(seconds: 8), () {
      unawaited(stopScan());
      if (mounted) setState(() {});
    });
    if (mounted) setState(() {});
  }

  Future<void> qrFlow() async {
    final scanned = await openQrScanner(context);
    if (!mounted || scanned == null) return;
    if (!scanned.windowOpen) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('配对窗口未开启'),
          content: Text(
            '灯具 ${scanned.sn} 的配对窗口已关闭。\n'
            '请长按灯具按键 5 秒重新打开配对窗口，然后重新扫码。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('扫码识别成功'),
        content: Text(
          '目标灯具 SN：${scanned.sn}\n配对窗口：开放中\n\n'
          '继续后请在系统配对弹窗中输入灯具屏幕上的六位配对码。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await connectViaQr(scanned.sn);
  }

  Future<void> connectViaQr(String sn) async {
    await startScan();
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    List<ScanResult> sorted = const [];
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
      if (results.isNotEmpty) {
        sorted = List.of(results)..sort((a, b) => b.rssi.compareTo(a.rssi));
        break;
      }
    }
    await stopScan();
    if (sorted.isEmpty) {
      throw StateError('未找到灯具，请确认配对窗口已开启且灯具在附近');
    }
    var chosen = sorted.first;
    if (sorted.length > 1) {
      if (!mounted) return;
      final picked = await showDialog<ScanResult>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('选择目标灯具'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '找到 ${sorted.length} 台灯具，请选择 SN 为 $sn 的目标',
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final result in sorted)
                      ListTile(
                        leading: const Icon(Icons.lightbulb_outline),
                        title: Text(
                          result.advertisementData.advName.isEmpty
                              ? AppBrand.lampName
                              : result.advertisementData.advName,
                        ),
                        subtitle: Text('信号 ${signalWord(result.rssi)}'),
                        onTap: () => Navigator.pop(context, result),
                      ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, null),
              child: const Text('取消'),
            ),
          ],
        ),
      );
      if (picked == null || !mounted) return;
      chosen = picked;
    }
    await connectTo(chosen, expectedSn: sn);
  }

  Future<void> connectTo(ScanResult result, {String? expectedSn}) async {
    await stopScan();
    if (!mounted) return;
    final id = result.device.remoteId.str;
    setState(() => pairingId = id);
    try {
      await ble.connect(result.device);
      if (!mounted) return;
      if (ble.connectedRemoteId != id) {
        throw StateError('灯具未完成配对，请重新连接');
      }
      final actual = '${ble.state['sn'] ?? ''}';
      if (expectedSn != null && actual != expectedSn) {
        await ble.disconnect(automatic: true);
        throw StateError('连接到的灯具 SN 不符，请重新选择目标灯具');
      }
      ble.safeRemember(store);
      setState(() {
        paired = store.deviceByRemoteId(id);
        nameController.text = paired?.name ?? AppBrand.lampName;
        step = 'naming';
      });
    } finally {
      if (mounted) setState(() => pairingId = null);
    }
  }

  Future<void> finish() async {
    final device = paired;
    if (device == null) return;
    final name = nameController.text.trim();
    if (name.isNotEmpty) store.renameDevice(device.remoteId, name);
    if (role.isNotEmpty) store.setDeviceRole(device.remoteId, role);
    if (newGroup) {
      final id = store.addGroup('灯组 ${store.groups.length + 1}');
      store.setDeviceGroup(device.remoteId, id);
    } else if (groupId.isNotEmpty) {
      store.setDeviceGroup(device.remoteId, groupId);
    }
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => SingleControlPage(
          ble: ble,
          store: store,
          remoteId: device.remoteId,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final currentStep = step == 'naming'
        ? 2
        : pairingId != null
        ? 1
        : 0;
    return Scaffold(
      appBar: AppBar(title: const Text('添加灯具')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Row(
              children: [
                for (final (index, label) in const ['发现', '配对', '命名'].indexed)
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            label:
                                '$label，${index == currentStep
                                    ? '当前步骤'
                                    : index < currentStep
                                    ? '已完成'
                                    : '未开始'}',
                            excludeSemantics: true,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: index <= currentStep
                                        ? cx.accent
                                        : cx.cardBorder,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '${index + 1} $label',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: index <= currentStep
                                        ? cx.accent
                                        : cx.textSub,
                                    fontWeight: index == currentStep
                                        ? FontWeight.w600
                                        : FontWeight.normal,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (index < 2) const SizedBox(width: 6),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (error != null) ...[
              StatusBanner(
                text: friendly(error!),
                icon: Icons.error_outline,
                color: cx.errorBannerText,
                background: cx.errorBg,
                detail: error,
              ),
              const SizedBox(height: 12),
            ],
            if (step == 'pick')
              pickStep(cx)
            else if (step == 'scanning')
              scanningStep(cx)
            else
              namingStep(cx),
          ],
        ),
      ),
    );
  }

  Widget pickStep(CobLuxColors cx) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const StudioPhoto(
        asset: AppBrand.fixture,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 28, 18, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.bluetooth_searching_rounded,
                color: studioGold,
                size: 30,
              ),
              SizedBox(height: 32),
              FractionallySizedBox(
                widthFactor: .60,
                child: Text(
                  '打开灯具，\n将手机靠近',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        style: workbenchButton(context),
        onPressed: busy ? null : () => guard(startScan),
        icon: const Icon(Icons.bluetooth_searching),
        label: const Text('扫描附近灯具'),
      ),
      if (widget.qrSupported) ...[
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: workbenchButton(context),
          onPressed: busy ? null : () => guard(qrFlow),
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('扫码添加'),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        '选中灯具后，按手机系统提示输入灯具显示的六位配对码。',
        style: TextStyle(color: cx.textSub, fontSize: 13, height: 1.6),
      ),
    ],
  );

  Widget scanningStep(CobLuxColors cx) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (pairingId != null)
        StatusBanner(
          text: '正在配对',
          sub: '请在手机系统弹窗输入灯具显示的六位码。',
          icon: Icons.bluetooth_connected,
          color: cx.accent,
          background: cx.infoBg,
        )
      else
        Row(
          children: [
            Expanded(
              child: Text(
                scanning ? '正在扫描…' : '找到 ${results.length} 盏灯',
                style: TextStyle(color: cx.textSub, fontSize: 14),
              ),
            ),
            OutlinedButton.icon(
              style: workbenchButton(context),
              onPressed: busy || scanning ? null : () => guard(startScan),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重新扫描'),
            ),
          ],
        ),
      if (scanning) ...[
        const SizedBox(height: 4),
        const LinearProgressIndicator(minHeight: 2),
      ],
      const SizedBox(height: 12),
      if (results.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: Text(
            scanning ? '让手机靠近已开机的灯具。' : '请确认灯具已开机、手机已开启蓝牙并允许附近设备权限，再试一次。',
            textAlign: TextAlign.center,
            style: TextStyle(color: cx.textSub, fontSize: 14),
          ),
        ),
      if (results.isNotEmpty)
        Card(
          elevation: 0,
          color: cx.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: cx.cardBorder),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              children: [
                for (final result in results)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.lightbulb_outline, color: cx.accent),
                    title: Text(
                      result.advertisementData.advName.isEmpty
                          ? AppBrand.lampName
                          : result.advertisementData.advName,
                    ),
                    subtitle: Text('信号 ${signalWord(result.rssi)}'),
                    trailing: pairingId == result.device.remoteId.str
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right),
                    onTap: busy ? null : () => guard(() => connectTo(result)),
                  ),
              ],
            ),
          ),
        ),
    ],
  );

  Widget namingStep(CobLuxColors cx) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Card(
        elevation: 0,
        color: cx.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cx.cardBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '命名并指定角色',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameController,
                maxLength: 20,
                decoration: const InputDecoration(labelText: '灯具名称'),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final item in defaultRoles)
                    ChoiceChip(
                      label: Text(item),
                      selected: role == item,
                      onSelected: (_) => setState(() => role = item),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 4),
      Card(
        elevation: 0,
        color: cx.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cx.cardBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '归入灯组（可选）',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('不分组'),
                    selected: !newGroup && groupId.isEmpty,
                    onSelected: (_) => setState(() {
                      groupId = '';
                      newGroup = false;
                    }),
                  ),
                  for (final group in store.groups)
                    ChoiceChip(
                      label: Text(group.name),
                      selected: !newGroup && groupId == group.id,
                      onSelected: (_) => setState(() {
                        groupId = group.id;
                        newGroup = false;
                      }),
                    ),
                  ChoiceChip(
                    label: const Text('＋ 新建灯组'),
                    selected: newGroup,
                    onSelected: (_) => setState(() {
                      newGroup = true;
                      groupId = '';
                    }),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        style: workbenchButton(context),
        onPressed: finish,
        icon: const Icon(Icons.check),
        label: const Text('完成，立即调光'),
      ),
    ],
  );
}
