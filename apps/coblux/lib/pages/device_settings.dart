import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../ble_controller.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import '../ui_theme.dart';
import '../weather.dart';
import '../wifi_networks.dart';
import 'voice_control.dart';

/// 设备设置：名称/角色/灯组、Wi-Fi、提示音、SN/版本、时间与天气扩展、诊断
/// （设计稿 §3.6：设备级设置从单灯"更多"进入）。
class DeviceSettingsPage extends StatefulWidget {
  const DeviceSettingsPage({
    super.key,
    required this.ble,
    required this.store,
    required this.remoteId,
    this.citySearch = searchCities,
    this.weatherLookup = cityWeather,
  });
  final BleController ble;
  final AppStore store;
  final String remoteId;
  final Future<List<Map<String, dynamic>>> Function(String) citySearch;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)
  weatherLookup;

  @override
  State<DeviceSettingsPage> createState() => _DeviceSettingsPageState();
}

class _DeviceSettingsPageState extends State<DeviceSettingsPage> {
  final ssid = TextEditingController();
  final password = TextEditingController();
  bool wifiFormOpen = false;
  bool passwordVisible = false;
  String? wifiStage;
  bool working = false;
  String? error;
  String? info;
  String? currentSsid;
  bool scanLoading = false;
  List<WifiEntry> scanResults = [];

  BleController get ble => widget.ble;
  AppStore get store => widget.store;
  bool get live => ble.ready && ble.connectedRemoteId == widget.remoteId;

  KnownDevice? get device => store.deviceByRemoteId(widget.remoteId);

  Map<String, dynamic> get deviceState => live ? ble.state : const {};
  String val(String key, [String suffix = '']) {
    final cached = switch (key) {
      'sn' => device?.sn,
      'firmware' => device?.firmwareVersion,
      'model' => device?.modelId,
      'hw_revision' => device?.hardwareRevision,
      _ => null,
    };
    final value = deviceState[key] ?? cached;
    return value == null || value == '' ? '尚未读取' : '$value$suffix';
  }

  Future<void> run(Future<void> Function() task) async {
    if (!mounted || working || ble.busy || ble.connecting) return;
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

  Future<Map<String, dynamic>> sendDeviceCommand(
    String op, [
    Map<String, dynamic> args = const {},
  ]) {
    if (!mounted || !live) throw StateError('目标灯具连接已改变，请重新连接后操作');
    return ble.command(op, args);
  }

  Future<void> provision() async {
    final name = ssid.text.trim();
    final secret = password.text;
    if (utf8.encode(name).isEmpty || utf8.encode(name).length > 32) {
      throw StateError('SSID 需为 1–32 字节');
    }
    if (secret.isNotEmpty &&
        (utf8.encode(secret).length < 8 || utf8.encode(secret).length > 63)) {
      throw StateError('Wi-Fi 密码需为 8–63 字节，开放网络请留空');
    }
    setState(() => wifiStage = '正在提交配网请求…');
    final accepted = await sendDeviceCommand('wifi', {
      'ssid': name,
      'password': secret,
    });
    if (!mounted || !live) return;
    password.clear();
    setState(() => wifiStage = '正在连接 Wi-Fi，请稍候…');
    for (var i = 0; i < 35; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted || !live) return;
      final result = await sendDeviceCommand('wifi.status');
      if (!mounted || !live) return;
      if (result['operation'] != accepted['operation']) {
        throw StateError('配网操作已改变，请重新读取状态');
      }
      if (result['pending'] == false) {
        if (result['operation_error'] == 0 &&
            result['state'] == 'connected' &&
            result['ssid'] == name &&
            result['credentials_saved'] == true) {
          if (!mounted) return;
          setState(() {
            wifiStage = null;
            wifiFormOpen = false;
          });
          info = '配网成功，灯具已连接 $name';
          return;
        }
        throw StateError(
          '配网失败，请检查密码和信号后重试\n'
          '设备返回 operation_error=${result['operation_error'] ?? result['error']}'
          ' state=${result['state']} credentials_saved=${result['credentials_saved']}',
        );
      }
    }
    throw StateError('结果待确认：配网等待超时，请稍后刷新设备 Wi-Fi 状态');
  }

  Future<void> syncTime() async {
    final now = DateTime.now();
    await sendDeviceCommand('time', {
      'utc': now.millisecondsSinceEpoch ~/ 1000,
      'offset_min': now.timeZoneOffset.inMinutes,
    });
    if (mounted && live) info = '已同步手机时间';
  }

