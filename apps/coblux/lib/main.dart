import 'brand.dart';
import 'studio_surfaces.dart';
import 'brand_experience.dart';
import 'pages/product_services.dart';
import 'dart:async';

import 'package:flutter/foundation.dart'
    show
        LicenseEntryWithLineBreaks,
        LicenseRegistry,
        TargetPlatform,
        defaultTargetPlatform,
        kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_controller.dart';
import 'cloud/product_cloud.dart';
import 'lamp_color.dart';
import 'local_store.dart';
import 'pages/add_wizard.dart';
import 'pages/device_detail.dart';
import 'pages/group_control.dart';
import 'pages/mesh_control.dart';
import 'pages/mine_page.dart';
import 'pages/scenes_page.dart';
import 'pages/single_control.dart';
import 'ui_kit.dart';
import 'ui_theme.dart';

void main() => runApp(CobLuxApp(store: AppStore()..load()));

class CobLuxApp extends StatefulWidget {
  const CobLuxApp({super.key, this.controller, this.store, this.cloud});
  final BleController? controller;
  final AppStore? store;
  final ProductCloud? cloud;
  @override
  State<CobLuxApp> createState() => _CobLuxAppState();
}

class _CobLuxAppState extends State<CobLuxApp> {
  static bool _fontLicenseRegistered = false;
  late final ble = widget.controller ?? BleController();
  late final store = widget.store ?? (AppStore()..load());
  late final cloud = widget.cloud ?? ProductCloud();

  @override
  void initState() {
    super.initState();
    unawaited(cloud.restore());
    if (!_fontLicenseRegistered) {
      LicenseRegistry.addLicense(() async* {
        final license = await rootBundle.loadString('assets/fonts/OFL.txt');
        yield LicenseEntryWithLineBreaks(['Noto Sans SC'], license);
      });
      _fontLicenseRegistered = true;
    }
    store.addListener(_onStoreChanged);
    ble.addListener(_onStoreChanged);
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    store.removeListener(_onStoreChanged);
    ble.removeListener(_onStoreChanged);
    if (widget.cloud == null) cloud.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CloudScope(
    cloud: cloud,
    child: MaterialApp(
      title: AppBrand.name,
      debugShowCheckedModeBanner: false,
      theme: cobluxTheme(Brightness.light),
      darkTheme: cobluxTheme(Brightness.dark),
      themeMode: store.themeMode,
      home: WorkbenchShell(ble: ble, store: store),
      onUnknownRoute: (settings) => MaterialPageRoute<void>(
        settings: settings,
        builder: (_) => LostPage(store: store),
      ),
    ),
  );
}

/// 外壳：灯具 / 布光 / 我的 三个主入口（设计稿 §1）。
/// 连接管理与参数快照集中在此，页面只消费状态。
class WorkbenchShell extends StatefulWidget {
  const WorkbenchShell({super.key, required this.ble, required this.store});
  final BleController ble;
  final AppStore store;

