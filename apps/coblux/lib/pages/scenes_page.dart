import '../brand.dart';
import '../brand_experience.dart';
import 'add_wizard.dart';
import 'product_services.dart';
import 'package:flutter/material.dart';

import '../ble_controller.dart';
import '../dispatch.dart';
import '../lamp_color.dart';
import '../studio_surfaces.dart';
import '../local_store.dart';
import '../ui_kit.dart';

/// 布光：保存能重复使用的方案（设计稿 §3.6）。
/// 首发为本地方案；云同步与团队共享属阶段 C。
class ScenesPage extends StatelessWidget {
  const ScenesPage({
    super.key,
    required this.ble,
    required this.store,
    this.onAdd,
  });
  final BleController ble;
  final AppStore store;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return AnimatedBuilder(
      animation: Listenable.merge([ble, store]),
      builder: (context, _) => StudioBackdrop(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            if (store.scenes.isEmpty) ...[
              Text(
                BrandCopy(store.promptLanguage).text('布光方案', 'Lighting scenes'),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
            ] else ...[
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '布光方案',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: workbenchButton(context),
                    onPressed: store.devices.isEmpty
                        ? null
                        : () => _createFromCurrent(context),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('保存当前现场'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '每盏灯独立保存参数，应用时逐盏确认。',
                style: TextStyle(color: cx.textSub, fontSize: 13),
              ),
              const SizedBox(height: 16),
            ],
            if (store.scenes.isEmpty)
              BrandMessage(
                title: BrandCopy(
                  store.promptLanguage,
                ).text('把好光留住', 'Save a little brilliance'),
                body: BrandCopy(store.promptLanguage).text(
                  store.devices.isEmpty
                      ? '先添加一盏灯，再把喜欢的光存成方案。'
                      : '调出满意的光，就把当前现场存为方案。下次开拍，从灵感继续。',
                  store.devices.isEmpty
                      ? 'Add a light to save your first setup.'
                      : 'Found a light you love? Save this setup and pick up where your inspiration left off.',
                ),
                asset: AppBrand.setPhoto,
                primaryLabel: store.devices.isEmpty
                    ? BrandCopy(store.promptLanguage).add
                    : BrandCopy(
                        store.promptLanguage,
                      ).text('保存当前现场', 'Save this setup'),
                onPrimary: store.devices.isEmpty
                    ? () {
                        if (onAdd != null) {
                          onAdd!();
                        } else {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => AddWizardPage(
                                ble: ble,
                                store: store,
                                qrSupported: false,
                              ),
                            ),
                          );
                        }
                      }
                    : () => _createFromCurrent(context),
                secondaryLabel: BrandCopy(store.promptLanguage).help,
                onSecondary: () =>
                    openProductService(context, ProductService.help, store),
              )
            else
              for (final scene in store.scenes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: SceneCover(
                    scene: scene,
                    compact: scene != store.scenes.first,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SceneDetailPage(
                          ble: ble,
                          store: store,
                          sceneId: scene.id,
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  bool _canSaveCurrent(BuildContext context) {
    if (ble.connectedRemoteId == null || ble.state['outputReady'] != false) {
      return true;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('当前灯具输出未就绪，请刷新状态后再保存现场。')));
    return false;
  }

  Future<void> _createFromCurrent(BuildContext context) async {
    if (!_canSaveCurrent(context)) return;
    final name = await askText(
      context,
      title: '保存当前现场',
      label: '方案名称',
      initial: '现场 ${store.scenes.length + 1}',
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    if (!_canSaveCurrent(context)) return;
    final connectedId = ble.connectedRemoteId;
    final entries = <SceneEntry>[];
    for (final device in store.devices) {
      final isLive = device.remoteId == connectedId && ble.ready;
      final bri = isLive ? (ble.state['bri'] as num?)?.toInt() : device.lastBri;
      final cct = isLive ? (ble.state['cct'] as num?)?.toInt() : device.lastCct;
      final hsl = isLive ? LampHsl.active(ble.state) : device.lastHsl;
      if (bri == null || (cct == null && hsl == null)) continue;
      entries.add(
        SceneEntry(
          remoteId: device.remoteId,
          bri: bri,
          cct: cct ?? 4000,
          on: bri > 0,
          hsl: hsl,
        ),
      );
    }
    if (entries.isEmpty || !context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可记录的灯具参数；请先连接或使用过的灯具有快照')),
      );
      return;
    }
    store.saveScene(
      Scene(
        id: 's${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        entries: entries,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }
}

/// 方案详情：逐灯参数、备注、应用与逐灯结果（设计稿 §3.6）。
class SceneDetailPage extends StatefulWidget {
  const SceneDetailPage({
    super.key,
    required this.ble,
    required this.store,
    required this.sceneId,
  });
  final BleController ble;
  final AppStore store;
  final String sceneId;

  @override
  State<SceneDetailPage> createState() => _SceneDetailPageState();
}

class _SceneDetailPageState extends State<SceneDetailPage> {
  bool applying = false;
  bool querying = false;
  bool confirmingReplay = false;
  bool get operationLocked =>
      applying || confirmingReplay || ble.busy || ble.connecting;
  bool get hasUnknown =>
      lastOutcomes?.any((item) => item.status == 'unknown') ?? false;
  void mergeOutcomes(List<DispatchOutcome> outcomes) {
    final map = {
      for (final item in lastOutcomes ?? <DispatchOutcome>[])
        item.remoteId: item,
    };
    for (final item in outcomes) {
      map[item.remoteId] = item;
    }
    lastOutcomes = map.values.toList();
  }

  Future<void> queryUnknown({Set<String>? ids}) async {
    if (operationLocked || !mounted) return;
    final unknownIds =
        ids ??
        lastOutcomes
            ?.where((item) => item.status == 'unknown')
            .map((item) => item.remoteId)
            .toSet() ??
        <String>{};
    final targets =
        scene?.entries
            .where((entry) => unknownIds.contains(entry.remoteId))
            .toList() ??
        <SceneEntry>[];
    if (targets.isEmpty) return;
    setState(() {
      applying = true;
      querying = true;
    });
    final results = <DispatchOutcome>[];
    try {
      for (final entry in targets) {
        if (!mounted) break;
        setState(
          () => applyingName =
              store.deviceByRemoteId(entry.remoteId)?.name ?? '灯具',
        );
        results.add(
          await querySceneEntry(ble: ble, store: store, entry: entry),
        );
      }
      if (mounted) setState(() => mergeOutcomes(results));
    } finally {
      if (mounted) {
        setState(() {
          applying = false;
          querying = false;
          applyingName = null;
        });
      }
    }
    if (mounted && results.isNotEmpty) {
      await _showResultDialog(results, isQuery: true);
    }
  }

  String? applyingName;
  List<DispatchOutcome>? lastOutcomes;

  BleController get ble => widget.ble;
  AppStore get store => widget.store;

  Scene? get scene {
    for (final item in store.scenes) {
      if (item.id == widget.sceneId) return item;
    }
    return null;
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

  Future<void> apply({List<SceneEntry>? only}) async {
    final scene = this.scene;
    if (scene == null || operationLocked) return;
    if (only == null && hasUnknown) {
      setState(() => confirmingReplay = true);
      bool? confirmed;
      try {
        confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('有灯具结果尚未确认'),
            content: const Text('部分灯具可能已经执行了上次指令。建议先读取当前状态；重新应用会向全部灯具再次发送参数。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('重新应用'),
              ),
            ],
          ),
        );
      } finally {
        if (mounted) setState(() => confirmingReplay = false);
      }
      if (confirmed != true || !mounted || operationLocked) return;
    }
    final targets = only ?? scene.entries;
    if (targets.any(
      (entry) => store.deviceByRemoteId(entry.remoteId) == null,
    )) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('方案包含已移除灯具，请重新映射后应用')));
      return;
    }
    setState(() => applying = true);
    var outcomes = const <DispatchOutcome>[];
    try {
      final collected = <DispatchOutcome>[];
      for (final entry in targets) {
        if (!mounted) break;
        final device = store.deviceByRemoteId(entry.remoteId);
        setState(() => applyingName = device?.name ?? '灯具');
        collected.add(
          await dispatchPatch(
            ble: ble,
            store: store,
            remoteId: entry.remoteId,
            patch: entry.controlPatch,
          ),
        );
      }
      outcomes = collected;
    } finally {
      // 先结束"正在应用"再弹结果，避免加载动画持续占用帧。
      if (mounted) {
        setState(() {
          applying = false;
          applyingName = null;
        });
      }
    }
    if (outcomes.isEmpty || !mounted) return;
    setState(() {
      if (only == null) {
        lastOutcomes = outcomes;
      } else {
        mergeOutcomes(outcomes);
      }
    });
    await _showResultDialog(outcomes);
  }

  Future<void> _showResultDialog(
    List<DispatchOutcome> outcomes, {
    bool isQuery = false,
  }) async {
    final applied = outcomes.where((item) => item.status == 'applied').length;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          isQuery ? '当前状态读取' : '应用结果：$applied/${outcomes.length} 已应用',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final outcome in outcomes)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  '· ${store.deviceByRemoteId(outcome.remoteId)?.name ?? outcome.remoteId}:'
                  ' ${outcome.statusText}${outcome.status == 'applied' ? '' : '（${outcome.detail}）'}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            const SizedBox(height: 6),
            const Text('未知结果不自动重放；失败不回滚已正确的灯。', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          if (outcomes.any((item) => item.canRetry))
            TextButton(
              onPressed: () {
                Navigator.pop(context);
                final ids = outcomes
                    .where((item) => item.canRetry)
                    .map((item) => item.remoteId)
                    .toSet();
                apply(
                  only: scene?.entries
                      .where((entry) => ids.contains(entry.remoteId))
                      .toList(),
                );
              },
              child: const Text('仅重试未执行的项'),
            ),
          if (outcomes.any((item) => item.status == 'unknown'))
            TextButton(
              onPressed: operationLocked
                  ? null
                  : () {
                      Navigator.pop(context);
                      queryUnknown(
                        ids: outcomes
                            .where((item) => item.status == 'unknown')
                            .map((item) => item.remoteId)
                            .toSet(),
                      );
                    },
              child: const Text('读取当前状态'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final scene = this.scene;
    if (scene == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('方案')),
        body: const Center(child: Text('方案不存在或已删除')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(scene.name, style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: '重命名',
            onPressed: operationLocked
                ? null
                : () async {
                    final name = await askText(
                      context,
                      title: '重命名方案',
                      label: '名称',
                      initial: scene.name,
                    );
                    if (name != null && name.isNotEmpty) {
                      store.saveScene(scene.copyWith(name: name));
                    }
                  },
            icon: const Icon(Icons.edit_outlined, size: 20),
          ),
          IconButton(
            tooltip: '删除方案',
            onPressed: operationLocked
                ? null
                : () async {
                    final navigator = Navigator.of(context);
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('删除方案'),
                        content: Text('删除「${scene.name}」？'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true && mounted) {
                      store.removeScene(scene.id);
                      navigator.pop();
                    }
                  },
            icon: const Icon(Icons.delete_outline, size: 20),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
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
                      '逐灯参数',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    for (final entry in scene.entries)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: RoleLampIcon(
                          role:
                              store.deviceByRemoteId(entry.remoteId)?.role ??
                              '主光',
                          size: 36,
                        ),
                        title: Text(
                          store.deviceByRemoteId(entry.remoteId)?.name ??
                              '已忘记的设备',
                        ),
                        subtitle: Text(
                          '${entry.on ? '开 · ${entry.bri}%' : '关灯'} · '
                          '${entry.hsl == null ? '${entry.cct} K' : '彩光 · ${entry.hsl!.hue}° / ${entry.hsl!.saturation}% / ${entry.hsl!.lightness}%'}',
                        ),
                        trailing: entry.hsl == null
                            ? null
                            : Icon(
                                Icons.circle,
                                size: 16,
                                color: entry.hsl!.swatch,
                              ),
                      ),
                    if (scene.entries.isEmpty)
                      const Text('该方案还没有灯具条目', style: TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            if (applying) ...[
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
                    text: (querying ? '正在读取：' : '正在应用：') + (applyingName ?? ''),
                  ),
                ),
              ),
            ],
            FilledButton.icon(
              style: workbenchButton(context),
              onPressed: scene.entries.isEmpty || operationLocked
                  ? null
                  : () => apply(),
              icon: const Icon(Icons.play_arrow),
              label: const Text('应用方案（逐灯确认）'),
            ),
            if (lastOutcomes != null) ...[
              const SizedBox(height: 8),
              for (final outcome in lastOutcomes!)
                Text(
                  '${store.deviceByRemoteId(outcome.remoteId)?.name ?? outcome.remoteId} · ${outcome.statusText}',
                  style: TextStyle(color: cx.textSub, fontSize: 12),
                ),
              if (hasUnknown)
                TextButton.icon(
                  onPressed: operationLocked ? null : () => queryUnknown(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('读取当前状态'),
                ),
            ],
            if (scene.entries.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '涉及开灯或大幅改变亮度时注意现场；逐灯结果显示后可仅重试未执行的项。',
                style: TextStyle(color: cx.textSub, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            Panel(
              title: '备注',
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    scene.note.isEmpty ? '添加备注（场地、机位等）' : scene.note,
                    style: TextStyle(
                      color: scene.note.isEmpty ? cx.textSub : null,
                      fontSize: 14,
                    ),
                  ),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: operationLocked
                      ? null
                      : () async {
                          final note = await askText(
                            context,
                            title: '备注',
                            label: '内容',
                            initial: scene.note,
                            maxLength: 60,
                          );
                          if (note != null && mounted) {
                            store.saveScene(scene.copyWith(note: note));
                          }
                        },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
