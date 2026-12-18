import 'package:flutter/material.dart';

import '../ble_controller.dart';
import '../dispatch.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import '../ui_theme.dart';
import 'single_control.dart';

/// 灯组控制：统一色温/统一亮度（逐灯串行派发、逐灯结果），逐灯调整进入单灯页。
/// "按原比例整体调节"为下一阶段，不进首发（设计稿 §3.5）。
class GroupControlPage extends StatefulWidget {
  const GroupControlPage({
    super.key,
    required this.ble,
    required this.store,
    required this.groupId,
  });
  final BleController ble;
  final AppStore store;
  final String groupId;

  @override
  State<GroupControlPage> createState() => _GroupControlPageState();
}

class _GroupControlPageState extends State<GroupControlPage> {
  double? draftBri;
  double? draftCct;
  bool dispatching = false;
  String? dispatchingName;
  final Map<String, DispatchOutcome> results = {};

  BleController get ble => widget.ble;
  AppStore get store => widget.store;

  LampGroup get group => store.groups.firstWhere(
    (item) => item.id == widget.groupId,
    orElse: () => const LampGroup(id: '', name: '灯组'),
  );

  List<KnownDevice> get members => store.devices
      .where((device) => device.groupId == widget.groupId)
      .toList();

  int get reachableCount {
    final connectedId = ble.connectedRemoteId;
    return members.where((device) => device.remoteId == connectedId).length;
  }

  String summaryFor(KnownDevice device) {
    final connectedId = ble.connectedRemoteId;
    final isLive = device.remoteId == connectedId && ble.ready;
    final bri = isLive ? (ble.state['bri'] as num?)?.toInt() : device.lastBri;
    final cct = isLive ? (ble.state['cct'] as num?)?.toInt() : device.lastCct;
    if (bri == null && cct == null) return '—';
    final on = isLive ? (bri ?? 0) > 0 : (device.lastOn ?? false);
    final label = on ? '开 · $bri% · $cct K' : '关';
    return isLive ? label : '上次 $label';
  }