  @override
  State<WorkbenchShell> createState() => _WorkbenchShellState();
}

class _WorkbenchShellState extends State<WorkbenchShell>
    with WidgetsBindingObserver {
  Timer? _reconnectTimer;
  StreamSubscription<BluetoothAdapterState>? _adapterSubscription;
  bool _foreground = true;
  bool _autoConnecting = false;
  int page = 0;
  bool working = false;
  String? error;
  String? info;

  /// 连接期间缓存的设备与参数；断开时写回 store 作为"上次"快照。
  String? _connectedRemoteId;
  int? _lastBri;
  int? _lastCct;
  bool? _lastOn;
  LampHsl? _lastHsl;
  bool _wasReady = false;

  BleController get ble => widget.ble;
  AppStore get store => widget.store;

  bool get qrSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    ble.addListener(_onBleChanged);
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb) {
      _adapterSubscription = ble.adapterStates.listen((state) {
        if (state == BluetoothAdapterState.on) _autoConnect();
      }, onError: (Object _) {});
    }
    _reconnectTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _autoConnect(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoConnect());
  }

  @override
  void dispose() {
    ble.removeListener(_onBleChanged);
    _reconnectTimer?.cancel();
    _adapterSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _autoConnect();
  }

  Future<void> _autoConnect() async {
    if (!mounted ||
        !_foreground ||
        kIsWeb ||
        !store.loaded ||
        !ble.automaticConnectionAllowed ||
        ble.ready ||
        ble.connecting ||
        ble.busy ||
        working ||
        _autoConnecting ||
        store.devices.isEmpty ||
        ble.adapterState != BluetoothAdapterState.on) {
      return;
    }
    final devices = store.devices.toList()
      ..sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    _autoConnecting = true;
    try {
      await ble.connect(BluetoothDevice.fromId(devices.first.remoteId));
      if (mounted) ble.safeRemember(store);
    } catch (_) {
      // A bound lamp can be powered off or out of range. Retry without a modal.
    } finally {
      _autoConnecting = false;
    }
  }

  void _onBleChanged() {
    if (!mounted) return;
    if (ble.ready && ble.device != null) {
      if (!_wasReady) error = null;
      final id = ble.device!.remoteId.str;
      if (_connectedRemoteId != id) {
        _lastBri = null;
        _lastCct = null;
        _lastOn = null;
        _lastHsl = null;
        _connectedRemoteId = id;
      }
      final bri = (ble.state['bri'] as num?)?.toInt();
      final cct = (ble.state['cct'] as num?)?.toInt();
      if (bri != null) {
        _lastBri = bri;
        _lastOn = bri > 0;
        _lastHsl = LampHsl.active(ble.state);
      }
      if (cct != null) _lastCct = cct;
    } else if (_wasReady && !ble.ready && _connectedRemoteId != null) {
      store.updateDeviceParams(
        _connectedRemoteId!,
        bri: _lastBri,
        cct: _lastCct,
        on: _lastOn,
        hsl: _lastHsl,
      );
      _connectedRemoteId = null;
    }
    _wasReady = ble.ready;
    setState(() {});
  }

  bool get controlReady =>
      ble.ready && ble.receivedAt != null && !working && !ble.busy;

  Future<void> runTask(Future<void> Function() task) async {
    if (working) return;
    setState(() {
      working = true;
      error = null;
      info = null;
    });
    try {
      await task();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  void showInfo(String message) {
    setState(() => info = message);
  }

  /// 进入单灯控制：未连接则先连接（记住设备即使离线也在列表里）。
  Future<void> openDeviceControl(KnownDevice device) async {
    if (working || ble.busy || ble.connecting) {
      showInfo('当前操作完成后再切换灯具');
      return;
    }
    final connectedRemoteId = ble.device?.remoteId.str;
    String? connectionError;
    if (!(ble.ready && connectedRemoteId == device.remoteId)) {
      await runTask(() async {
        await ble.connect(BluetoothDevice.fromId(device.remoteId));
        ble.safeRemember(store);
      });
      if (!ble.ready || ble.connectedRemoteId != device.remoteId) {
        connectionError = error ?? '未能连接这盏灯，请重试';
      }
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SingleControlPage(
          ble: ble,
          store: store,
          remoteId: device.remoteId,
          initialError: connectionError,
        ),
      ),
    );
  }

  Future<void> openGroupControl(String groupId) async {
    final group = store.groups.firstWhere(
      (item) => item.id == groupId,
      orElse: () => const LampGroup(id: '', name: '灯组'),
    );
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            GroupControlPage(ble: ble, store: store, groupId: group.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final body = SafeArea(
      child: Column(
        children: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: StatusBanner(
                text: friendly(error!),
                icon: Icons.error_outline,
                color: cx.errorBannerText,
                background: cx.errorBg,
                detail: error,
              ),
            ),
          if (info != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: StatusBanner(
                text: info!,
                color: cx.accent,
                background: cx.infoBg,
              ),
            ),
          if (working) ...[
            const SizedBox(height: 12),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          ],
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: [
                  WorkbenchPage(
                    ble: ble,
                    store: store,
                    onOpenDevice: openDeviceControl,
                    onOpenGroup: openGroupControl,
                    onAdd: () => openAddWizard(context),
                    onRenameStudio: () => renameStudioDialog(context),
                    working: working,
                  ),
                  ScenesPage(
                    ble: ble,
                    store: store,
                    onAdd: () => openAddWizard(context),
                  ),
                  MinePage(store: store),
                ][page],
              ),
            ),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 56,
            titleSpacing: 10,
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BrandDiscoveryButton(
                  store: store,
                  onExplore: () => setState(() => page = 1),
                ),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    AppBrand.wordmark,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2.2,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              Tooltip(
                message: ble.ready ? '蓝牙已连接' : '蓝牙未连接',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Icon(
                    ble.ready
                        ? Icons.bluetooth_connected
                        : Icons.bluetooth_disabled,
                    size: 20,
                    color: ble.ready ? cx.accent : cx.textSub,
                  ),
                ),
              ),
            ],
          ),
          body: wide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: page,
                      onDestinationSelected: (value) =>
                          setState(() => page = value),
                      labelType: NavigationRailLabelType.all,
                      destinations: const [
                        NavigationRailDestination(
                          icon: Icon(Icons.light_mode_outlined),
                          selectedIcon: Icon(Icons.light_mode_rounded),
                          label: Text('灯具'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.layers_outlined),
                          selectedIcon: Icon(Icons.layers_rounded),
                          label: Text('布光'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.person_outline),
                          selectedIcon: Icon(Icons.person),
                          label: Text('我的'),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: StudioBackdrop(child: body)),
                  ],
                )
              : StudioBackdrop(child: body),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: page,
                  onDestinationSelected: (value) =>
                      setState(() => page = value),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.light_mode_outlined),
                      selectedIcon: Icon(Icons.light_mode_rounded),
                      label: '灯具',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.layers_outlined),
                      selectedIcon: Icon(Icons.layers_rounded),
                      label: '布光',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.person_outline),
                      selectedIcon: Icon(Icons.person),
                      label: '我的',
                    ),
                  ],
                ),
        );
      },
    );
  }

  Future<void> openAddWizard(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AddWizardPage(ble: ble, store: store, qrSupported: qrSupported),
      ),
    );
  }

  Future<void> renameStudioDialog(BuildContext context) async {
    final controller = TextEditingController(text: store.studioName);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('工作室名称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 20,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (name != null) store.setStudioName(name);
  }
}

