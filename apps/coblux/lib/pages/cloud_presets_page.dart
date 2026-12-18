import 'dart:math';
import 'package:flutter/material.dart';
import '../cloud/cloud_page.dart';
import '../cloud/product_cloud.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import 'workspace_page.dart';

class CloudPresetsPage extends StatefulWidget {
  const CloudPresetsPage({super.key, this.store});
  final AppStore? store;
  @override
  State<CloudPresetsPage> createState() => _CloudPresetsPageState();
}

class _CloudPresetsPageState extends CloudPageState<CloudPresetsPage> {
  List<Map<String, dynamic>> presets = [];
  List<Map<String, dynamic>> devices = [];
  final Map<String, String> commands = {};
  final Map<String, Map<String, dynamic>> results = {};
  @override
  void resetCloudData() {
    presets = [];
    devices = [];
    commands.clear();
    results.clear();
  }

  @override
  Future<void> refreshOnConnect() async {
    final saved = cloud.pending['commands'];
    if (saved is Map) {
      commands.addAll(saved.map((key, value) => MapEntry('$key', '$value')));
    }
    if (cloud.workspaceId != null) await load();
    if (commands.isNotEmpty && mounted) await query();
  }

  String get base => '/workspaces/${ProductCloud.id(cloud.workspaceId!)}';
  Future<void> load() async {
    if (cloud.workspaceId == null) throw ArgumentError('请先选择云工作室');
    presets = rows(await cloud.request('GET', '$base/presets'), 'presets');
    devices = rows(await cloud.request('GET', '/devices'), 'devices');
  }

  String newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
  Future<void> upload(Scene scene) async {
    if (cloud.workspaceId == null) throw ArgumentError('请先选择云工作室');
    if (scene.entries.any((entry) => entry.hsl != null)) {
      throw ArgumentError('含彩光的方案请在本机应用，云方案目前只支持色温灯光');
    }
    final entries = <Map<String, dynamic>>[];
    for (final e in scene.entries) {
      final device = widget.store!.deviceByRemoteId(e.remoteId);
      if (device == null || device.deviceId.isEmpty) {
        throw ArgumentError(
          '请先读取 ${device?.name ?? '方案灯具'} 的产品身份；不能用 SN 代替设备 ID',
        );
      }
      entries.add({
        'device_id': device.deviceId,
        'bri': e.bri,
        'cct': e.cct,
        'on': e.on,
      });
    }
    final existing = presets
        .where((p) => '${p['id'] ?? p['preset_id']}' == scene.id)
        .firstOrNull;
    if (!await confirm(
          '上传布光方案',
          '${scene.name} · ${entries.length} 盏灯。云端会校验工作室权限，版本冲突时保留两侧数据。',
        ) ||
        !mounted) {
      return;
    }
    await cloud.request(
      'PUT',
      '$base/presets/${ProductCloud.id(scene.id)}',
      body: {
        'revision': existing?['revision'] ?? 0,
        'name': scene.name,
        'entries': entries,
        'note': '',
      },
    );
    await load();
    message = '方案已上传';
  }

  Future<void> download(Map<String, dynamic> preset) async {
    final store = widget.store;
    if (store == null) throw ArgumentError('请从“我的”进入云方案以下载到本机');
    final entries = <SceneEntry>[];
    for (final e in rows(preset['entries'])) {
      final known = store.devices
          .where((d) => d.deviceId == '${e['device_id']}')
          .firstOrNull;
      if (known == null) throw ArgumentError('云方案灯具尚未在本机添加，请先连接并读取产品身份');
      entries.add(
        SceneEntry(
          remoteId: known.remoteId,
          bri: (e['bri'] as num).toInt(),
          cct: (e['cct'] as num).toInt(),
          on: e['on'] == true,
        ),
      );
    }
    if (!await confirm('另存到本机', '将以新方案保存，保留现有本机方案。') || !mounted) return;
    store.saveScene(
      Scene(
        id: 'cloud-${newId()}',
        name: '${preset['name']}',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        entries: entries,
      ),
    );
    message = '已另存到本机';
  }

