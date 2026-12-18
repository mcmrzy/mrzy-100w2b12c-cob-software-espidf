import '../brand.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble_controller.dart';
import '../lamp_color.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import '../ui_theme.dart';
import '../dispatch.dart';
import 'device_settings.dart';
import 'fixture_slider_track.dart';
import 'rgb_control.dart';

/// 单灯控制：一个手势就能调光（设计稿 §3.4）。
/// 拍摄时可独立启用低干扰深色（决策点 4）。
class SingleControlPage extends StatefulWidget {
  const SingleControlPage({
    super.key,
    required this.ble,
    required this.store,
    required this.remoteId,
    this.initialError,
  });
  final BleController ble;
  final AppStore store;
  final String remoteId;
  final String? initialError;

  @override
  State<SingleControlPage> createState() => _SingleControlPageState();
}

class _SingleControlPageState extends State<SingleControlPage> {
  static final _dark = cobluxTheme(Brightness.dark);
  static final _dimmerTheme = _dark.copyWith(
    sliderTheme: _dark.sliderTheme.copyWith(
      trackHeight: 26,
      trackShape: const DimmerTrack(),
    ),
  );
  double? draftBri;
  double? draftCct;
  int? lastNonzeroBrightness;
  String? submitting;
  bool working = false;
  String? error;
  String? info;

  BleController get ble => widget.ble;
  AppStore get store => widget.store;
  bool get live => ble.ready && ble.connectedRemoteId == widget.remoteId;
  bool get outputReady => ble.state['outputReady'] != false;

  KnownDevice? get device => store.deviceByRemoteId(widget.remoteId);

  int get confirmedBri => (ble.state['bri'] as num?)?.toInt() ?? 0;
  int? get confirmedCct => (ble.state['cct'] as num?)?.toInt();
  LampHsl? get confirmedHsl =>
      live ? LampHsl.fromState(ble.state['hsl']) : null;
  bool get rgbActive => confirmedHsl != null && ble.state['mode'] == 'hsl';

  bool get thermal => live && (ble.state['thermal_reason'] as num? ?? 0) != 0;

  bool get editable => live && !working && !ble.busy && !ble.connecting;
  bool guardInput() {
    if (editable) return true;
    if (mounted) setState(() => error = live ? '上一条操作处理中，请稍候' : '请先连接灯具');
    return false;
  }

  @override
  void initState() {
    super.initState();
    error = widget.initialError;
    ble.addListener(_refresh);
    store.addListener(_refresh);
    rememberBrightness();
  }

