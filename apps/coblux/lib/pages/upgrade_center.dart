import 'package:flutter/material.dart';
import '../cloud/cloud_page.dart';
import '../cloud/product_cloud.dart';
import '../ui_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';

class UpgradeCenterPage extends StatefulWidget {
  const UpgradeCenterPage({super.key});
  @override
  State<UpgradeCenterPage> createState() => _UpgradeCenterPageState();
}

class _UpgradeCenterPageState extends CloudPageState<UpgradeCenterPage> {
  List<Map<String, dynamic>> devices = [];
  final Map<String, Map<String, dynamic>> releases = {};
  final Map<String, Map<String, dynamic>> jobs = {};
  final jobId = TextEditingController();
  int appBuildNumber = 0;
  @override
  void resetCloudData() {
    devices = [];
    releases.clear();
    jobs.clear();
  }

  @override
  Future<void> refreshOnConnect() => load();
  Future<void> load() async {
    appBuildNumber =
        int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
    if (!mounted) return;
    devices = rows(await cloud.request('GET', '/devices'), 'devices');
    final tasks = rows(await cloud.request('GET', '/ota-jobs'), 'jobs');
    for (final task in tasks) {
      jobs['${task['job_id'] ?? task['id']}'] = task;
    }
    for (final d in devices) {
      if (!mounted) return;
      final id = '${d['device_id'] ?? d['id']}';
      releases[id] =
          (await cloud.request(
                    'GET',
                    '/devices/${ProductCloud.id(id)}/firmware?app_build=$appBuildNumber',
                  )
                  as Map)
              .cast<String, dynamic>();
    }
  }

  @override
  void dispose() {
    jobId.dispose();
    super.dispose();
  }

  Future<void> query(String id) async {
    final result =
        (await cloud.request('GET', '/ota-jobs/${ProductCloud.id(id)}') as Map)
            .cast<String, dynamic>();
    jobs[id] = result;
  }

  @override
  Widget build(BuildContext context) => frame('灯具固件升级', [
    const StudioHero(title: '升级，每一步都确认', subtitle: '先一盏验证 · 保持供电 · 安装期间暂停云调光'),
    action('刷新灯具与升级任务', load),
    for (final d in devices)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Panel(
          title: '${d['name'] ?? d['sn']}',
          children: [
            Text(
              '型号：${d['model_id']} · 硬件 ${d['hw_revision'] ?? '尚未提供'}\n当前固件：${releases['${d['device_id'] ?? d['id']}']?['current_version'] ?? '尚未读取'}',
            ),
            if (releases['${d['device_id'] ?? d['id']}']?['release'] == null)
              const Text('当前没有兼容的已发布升级包')
            else ...[
              Text(
                '可升级：${releases['${d['device_id'] ?? d['id']}']!['release']['version']}',
              ),
              action('确认并创建升级任务', () async {
                final id = '${d['device_id'] ?? d['id']}';
                final release = releases[id]!['release'];
                if (!await confirm(
                      '开始固件升级',
                      '停止拍摄，保持灯具供电。升级包含下载、校验、安装、重启与自检；传输完成不代表成功。',
                    ) ||
                    !mounted) {
                  return;
                }
                final result =
                    (await cloud.request(
                              'POST',
                              '/devices/${ProductCloud.id(id)}/ota-jobs',
                              body: {
                                'package_id': release['package_id'],
                                'app_build': appBuildNumber,
                              },
                            )
                            as Map)
                        .cast<String, dynamic>();
                final idJob = '${result['job_id'] ?? result['id']}';
                jobs[idJob] = result;
                jobId.text = idJob;
                message = '任务已创建，请查询设备状态';
              }),
            ],
          ],
        ),
      ),
    ExpansionTile(
      title: const Text('高级任务恢复'),
      children: [
        field(jobId, '升级任务 ID'),
        action('恢复任务查询', () async {
          if (jobId.text.trim().isEmpty) throw ArgumentError('请输入任务 ID');
          await query(jobId.text.trim());
        }),
      ],
    ),
    for (final item in jobs.entries)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Panel(
          title:
              devices
                  .where(
                    (d) =>
                        '${d['device_id'] ?? d['id']}' ==
                        '${item.value['device_id']}',
                  )
                  .map((d) => '${d['name'] ?? d['sn']}')
                  .firstOrNull ??
              '灯具升级任务',
          children: [
            Text(
              '状态：${status('${item.value['status']}')}\n固件：${item.value['firmware'] ?? '等待设备确认'}',
            ),
            LinearProgressIndicator(
              value:
                  ((item.value['progress'] as num?)?.toDouble() ?? 0).clamp(
                    0,
                    100,
                  ) /
                  100,
            ),
            if (item.value['detail'] != null) Text('${item.value['detail']}'),
            action('刷新任务', () => query(item.key)),
            if (['queued', 'downloading'].contains(item.value['status']))
              action('请求取消下载', () async {
                await cloud.request(
                  'POST',
                  '/ota-jobs/${ProductCloud.id(item.key)}/cancel',
                );
                await query(item.key);
              }),
          ],
        ),
      ),
  ]);
  String status(String value) =>
      {
        'queued': '等待设备领取',
        'downloading': '下载中',
        'verifying': '校验签名和镜像',
        'installing': '安装中，请勿断电',
        'rebooting': '等待重启',
        'self_test': '设备自检',
        'confirmed': '设备已确认升级成功',
        'failed': '升级失败',
        'rolled_back': '已回退至旧版本',
        'cancel_requested': '等待设备确认取消',
        'cancelled': '设备已取消任务',
      }[value] ??
      value;
}