  Future<void> apply(Map<String, dynamic> preset) async {
    final entries = rows(preset['entries']);
    if (!await confirm(
          '应用云布光方案',
          entries
              .map(
                (e) =>
                    '${e['device_id']}：${e['on'] == true ? '${e['bri']}%' : '关闭'} · ${e['cct']} K',
              )
              .join('\n'),
        ) ||
        !mounted) {
      return;
    }
    for (final e in entries) {
      if (!mounted) break;
      final id = '${e['device_id']}';
      if (commands.containsKey(id) &&
          !['applied', 'failed', 'expired'].contains(results[id]?['status'])) {
        continue;
      }
      var sent = false;
      try {
        final snapshot = await cloud.request(
          'GET',
          '/devices/${ProductCloud.id(id)}',
        );
        if (!mounted) break;
        final state = snapshot['state'] as Map? ?? {};
        final command = newId();
        commands[id] = command;
        // Persist before sending, so a lost response remains queryable after restart.
        await cloud.rememberPending('commands', Map.of(commands));
        if (!mounted) break;
        results[id] = {'status': 'unknown'};
        sent = true;
        final value = await cloud.request(
          'POST',
          '/devices/${ProductCloud.id(id)}/commands',
          body: {
            'command_id': command,
            'patch': {
              'bri': e['on'] == true ? e['bri'] : 0,
              if (e['on'] == true) 'cct': e['cct'],
            },
            'ttl_seconds': 30,
            'expected_revision': state['revision'],
            'expected_boot_id': snapshot['boot_id'],
          },
        );
        results[id] = (value as Map).cast<String, dynamic>();
      } on CloudException catch (error) {
        results[id] = {
          'status':
              sent &&
                  [
                    'NETWORK_UNKNOWN',
                    'INVALID_RESPONSE',
                    'CONTEXT_CHANGED',
                  ].contains(error.code)
              ? 'unknown'
              : 'failed',
          'detail': error.message,
        };
      }
    }
    message = '提交结果已记录；排队不代表灯具已应用，请查询逐灯结果';
  }

  Future<void> query() async {
    for (final item in commands.entries) {
      if (!mounted) return;
      try {
        results[item.key] =
            (await cloud.request(
                      'GET',
                      '/devices/${ProductCloud.id(item.key)}/commands/${ProductCloud.id(item.value)}',
                    )
                    as Map)
                .cast<String, dynamic>();
      } on CloudException catch (e) {
        results[item.key] = {'status': 'unknown', 'detail': e.message};
      }
    }
  }

  @override
  Widget build(BuildContext context) => frame('云布光方案', [
    const StudioHero(title: '好用的光，随时回来', subtitle: '显式同步 · 版本冲突保留原稿 · 云操作逐灯确认'),
    if (cloud.workspaceId == null)
      action('选择工作室', () async {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const WorkspacePage()),
        );
      }),
    action('刷新云方案', load, enabled: cloud.workspaceId != null),
    if (widget.store != null)
      for (final scene in widget.store!.scenes)
        action(
          '上传本机方案 · ${scene.name}',
          () => upload(scene),
          enabled: cloud.workspaceId != null,
        ),
    for (final preset in presets)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Panel(
          title: '${preset['name']}',
          children: [
            Text(
              '版本 ${preset['revision']} · ${rows(preset['entries']).length} 盏灯',
            ),
            action('读取完整方案', () async {
              final value = await cloud.request(
                'GET',
                '$base/presets/${ProductCloud.id('${preset['id'] ?? preset['preset_id']}')}',
              );
              preset.addAll((value as Map).cast<String, dynamic>());
            }),
            for (final e in rows(preset['entries']))
              Text(
                '${deviceName('${e['device_id']}')} · ${e['bri']}% · ${e['cct']} K · ${e['on'] == true ? '开' : '关'}',
              ),
            action(
              '另存方案到本机',
              () => download(preset),
              enabled: widget.store != null,
            ),
            action(
              '预览并应用到云灯具',
              () => apply(preset),
              enabled: rows(preset['entries']).isNotEmpty,
            ),
          ],
        ),
      ),
    if (commands.isNotEmpty) action('查询逐灯结果（不重新发送）', query),
    if (results.isNotEmpty) ...[
      for (final item in results.entries)
        ListTile(
          title: Text(deviceName(item.key)),
          subtitle: Text(
            '${{'queued': '等待设备领取', 'applied': '设备已确认应用', 'failed': '设备拒绝或发送失败', 'expired': '已过期', 'unknown': '结果待确认'}[item.value['status']] ?? item.value['status']}\n${item.value['detail'] ?? ''}',
          ),
        ),
    ],
  ]);
  String deviceName(String id) =>
      devices
          .where((d) => '${d['device_id'] ?? d['id']}' == id)
          .map((d) => '${d['name'] ?? d['sn'] ?? '灯具'}')
          .firstOrNull ??
      '方案灯具';
}