  void rememberBrightness() {
    if (live && outputReady && confirmedBri > 0) {
      lastNonzeroBrightness = confirmedBri;
    }
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      rememberBrightness();
      if (!live) {
        lastNonzeroBrightness = null;
        draftBri = null;
        draftCct = null;
      }
    });
  }

  Future<void> reconnect() async {
    if (live || working || ble.busy || ble.connecting) return;
    await run(() async {
      await ble.connect(BluetoothDevice.fromId(widget.remoteId));
      if (!live) throw StateError('未能连接这盏灯，请重试');
      ble.safeRemember(store);
    });
  }

  @override
  void dispose() {
    ble.removeListener(_refresh);
    store.removeListener(_refresh);
    super.dispose();
  }

  Future<void> applyControl(Map<String, dynamic> patch) async {
    final result = await dispatchPatch(
      ble: ble,
      store: store,
      remoteId: widget.remoteId,
      patch: patch,
    );
    if (result.status != 'applied') throw StateError(result.detail);
  }

  Future<bool> run(Future<void> Function() task) async {
    if (working || ble.busy) {
      if (mounted) setState(() => error = '上一条操作处理中，请稍候');
      return false;
    }
    setState(() {
      working = true;
      error = null;
      info = null;
    });
    try {
      await task();
      return true;
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
      return false;
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<bool> submit(String op, Future<void> Function() task) async {
    if (!mounted || working || ble.busy) {
      if (mounted) setState(() => error = '上一条操作处理中，请稍候');
      return false;
    }
    setState(() => submitting = op);
    try {
      return await run(task);
    } finally {
      if (mounted) setState(() => submitting = null);
    }
  }

  Future<void> setBri(int value) async {
    if (!guardInput()) return;
    try {
      await submit('bri', () => applyControl({'bri': value.clamp(0, 100)}));
    } finally {
      draftBri = null;
    }
  }

  Future<void> setCct(int value) async {
    if (!guardInput()) return;
    try {
      await submit('cct', () => applyControl({'cct': value.clamp(2700, 6500)}));
    } finally {
      draftCct = null;
    }
  }

  Future<void> setHsl(LampHsl color) async {
    if (!guardInput()) return;
    await submit('hsl', () => applyControl({'hsl': color.toJson()}));
  }

  /// v1 用 bri=0 表达关灯；不断开蓝牙与电源（原指导意见 §4 语义保留）。
  Future<void> turnOff() async {
    if (!guardInput()) return;
    try {
      await submit('off', () => applyControl({'bri': 0}));
    } finally {
      draftBri = null;
    }
  }

  /// 先读取灯上参数。确认只在这次连接内有效，开灯不覆盖面板选定的颜色。
  Future<void> turnOn() async {
    if (!guardInput()) return;
    final generation = ble.connectionGeneration;
    late final Map<String, dynamic> current;
    final read = await submit('get', () async {
      current = await ble.command('get');
    });
    if (!mounted || !read || !live || generation != ble.connectionGeneration) {
      return;
    }
    final level = current['bri'];
    final resume = current['resumeBri'];
    final color = LampHsl.active(current);
    final cct = current['cct'];
    if (current.containsKey('outputReady') && current['outputReady'] != true) {
      setState(() => error = '灯具输出未就绪，请检查灯具后刷新状态。');
      return;
    }
    if (level is! int ||
        level < 0 ||
        level > 100 ||
        (current.containsKey('resumeBri') &&
            (resume is! int || resume < 1 || resume > 100)) ||
        (current['mode'] == 'hsl'
            ? color == null
            : (current.containsKey('mode') && current['mode'] != 'cct') ||
                  cct is! int ||
                  cct < 2700 ||
                  cct > 6500)) {
      setState(() => error = '灯具返回的参数异常，请刷新状态后再开灯。');
      return;
    }
    if (level > 0) {
      setState(() => info = '灯具已开启，已保留当前亮度 $level%。');
      return;
    }
    final savedBri = lastNonzeroBrightness ?? device?.lastBri ?? 0;
    final bri = resume is int
        ? resume
        : (savedBri > 0 && savedBri <= 100 ? savedBri : 30);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('开灯'),
        content: Text(
          color == null ? '将以亮度 $bri% 开灯，当前色温为 $cct K。' : '将以亮度 $bri% 开启当前彩光。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('开灯'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!live || generation != ble.connectionGeneration) {
      setState(() => error = '蓝牙连接已变化，请重新确认开灯。');
      return;
    }
    await submit(
      'on',
      () => applyControl({'bri': bri, if (resume is int) 'ifOff': true}),
    );
  }

  Future<void> inputBrightness() async {
    if (!guardInput()) return;
    final controller = TextEditingController(
      text: '${draftBri?.round() ?? confirmedBri}',
    );
    final value = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('输入亮度'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: '%'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, int.tryParse(controller.text.trim())),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (value == null || !mounted) return;
    await setBri(value);
  }

  Future<void> inputCct() async {
    if (!guardInput()) return;
    final controller = TextEditingController(
      text: '${draftCct?.round() ?? confirmedCct ?? 4000}',
    );
    final value = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('输入色温'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: 'K'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, int.tryParse(controller.text.trim())),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (value == null || !mounted) return;
    await setCct(value);
  }

  Future<void> saveAsScene() async {
    if (!guardInput()) return;
    final bri = confirmedBri;
    final cct = confirmedCct ?? 4000;
    final hsl = LampHsl.active(ble.state);
    final name = await askText(
      context,
      title: '保存为布光方案',
      label: '方案名称',
      initial: '现场 ${store.scenes.length + 1}',
    );
    if (name == null || !mounted) return;
    store.saveScene(
      Scene(
        id: 's${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        entries: [
          SceneEntry(
            remoteId: widget.remoteId,
            bri: bri.clamp(0, 100),
            cct: cct.clamp(2700, 6500),
            on: bri > 0,
            hsl: hsl,
          ),
        ],
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    setState(() => info = '已保存方案「$name」，可在布光页复用');
  }

  Future<void> applyPreset(LightPreset preset) async {
    try {
      final applied = await submit(
        'preset',
        // v1 的 set 同时接受 bri 与 cct，固件整体验证后一次应用。
        () => applyControl({'bri': preset.bri, 'cct': preset.cct}),
      );
      if (applied && mounted) setState(() => info = '已应用「${preset.name}」');
    } finally {
      draftBri = null;
      draftCct = null;
    }
  }

  Future<void> moreMenu() async {
    final cx = cobluxOf(context);
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.tune),
              title: const Text('设备设置'),
              onTap: () {
                Navigator.pop(context);
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => DeviceSettingsPage(
                      ble: ble,
                      store: store,
                      remoteId: widget.remoteId,
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: Icon(Icons.link_off, color: cx.errorBannerText),
              title: Text('断开连接', style: TextStyle(color: cx.errorBannerText)),
              onTap: () {
                Navigator.pop(context);
                run(ble.disconnect);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context),
      child: Builder(
        builder: (context) {
          final cx = cobluxOf(context);
          final device = this.device;
          final displayBri =
              draftBri?.round() ?? (live ? confirmedBri : device?.lastBri);
          final displayCct =
              draftCct?.round() ?? (live ? confirmedCct : device?.lastCct);
          final hsl = confirmedHsl;
          final colorMode = rgbActive;
          final outputOn = live && confirmedBri > 0;
          final powerButton = FilledButton.icon(
            onPressed: editable ? (outputOn ? turnOff : turnOn) : null,
            style: FilledButton.styleFrom(
              backgroundColor: outputOn ? cx.accent : const Color(0xFFFFCB65),
              foregroundColor: outputOn
                  ? Theme.of(context).colorScheme.onPrimary
                  : const Color(0xFF191A1B),
              minimumSize: const Size(110, 50),
            ),
            icon: const Icon(Icons.power_settings_new),
            label: Text(outputOn ? '关灯' : '开灯'),
          );
          return Scaffold(
            backgroundColor: cx.bg,
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device == null
                        ? AppBrand.lampName
                        : '${device.name}${device.role.isEmpty ? '' : ' · ${device.role}'}',
                    style: const TextStyle(fontSize: 16),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        live
                            ? Icons.bluetooth_connected
                            : Icons.bluetooth_disabled,
                        size: 13,
                        color: live ? cx.accent : cx.textSub,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          live ? '蓝牙已连接' : '这盏灯未连接',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: live ? cx.accent : cx.textSub,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: '更多',
                  onPressed: moreMenu,
                  icon: const Icon(Icons.more_vert),
                ),
              ],
            ),
            bottomNavigationBar: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: editable && outputReady ? saveAsScene : null,
                        icon: const Icon(Icons.bookmark_added_outlined),
                        label: const Text('保存方案'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: powerButton),
                  ],
                ),
              ),
            ),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  if (live && !outputReady && error == null) ...[
                    StatusBanner(
                      text: '灯具输出未就绪，当前显示的是目标参数。请检查灯具后刷新。',
                      icon: Icons.warning_amber_rounded,
                      color: cx.errorBannerText,
                      background: cx.errorBg,
                    ),
                    const SizedBox(height: 12),
                  ],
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
                  if (info != null) ...[
                    StatusBanner(
                      text: info!,
                      color: cx.accent,
                      background: cx.infoBg,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (!live) ...[
                    connectionCard(cx, device),
                    const SizedBox(height: 12),
                  ],
                  if (thermal) ...[
                    StatusBanner(
                      text: '温度保护中，输出已限制',
                      icon: Icons.thermostat,
                      color: cx.warnText,
                      background: cx.warnBg,
                      sub:
                          '目标输出 ${pct(ble.state['bri'] as num?)} · 当前输出设定 ${pct(ble.state['actual'] as num?)}',
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (hsl != null) ...[
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      style: ButtonStyle(
                        backgroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? cx.accent
                              : cx.card,
                        ),
                        foregroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.disabled)
                              ? cx.textSub
                              : states.contains(WidgetState.selected)
                              ? Theme.of(context).colorScheme.onPrimary
                              : cx.textMain,
                        ),
                        side: WidgetStatePropertyAll(
                          BorderSide(color: cx.cardBorder),
                        ),
                        shape: WidgetStatePropertyAll(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                      ),
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.device_thermostat_outlined),
                          label: Text('色温'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.palette_outlined),
                          label: Text('彩光 RGB'),
                        ),
                      ],
                      selected: {colorMode},
                      onSelectionChanged: editable
                          ? (value) {
                              if (value.single == colorMode) return;
                              if (value.single) {
                                setHsl(hsl);
                              } else {
                                setCct(displayCct ?? 4000);
                              }
                            }
                          : null,
                    ),
                    const SizedBox(height: 12),
                  ],
                  Theme(
                    data: _dimmerTheme,
                    child: Builder(
                      builder: (inner) =>
                          brightnessCard(cobluxOf(inner), displayBri),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (colorMode && hsl != null)
                    RgbControl(
                      confirmed: hsl,
                      enabled: editable,
                      onApply: setHsl,
                    )
                  else
                    cctCard(cx, displayCct),
                  const SizedBox(height: 12),

                  if (!colorMode) ...[
                    presetCard(cx),
                    const SizedBox(height: 8),
                  ],
                  ExpansionTile(
                    title: const Text('设备状态'),
                    children: [
                      Text(
                        live ? '关闭输出，不断开蓝牙与电源' : '连接后可控制输出',
                        style: TextStyle(color: cx.textSub, fontSize: 12),
                      ),
                      statusCard(cx),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget connectionCard(CobLuxColors cx, KnownDevice? device) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: cx.cardBorder),
      color: cx.infoBg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.bluetooth_disabled, color: cx.accent, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                ble.connecting ? '正在连接灯具…' : '重新连上这盏灯',
                style: TextStyle(
                  color: cx.textMain,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          device?.lastBri != null || device?.lastCct != null
              ? '下方是上次保存的参数。连接后即可继续调光。'
              : '暂无保存的参数。连接后即可查看和调光。',
          style: TextStyle(color: cx.textSub),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: working || ble.busy || ble.connecting ? null : reconnect,
          icon: const Icon(Icons.bluetooth_searching),
          label: const Text('重新连接'),
        ),
      ],
    ),
  );

  Widget brightnessCard(CobLuxColors cx, int? displayBri) {
    final editing =
        draftBri != null || submitting == 'bri' || submitting == 'off';
    return Card(
      elevation: 0,
      color: cx.card,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                controlIcon(cx, Icons.sunny),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '亮度',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (draftBri != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '已调整，松手后提交',
                            style: TextStyle(color: cx.accent, fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                ),
                controlValue(
                  cx,
                  displayBri?.clamp(0, 100).toString() ?? '—',
                  '%',
                  46,
                  inputBrightness,
                ),
              ],
            ),
            if (submitting == 'bri' ||
                submitting == 'off' ||
                submitting == 'on') ...[
              const SizedBox(height: 8),
              ProgressRow(text: '正在应用…', color: cx.textSub),
            ],
            Row(
              children: [
                IconButton(
                  tooltip: '降低 1%',
                  onPressed: editable && (displayBri ?? 0) > 0
                      ? () => setBri((displayBri ?? 0) - 1)
                      : null,
                  icon: const Icon(Icons.remove),
                ),
                Expanded(
                  child: Semantics(
                    label: '亮度',
                    child: Slider(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      value: (draftBri ?? (displayBri ?? 0).toDouble()).clamp(
                        0,
                        100,
                      ),
                      min: 0,
                      max: 100,
                      divisions: 100,
                      label:
                          '${(draftBri ?? (displayBri ?? 0).toDouble()).round()}',
                      onChanged: editable
                          ? (value) => setState(() => draftBri = value)
                          : null,
                      onChangeEnd: editable
                          ? (value) => setBri(value.round())
                          : null,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '提高 1%',
                  onPressed: editable && (displayBri ?? 0) < 100
                      ? () => setBri((displayBri ?? 0) + 1)
                      : null,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            if (editing)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  outputReady ? '设备当前生效：$confirmedBri%' : '目标亮度：$confirmedBri%',
                  style: TextStyle(color: cx.textSub, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget cctCard(CobLuxColors cx, int? displayCct) => Card(
    elevation: 0,
    color: cx.card,
    margin: EdgeInsets.zero,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(color: cx.cardBorder),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              controlIcon(cx, Icons.device_thermostat_outlined),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '色温',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              controlValue(
                cx,
                displayCct?.clamp(2700, 6500).toString() ?? '—',
                'K',
                34,
                inputCct,
              ),
            ],
          ),
          if (submitting == 'cct') ...[
            const SizedBox(height: 8),
            ProgressRow(text: '正在应用…', color: cx.textSub),
          ],
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 15,
              trackShape: const FixtureSliderTrack([
                Color(0xFFFFA24C),
                Color(0xFFFFDF9D),
                Color(0xFFDEEBF9),
                Color(0xFF86B9E8),
              ]),
              tickMarkShape: SliderTickMarkShape.noTickMark,
              thumbColor: cx.textMain,
              overlayColor: cx.textMain.withValues(alpha: 0.12),
              activeTrackColor: cx.accent,
              inactiveTrackColor: cx.accent,
            ),
            child: Semantics(
              label: '色温',
              child: Slider(
                value: (draftCct ?? (displayCct ?? 4000).toDouble()).clamp(
                  2700,
                  6500,
                ),
                min: 2700,
                max: 6500,
                divisions: 38,
                label:
                    '${(draftCct ?? (displayCct ?? 4000).toDouble()).round()}',
                onChanged: editable
                    ? (value) => setState(() => draftCct = value)
                    : null,
                onChangeEnd: editable ? (value) => setCct(value.round()) : null,
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '暖 · 2700 K',
                    style: TextStyle(color: cx.textSub, fontSize: 13),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    '冷 · 6500 K',
                    style: TextStyle(color: cx.textSub, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              cctPreset(cx, displayCct, '暖光', 2700),
              const SizedBox(width: 8),
              cctPreset(cx, displayCct, '中性', 4000),
              const SizedBox(width: 8),
              cctPreset(cx, displayCct, '冷光', 6500),
            ],
          ),
        ],
      ),
    ),
  );

  Widget cctPreset(CobLuxColors cx, int? selected, String label, int kelvin) {
    final current = selected == kelvin;
    return Expanded(
      child: Semantics(
        selected: current,
        child: OutlinedButton(
          onPressed: editable && !current ? () => setCct(kelvin) : null,
          style: workbenchButton(context).copyWith(
            backgroundColor: WidgetStatePropertyAll(
              current ? cx.infoBg : cx.card,
            ),
            minimumSize: const WidgetStatePropertyAll(Size(0, 52)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 3, vertical: 6),
            ),
            side: WidgetStatePropertyAll(
              BorderSide(color: current ? cx.accent : cx.cardBorder),
            ),
          ),
          child: Text(
            '$label\n$kelvin K',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: current
                  ? cx.accent
                  : (editable ? cx.textMain : cx.textSub),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget controlIcon(CobLuxColors cx, IconData icon) => Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(
      color: cx.infoBg,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(icon, color: cx.accent, size: 20),
  );

  Widget controlValue(
    CobLuxColors cx,
    String value,
    String unit,
    double size,
    VoidCallback onEdit,
  ) => Expanded(
    flex: 2,
    child: Align(
      alignment: AlignmentDirectional.centerEnd,
      child: InkWell(
        onTap: editable ? onEdit : null,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerEnd,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value, style: numStyle(context, size, color: cx.textMain)),
                Text(
                  unit,
                  style: numStyle(context, size / 2, color: cx.textSub),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget presetCard(CobLuxColors cx) {
    final presets = store.presets;
    return Card(
      elevation: 0,
      color: cx.card,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '常用参数',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in presets)
                  OutlinedButton(
                    style: workbenchButton(
                      context,
                    ).copyWith(visualDensity: VisualDensity.compact),
                    onPressed: editable && submitting == null
                        ? () => applyPreset(preset)
                        : null,
                    child: Text(
                      '${preset.name} ${preset.bri}% · ${preset.cct} K',
                    ),
                  ),
                OutlinedButton.icon(
                  style: workbenchButton(
                    context,
                  ).copyWith(visualDensity: VisualDensity.compact),
                  onPressed: editable && outputReady
                      ? () async {
                          final name = await askText(
                            context,
                            title: '保存当前为常用参数',
                            label: '名称',
                            initial: '参数 ${presets.length + 1}',
                          );
                          if (name == null || !mounted) return;
                          final ok = store.addPreset(
                            name,
                            confirmedBri,
                            confirmedCct ?? 4000,
                          );
                          if (!ok && mounted) {
                            setState(
                              () =>
                                  error = '常用参数已达上限（${AppStore.maxPresets} 个）',
                            );
                          }
                        }
                      : null,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('保存当前'),
                ),
              ],
            ),
            if (presets.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '保存常用的亮度与色温组合，一键应用。',
                  style: TextStyle(color: cx.textSub, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget statusCard(CobLuxColors cx) {
    if (!live) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Text('连接后可查看实时读数', style: TextStyle(color: cx.textSub)),
      );
    }
    final s = ble.state;
    final power = s['power_w'] as num?;
    final actual = s['actual'] as num?;
    final ledTemp = s['led_temp'] as num?;
    final mosTemp = s['mos_temp'] as num?;
    final allEmpty =
        power == null && actual == null && ledTemp == null && mosTemp == null;
    final stale =
        live &&
        ble.receivedAt != null &&
        DateTime.now().difference(ble.receivedAt!).inSeconds > 6;
    return Card(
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
              '设备读数',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 24,
              runSpacing: 12,
              children: [
                metric(cx, '实测功率', power == null ? '—' : '$power W'),
                Tooltip(
                  message: '经过保护限制后的设定值，不是传感器实测亮度',
                  child: metric(cx, '当前输出设定', pct(actual)),
                ),
                metric(cx, 'LED 温度', ledTemp == null ? '—' : '$ledTemp°C'),
                metric(cx, 'MOS 温度', mosTemp == null ? '—' : '$mosTemp°C'),
              ],
            ),
            if (allEmpty) ...[
              const SizedBox(height: 8),
              Text('暂无有效读数', style: TextStyle(color: cx.textSub, fontSize: 13)),
            ],
            if (stale) ...[
              const SizedBox(height: 6),
              Text(
                '上次读数 · ${hhmmss(ble.receivedAt)}',
                style: TextStyle(color: cx.warm, fontSize: 13),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: editable
                      ? () => submit('get', () => ble.command('get'))
                      : null,
                  icon: submitting == 'get'
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  label: const Text('刷新状态'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget metric(CobLuxColors cx, String label, String value) => SizedBox(
    width: 140,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: cx.textSub, fontSize: 13)),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: numStyle(context, 20, weight: FontWeight.w600),
        ),
      ],
    ),
  );
}