  Future<void> applyUnified({
    required bool applyBri,
    required bool applyCct,
  }) async {
    if (dispatching) return;
    final bri = draftBri?.round();
    final cct = draftCct?.round() ?? _commonCct();
    if (applyBri && bri == null) {
      setState(() => draftBri = 40);
      return;
    }
    setState(() => dispatching = true);
    try {
      results.clear();
      for (final member in members) {
        if (!mounted) break;
        setState(() => dispatchingName = member.name);
        final outcome = await dispatchPatch(
          ble: ble,
          store: store,
          remoteId: member.remoteId,
          patch: {
            if (applyBri) 'bri': bri ?? 40,
            if (applyCct) 'cct': cct ?? 4000,
          },
        );
        if (mounted) setState(() => results[member.remoteId] = outcome);
      }
    } finally {
      if (mounted) {
        setState(() {
          dispatching = false;
          dispatchingName = null;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    ble.addListener(_refresh);
    store.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ble.removeListener(_refresh);
    store.removeListener(_refresh);
    super.dispose();
  }

  int? _commonCct() {
    final connectedId = ble.connectedRemoteId;
    final ccts = members
        .map(
          (device) => device.remoteId == connectedId
              ? (ble.state['cct'] as num?)?.toInt()
              : device.lastCct,
        )
        .whereType<int>()
        .toSet();
    return ccts.length == 1 ? ccts.first : null;
  }

  @override
  Widget build(BuildContext context) {
    final members = this.members;
    final failed = results.values
        .where((outcome) => outcome.status != 'applied')
        .length;
    return Theme(
      data: cobluxTheme(Theme.of(context).brightness),
      child: Builder(
        builder: (context) {
          final cx = cobluxOf(context);
          return Scaffold(
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(group.name, style: const TextStyle(fontSize: 16)),
                  Text(
                    '$reachableCount/${members.length} 盏可控',
                    style: TextStyle(
                      fontSize: 12,
                      color: cx.textSub,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  StudioHero(title: group.name, subtitle: '一起调整，保留每盏灯的个性'),
                  const SizedBox(height: 12),
                  if (reachableCount < members.length)
                    StatusBanner(
                      text: '仅当前连接的灯具可即时应用',
                      icon: Icons.info_outline,
                      color: cx.warnText,
                      background: cx.warnBg,
                      sub: '统一操作将逐盏连接并应用，耗时随灯数增加',
                    ),
                  const SizedBox(height: 4),
                  if (dispatching) ...[
                    Card(
                      elevation: 0,
                      color: cx.card,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: cx.cardBorder),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: ProgressRow(
                          text: '正在应用：${dispatchingName ?? ''}',
                          color: cx.textSub,
                        ),
                      ),
                    ),
                  ],
                  if (results.isNotEmpty) ...[
                    StatusBanner(
                      text: failed == 0
                          ? '全部 ${results.length} 盏已应用'
                          : '${results.length - failed}/${results.length} 已应用，$failed 盏未确认',
                      icon: failed == 0
                          ? Icons.check_circle
                          : Icons.warning_amber,
                      color: failed == 0 ? cx.accent : cx.warnText,
                      background: failed == 0 ? cx.infoBg : cx.warnBg,
                      sub: failed == 0 ? null : '详见下方逐灯状态',
                    ),
                    const SizedBox(height: 4),
                  ],
                  cctCard(cx),
                  const SizedBox(height: 12),
                  briCard(cx),
                  const SizedBox(height: 12),
                  memberList(cx),
                  const SizedBox(height: 8),
                  const Text(
                    '不承诺多灯严格同步；分发时延与失败结果逐灯可见。',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget cctCard(CobLuxColors cx) => Card(
    elevation: 0,
    color: cx.card,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: cx.cardBorder),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '统一色温',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                '${draftCct?.round() ?? _commonCct() ?? '—'}',
                style: numStyle(context, 28),
              ),
              Text(' K', style: numStyle(context, 16, color: cx.textSub)),
            ],
          ),
          const SizedBox(height: 4),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 8,
              trackShape: _GroupTrackShape(warm: cx.warm, cool: cx.accent),
              tickMarkShape: SliderTickMarkShape.noTickMark,
              thumbColor: cx.textMain,
              activeTrackColor: cx.accent,
              inactiveTrackColor: cx.accent,
            ),
            child: Slider(
              value: (draftCct ?? 4000).clamp(2700, 6500),
              min: 2700,
              max: 6500,
              divisions: 38,
              label: '${(draftCct ?? 4000).round()}',
              onChanged: dispatching
                  ? null
                  : (value) => setState(() => draftCct = value),
              onChangeEnd: dispatching
                  ? null
                  : (_) => applyUnified(applyBri: false, applyCct: true),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '暖 · 2700 K',
                style: TextStyle(color: cx.textSub, fontSize: 12),
              ),
              Text(
                '冷 · 6500 K',
                style: TextStyle(color: cx.textSub, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (name, value) in const [
                ('暖光', 2700),
                ('中性', 4000),
                ('冷光', 6500),
              ])
                OutlinedButton(
                  style: workbenchButton(
                    context,
                  ).copyWith(visualDensity: VisualDensity.compact),
                  onPressed: dispatching
                      ? null
                      : () {
                          setState(() => draftCct = value.toDouble());
                          applyUnified(applyBri: false, applyCct: true);
                        },
                  child: Text('$name $value K'),
                ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget briCard(CobLuxColors cx) => Card(
    elevation: 0,
    color: cx.card,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: cx.cardBorder),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '统一亮度',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              Text('${draftBri?.round() ?? 40}', style: numStyle(context, 28)),
              Text(' %', style: numStyle(context, 16, color: cx.textSub)),
            ],
          ),
          const SizedBox(height: 4),
          Slider(
            value: (draftBri ?? 40).clamp(0, 100),
            min: 0,
            max: 100,
            divisions: 100,
            label: '${(draftBri ?? 40).round()}',
            onChanged: dispatching
                ? null
                : (value) => setState(() => draftBri = value),
            onChangeEnd: dispatching
                ? null
                : (value) => applyUnified(applyBri: true, applyCct: false),
          ),
          Text(
            '松手后应用亮度，保留各灯色温；亮度大于 0 会打开输出。',
            style: TextStyle(color: cx.textSub, fontSize: 12),
          ),
        ],
      ),
    ),
  );

  Widget memberList(CobLuxColors cx) {
    final connectedId = ble.connectedRemoteId;
    return Card(
      elevation: 0,
      color: cx.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Column(
          children: [
            for (final member in members)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: RoleLampIcon(
                  role: member.role.isEmpty ? '主光' : member.role,
                  size: 36,
                ),
                title: Text(member.name),
                subtitle: Text(
                  '${member.role.isEmpty ? '' : '${member.role} · '}'
                  '${summaryFor(member)}'
                  '${results[member.remoteId] == null ? '' : ' · ${results[member.remoteId]!.statusText}'}',
                ),
                trailing: member.remoteId == connectedId
                    ? Text(
                        '附近可控',
                        style: TextStyle(color: cx.accent, fontSize: 12),
                      )
                    : Text(
                        '离线',
                        style: TextStyle(color: cx.textSub, fontSize: 12),
                      ),
                onTap: dispatching
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => SingleControlPage(
                            ble: ble,
                            store: store,
                            remoteId: member.remoteId,
                          ),
                        ),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 灯组页的暖→冷渐变轨道（颜色由页面构造时传入）。
class _GroupTrackShape extends RoundedRectSliderTrackShape {
  const _GroupTrackShape({required this.warm, required this.cool});

  final Color warm;
  final Color cool;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    if (sliderTheme.trackHeight == null || sliderTheme.trackHeight! <= 0) {
      return;
    }
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final warmColor = isEnabled ? warm : warm.withValues(alpha: 0.35);
    final coolColor = isEnabled ? cool : cool.withValues(alpha: 0.35);
    final gradientPaint = Paint()
      ..shader = LinearGradient(
        colors: [warmColor, coolColor],
      ).createShader(rect);
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)),
      gradientPaint,
    );
    final transparentTrack = sliderTheme.copyWith(
      activeTrackColor: Colors.transparent,
      inactiveTrackColor: Colors.transparent,
      disabledActiveTrackColor: Colors.transparent,
      disabledInactiveTrackColor: Colors.transparent,
      secondaryActiveTrackColor: Colors.transparent,
      disabledSecondaryActiveTrackColor: Colors.transparent,
    );
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: transparentTrack,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
  }
}