/// 灯具工作台：工作室头部、灯组卡与设备卡（设计稿 §3.1）。
class WorkbenchPage extends StatelessWidget {
  const WorkbenchPage({
    super.key,
    required this.ble,
    required this.store,
    required this.onOpenDevice,
    required this.onOpenGroup,
    required this.onAdd,
    required this.onRenameStudio,
    required this.working,
  });
  final BleController ble;
  final AppStore store;
  final void Function(KnownDevice device) onOpenDevice;
  final void Function(String groupId) onOpenGroup;
  final VoidCallback onAdd;
  final VoidCallback onRenameStudio;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final devices = store.devices;
    final connectedId = ble.ready ? ble.device?.remoteId.str : null;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 28),
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: onRenameStudio,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          store.studioName,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.edit_outlined, size: 15, color: cx.textSub),
                    ],
                  ),
                ),
              ),
            ),
            if (devices.isNotEmpty)
              FilledButton.icon(
                onPressed: working ? null : onAdd,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 15),
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加'),
              ),
          ],
        ),
        if (devices.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            '${devices.length} 盏灯',
            style: TextStyle(color: cx.textSub, fontSize: 13),
          ),
        ],
        const SizedBox(height: 18),
        if (devices.isEmpty)
          emptyState(context)
        else ...[
          for (final group in store.groups)
            if (devices.any((device) => device.groupId == group.id)) ...[
              groupCard(context, group, devices, connectedId),
              for (final device in devices.where(
                (device) => device.groupId == group.id,
              ))
                deviceCard(context, device, connectedId),
              const SizedBox(height: 8),
            ],
          if (devices.any((device) => device.groupId.isEmpty)) ...[
            if (store.groups.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Text(
                  '未分组',
                  style: TextStyle(color: cx.textSub, fontSize: 13),
                ),
              ),
            for (final device in devices.where(
              (device) => device.groupId.isEmpty,
            ))
              deviceCard(context, device, connectedId),
          ],
        ],
        if (!kIsWeb) ...[
          const SizedBox(height: 4),
          MeshShortcut(
            onTap: working
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const MeshControlPage(),
                    ),
                  ),
          ),
        ],
        if (store.scenes.isNotEmpty && devices.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Text(
            '最近布光',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          SceneCover(
            scene: store.scenes.first,
            preview: true,
            onTap: working
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SceneDetailPage(
                        ble: ble,
                        store: store,
                        sceneId: store.scenes.first.id,
                      ),
                    ),
                  ),
          ),
        ],
      ],
    );
  }

  Widget emptyState(BuildContext context) {
    final copy = BrandCopy(store.promptLanguage);
    return BrandMessage(
      title: copy.text('添加第一盏灯', 'Your first light awaits'),
      body: copy.text(
        '开启灯具，将手机靠近。扫描到灯具后，按系统提示输入六位配对码。',
        'Turn on the light and keep your phone nearby. Select the light and enter the six-digit pairing code when prompted.',
      ),
      asset: AppBrand.fixture,
      primaryLabel: copy.add,
      onPrimary: working ? null : onAdd,
      secondaryLabel: copy.help,
      onSecondary: () =>
          openProductService(context, ProductService.help, store),
    );
  }

  Widget groupCard(
    BuildContext context,
    LampGroup group,
    List<KnownDevice> devices,
    String? connectedId,
  ) {
    final cx = cobluxOf(context);
    final members = devices
        .where((device) => device.groupId == group.id)
        .toList(growable: false);
    final reachable = members
        .where((device) => device.remoteId == connectedId)
        .length;
    final summary = '$reachable/${members.length} 盏已连接';
    return Card(
      elevation: 0,
      color: cx.card,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => onOpenGroup(group.id),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            group.name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${members.length} 盏',
                          style: TextStyle(color: cx.textSub, fontSize: 12),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      summary,
                      style: TextStyle(color: cx.textSub, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: cx.textSub),
            ],
          ),
        ),
      ),
    );
  }

  Widget deviceCard(
    BuildContext context,
    KnownDevice device,
    String? connectedId,
  ) {
    final isLive = device.remoteId == connectedId && ble.ready;
    final bri = isLive ? (ble.state['bri'] as num?)?.toInt() : device.lastBri;
    final cct = isLive ? (ble.state['cct'] as num?)?.toInt() : device.lastCct;
    final hsl = isLive ? LampHsl.active(ble.state) : device.lastHsl;
    final colorLabel = hsl == null ? '${cct ?? '—'} K' : '彩光 · ${hsl.hue}°';
    final on = isLive ? (bri ?? 0) > 0 : (device.lastOn ?? false);
    final summary = bri == null && cct == null && hsl == null
        ? '尚未读取参数'
        : !isLive
        ? '上次 ${bri ?? '—'}% · $colorLabel'
        : on
        ? '${bri ?? '—'}% · $colorLabel'
        : '输出已关闭';
    return FixtureTile(
      device: device,
      live: isLive,
      on: on,
      summary: summary,
      ready: !isLive || ble.state['outputReady'] != false,
      brightness: bri,
      colorLabel: colorLabel,
      swatch: hsl?.swatch,
      onTap: working ? null : () => onOpenDevice(device),
      onDetails: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DeviceDetailPage(
            ble: ble,
            store: store,
            remoteId: device.remoteId,
          ),
        ),
      ),
    );
  }
}