  Future<void> syncWeather() async {
    if (city.text.trim().length < 2) throw StateError('请输入城市名称（至少两个字符）');
    final cities = await widget.citySearch(city.text);
    if (cities.isEmpty) throw StateError('未找到城市，请尝试拼音或英文名');
    if (!mounted || !live) return;
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('确认天气城市'),
        children: cities
            .map(
              (item) => SimpleDialogOption(
                onPressed: () => Navigator.pop(context, item),
                child: Text(
                  '${item['name']} · ${item['admin1'] ?? ''} · ${item['country'] ?? ''}',
                ),
              ),
            )
            .toList(),
      ),
    );
    if (selected == null || !mounted || !live) return;
    final weather = await widget.weatherLookup(selected);
    if (!mounted || !live) return;
    await syncTime();
    await sendDeviceCommand('weather', weather);
    if (mounted && live) {
      info = '${weather['city']} · ${weather['temperature']}°C · 已同步至灯具';
    }
  }

  final city = TextEditingController();

  String wifiStateText(Object? state) => switch (state) {
    'connected' => '已连接',
    'connecting' => '连接中',
    'disconnected' || 'offline' || null => '未连接',
    final other => '$other',
  };

  @override
  void initState() {
    super.initState();
    // 手机当前连接的 Wi-Fi 名可一键填入（密码系统不向应用提供）。
    if (!kIsWeb) {
      currentWifiSsid().then((value) {
        if (mounted && value != null) setState(() => currentSsid = value);
      });
    }
  }

  @override
  void dispose() {
    ssid.dispose();
    password.dispose();
    city.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([ble, store]),
    builder: (context, _) => buildPage(context),
  );

  Widget buildPage(BuildContext context) {
    final cx = cobluxOf(context);
    final device = this.device;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          device == null ? '设备设置' : '设备设置 · ${device.name}',
          style: const TextStyle(fontSize: 16),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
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
            if (!live)
              StatusBanner(
                text: '以下连接类设置需要先连接灯具',
                icon: Icons.bluetooth_disabled,
                color: cx.warnText,
                background: cx.warnBg,
              ),
            const SizedBox(height: 4),
            Panel(
              title: '名称与归属',
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('灯具名称'),
                  subtitle: Text(device?.name ?? '—'),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: () async {
                    final name = await askText(
                      context,
                      title: '重命名灯具',
                      label: '名称',
                      initial: device?.name,
                    );
                    if (name != null && name.isNotEmpty) {
                      store.renameDevice(widget.remoteId, name);
                    }
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('角色标签'),
                  subtitle: Text(
                    (device?.role.isEmpty ?? true) ? '未设置' : device!.role,
                  ),
                  trailing: const Icon(Icons.expand_more, size: 18),
                  onTap: () async {
                    final role = await showDialog<String>(
                      context: context,
                      builder: (context) => SimpleDialog(
                        title: const Text('选择角色'),
                        children: [
                          for (final item in defaultRoles)
                            SimpleDialogOption(
                              onPressed: () => Navigator.pop(context, item),
                              child: Text(item),
                            ),
                        ],
                      ),
                    );
                    if (role != null) {
                      store.setDeviceRole(widget.remoteId, role);
                    }
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('所属灯组'),
                  subtitle: Text(
                    store.groups
                            .where((group) => group.id == device?.groupId)
                            .map((group) => group.name)
                            .firstOrNull ??
                        '未分组',
                  ),
                  trailing: const Icon(Icons.expand_more, size: 18),
                  onTap: () async {
                    final selected = await showDialog<String>(
                      context: context,
                      builder: (context) => SimpleDialog(
                        title: const Text('归入灯组'),
                        children: [
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(context, ''),
                            child: const Text('不分组'),
                          ),
                          for (final group in store.groups)
                            SimpleDialogOption(
                              onPressed: () => Navigator.pop(context, group.id),
                              child: Text(group.name),
                            ),
                        ],
                      ),
                    );
                    if (selected != null) {
                      store.setDeviceGroup(widget.remoteId, selected);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            wifiCard(cx),
            ListTile(
              leading: const Icon(Icons.mic_none),
              title: const Text('小智语音调灯'),
              subtitle: const Text('绑定官方服务、开始对话'),
              trailing: const Icon(Icons.chevron_right),
              onTap: live
                  ? () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => VoiceControlPage(
                          ble: ble,
                          remoteId: widget.remoteId,
                        ),
                      ),
                    )
                  : null,
            ),
            const SizedBox(height: 12),
            Panel(
              title: '设备',
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('操作提示音'),
                  value: deviceState['sound'] == true,
                  onChanged: live && !working
                      ? (value) => run(
                          () => sendDeviceCommand('sound', {'enabled': value}),
                        )
                      : null,
                ),
                const Divider(height: 24),
                SelectableText(
                  'SN  ${val('sn')}',
                  style: const TextStyle(fontSize: 15),
                ),
                const SizedBox(height: 8),
                Text(
                  '固件版本  ${val('firmware')}',
                  style: const TextStyle(fontSize: 15),
                ),
                const SizedBox(height: 4),
              ],
            ),
            const SizedBox(height: 12),
            Panel(
              title: '时间与天气（扩展）',
              children: [
                Row(
                  children: [
                    Text(
                      '时间同步',
                      style: TextStyle(color: cx.textSub, fontSize: 14),
                    ),
                    const Spacer(),
                    Text(
                      deviceState['time_valid'] == true ? '已同步' : '未同步',
                      style: const TextStyle(fontSize: 14),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  style: workbenchButton(context),
                  onPressed: live && !working ? () => run(syncTime) : null,
                  child: const Text('同步手机时间'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: city,
                  decoration: const InputDecoration(
                    labelText: '天气城市',
                    hintText: '如 Shenzhen',
                  ),
                  enabled: !working && live,
                ),
                const SizedBox(height: 10),
                FilledButton.tonal(
                  style: workbenchButton(context),
                  onPressed: live && !working ? () => run(syncWeather) : null,
                  child: const Text('获取并同步天气'),
                ),
                const SizedBox(height: 6),
                Text(
                  '天气数据来自 Open-Meteo；App 关闭后不会自动更新。',
                  style: TextStyle(color: cx.textSub, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 12),
            diagnosticsCard(cx),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: workbenchButton(context),
                    onPressed: live && !working
                        ? () => run(ble.disconnect)
                        : null,
                    child: const Text('断开连接'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    style: workbenchButton(context).copyWith(
                      foregroundColor: WidgetStatePropertyAll(
                        cx.errorBannerText,
                      ),
                    ),
                    onPressed: () async {
                      final navigator = Navigator.of(context);
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('忘记该设备'),
                          content: const Text('从列表移除该灯具；系统蓝牙配对需在系统设置中忽略。'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: const Text('忘记'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true && mounted) {
                        store.forgetDevice(widget.remoteId);
                        navigator.pop();
                      }
                    },
                    child: const Text('忘记该设备'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget wifiCard(CobLuxColors cx) {
    final wifi = deviceState['wifi'];
    final ssidName = deviceState['ssid'];
    final current = wifi == null && ssidName == null
        ? '—'
        : '${wifiStateText(wifi)}${ssidName == null ? '' : ' · $ssidName'}';
    return Panel(
      title: 'Wi-Fi',
      children: [
        Row(
          children: [
            Text('当前网络', style: TextStyle(color: cx.textSub, fontSize: 14)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                current,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '仅表示灯具与路由器的连接；获得 IP 不代表互联网可用。仅支持 2.4 GHz。',
          style: TextStyle(color: cx.textSub, fontSize: 12),
        ),
        if (live && ble.lastWifiStatus?['pending'] == true) ...[
          const SizedBox(height: 6),
          Text(
            '上一次配网仍在进行中，结果待确认。',
            style: TextStyle(color: cx.warm, fontSize: 12),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            if (currentSsid != null)
              Expanded(
                child: OutlinedButton.icon(
                  style: workbenchButton(
                    context,
                  ).copyWith(visualDensity: VisualDensity.compact),
                  onPressed: live
                      ? () => setState(() => ssid.text = currentSsid!)
                      : null,
                  icon: const Icon(Icons.wifi, size: 18),
                  label: Text(
                    '使用当前网络 · $currentSsid',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            if (currentSsid != null && isAndroid) const SizedBox(width: 8),
            if (isAndroid)
              OutlinedButton.icon(
                style: workbenchButton(
                  context,
                ).copyWith(visualDensity: VisualDensity.compact),
                onPressed: live ? showScanSheet : null,
                icon: const Icon(Icons.wifi_find, size: 18),
                label: const Text('扫描'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: workbenchButton(context),
          onPressed: live
              ? () => setState(() => wifiFormOpen = !wifiFormOpen)
              : null,
          icon: Icon(wifiFormOpen ? Icons.expand_less : Icons.edit_outlined),
          label: Text(wifiFormOpen ? '收起表单' : '编辑 Wi-Fi'),
        ),
        if (wifiFormOpen) ...[
          const SizedBox(height: 14),
          TextField(
            controller: ssid,
            decoration: InputDecoration(
              labelText: 'Wi-Fi 名称',
              suffixIcon: isAndroid
                  ? IconButton(
                      tooltip: '扫描附近 Wi-Fi',
                      onPressed: showScanSheet,
                      icon: const Icon(Icons.wifi_find),
                    )
                  : null,
            ),
            enabled: !working,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: password,
            decoration: InputDecoration(
              labelText: 'Wi-Fi 密码（开放网络请留空）',
              suffixIcon: IconButton(
                tooltip: passwordVisible ? '隐藏密码' : '显示密码',
                onPressed: () =>
                    setState(() => passwordVisible = !passwordVisible),
                icon: Icon(
                  passwordVisible ? Icons.visibility_off : Icons.visibility,
                ),
              ),
            ),
            obscureText: !passwordVisible,
            autocorrect: false,
            enableSuggestions: false,
            enabled: !working,
          ),
          const SizedBox(height: 14),
          if (wifiStage != null) ...[
            ProgressRow(text: wifiStage!, color: cx.textSub),
            const SizedBox(height: 10),
          ],
          FilledButton.icon(
            style: workbenchButton(context),
            onPressed: live && !working ? () => run(provision) : null,
            icon: const Icon(Icons.wifi),
            label: const Text('连接 Wi-Fi'),
          ),
          const SizedBox(height: 8),
          Text(
            '系统不向应用提供已存 Wi-Fi 的密码，需输入一次；'
            '凭据只经蓝牙加密链路发送，不会进入日志。',
            style: TextStyle(color: cx.textSub, fontSize: 12),
          ),
        ],
      ],
    );
  }

  /// 扫描附近 Wi-Fi 并弹窗点选；结果填入 SSID，密码仍需手输。
  Future<void> showScanSheet() async {
    if (scanLoading) return;
    setState(() {
      scanLoading = true;
      error = null;
    });
    List<WifiEntry>? list;
    try {
      list = await scanWifiNetworks();
      if (mounted) setState(() => scanResults = list ?? const []);
    } catch (e) {
      if (mounted) setState(() => error = friendly(e.toString()));
    } finally {
      if (mounted) setState(() => scanLoading = false);
    }
    if (!mounted || list == null) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '选择 Wi-Fi（2.4 GHz）',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '重新扫描',
                    onPressed: () {
                      Navigator.pop(context);
                      showScanSheet();
                    },
                    icon: const Icon(Icons.refresh, size: 20),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final entry in scanResults)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        entry.secure ? Icons.wifi_lock : Icons.wifi,
                        size: 20,
                      ),
                      title: Text(entry.ssid, maxLines: 1),
                      subtitle: Text('信号 ${entry.signalWord}'),
                      onTap: () {
                        Navigator.pop(context);
                        setState(() => ssid.text = entry.ssid);
                      },
                    ),
                  if (scanResults.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('未扫描到网络；可稍后重扫或手动输入'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget diagnosticsCard(CobLuxColors cx) {
    final s = deviceState;
    return Panel(
      title: '诊断信息',
      children: [
        diagRow(cx, '保护上限', pct(s['limit'] as num?)),
        diagRow(cx, 'ADC 校准', s['adc_calibrated'] == true ? '已启用' : '未就绪'),
        diagRow(
          cx,
          '温度保护原因',
          (s['thermal_reason'] as num? ?? 0) == 0 ? '无' : '保护中',
        ),
        diagRow(cx, '状态更新时间', hhmmss(ble.receivedAt)),
      ],
    );
  }

  Widget diagRow(CobLuxColors cx, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Text(label, style: TextStyle(color: cx.textSub, fontSize: 14)),
        const Spacer(),
        Text(value, style: const TextStyle(fontSize: 14)),
      ],
    ),
  );
}
