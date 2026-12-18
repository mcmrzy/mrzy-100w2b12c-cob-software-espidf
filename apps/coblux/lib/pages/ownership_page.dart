import 'package:flutter/material.dart';
import '../ble_controller.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import '../cloud/cloud_page.dart';
import '../cloud/product_cloud.dart';
import 'workspace_page.dart';

class OwnershipPage extends StatefulWidget {
  const OwnershipPage({super.key, this.ble, this.store, this.remoteId});
  final BleController? ble;
  final AppStore? store;
  final String? remoteId;
  @override
  State<OwnershipPage> createState() => _OwnershipPageState();
}

class _OwnershipPageState extends CloudPageState<OwnershipPage> {
  List<Map<String, dynamic>> devices = [];
  Map<String, dynamic>? claim;
  Map<String, dynamic>? identity;
  List<Map<String, dynamic>> operations = [];
  final claimId = TextEditingController();
  final transferId = TextEditingController();
  @override
  void dispose() {
    claimId.dispose();
    transferId.dispose();
    super.dispose();
  }

  bool get near =>
      widget.ble != null &&
      widget.ble!.ready &&
      widget.ble!.connectedRemoteId == widget.remoteId;
  Future<Map<String, dynamic>> bleCommand(
    String op, [
    Map<String, dynamic> args = const {},
  ]) {
    if (!mounted || !near) throw ArgumentError('请先连接这盏灯，再在设备旁操作');
    return widget.ble!.command(op, args);
  }

  @override
  void resetCloudData() {
    devices = [];
    operations = [];
    claim = null;
    identity = null;
    claimId.clear();
    transferId.clear();
  }

  @override
  Future<void> refreshOnConnect() async {
    final saved = cloud.pending['claim'];
    if (saved is Map) {
      claim = saved.cast<String, dynamic>();
      claimId.text = '${saved['claim_id'] ?? ''}';
    }
    await load();
    if (claimId.text.isNotEmpty) await queryClaim();
  }

  Future<void> load() async {
    devices = rows(await cloud.request('GET', '/devices'), 'devices');
    if (!mounted) return;
    operations = rows(
      await cloud.request('GET', '/ownership-operations'),
      'operations',
    );
  }

  Future<void> queryClaim() async {
    claim = {
      ...?claim,
      ...(await cloud.request(
                'GET',
                '/claims/${ProductCloud.id(claimId.text.trim())}',
              )
              as Map)
          .cast<String, dynamic>(),
    };
    await cloud.rememberPending('claim', claim);
  }

  void rememberIdentity(Map<String, dynamic> info) {
    if (widget.store == null || widget.remoteId == null) return;
    widget.store!.rememberDevice(
      remoteId: widget.remoteId!,
      advName: widget.ble?.device?.platformName ?? '',
      sn: '${info['sn'] ?? ''}',
      deviceId: '${info['device_id'] ?? ''}',
      modelId: '${info['model_id'] ?? ''}',
      hardwareRevision: '${info['hw_revision'] ?? ''}',
      firmwareVersion: '${info['firmware'] ?? ''}',
    );
  }

  String get status => '${claim?['status'] ?? ''}';
  @override
  Widget build(BuildContext context) => frame('设备归属与换手机', [
    const StudioHero(title: '每盏灯，都有明确归属', subtitle: '账号归属与附近蓝牙配对分别管理'),
    if (cloud.workspaceId == null)
      action('先选择云工作室', () async {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const WorkspacePage()),
        );
      }),
    if (widget.remoteId != null) ...[
      Text(
        '本机灯具：${widget.store?.deviceByRemoteId(widget.remoteId!)?.name ?? widget.remoteId}',
      ),
      action('核对灯具身份', () async {
        final result = await bleCommand('product.identity');
        if (!mounted || !near) return;
        identity = result;
        rememberIdentity(result);
        message = '型号：${result['model_id']}\nSN：${result['sn']}';
      }),
      action('开始账号绑定', () async {
        if (cloud.workspaceId == null) throw ArgumentError('先选择云工作室');
        final info = await bleCommand('product.identity');
        if (!mounted || !near) return;
        if (info['cloud_configured'] != true ||
            '${info['device_id'] ?? ''}'.isEmpty ||
            info['capabilities'] is! List ||
            !(info['capabilities'] as List).contains('claim_v1')) {
          throw ArgumentError('灯具尚未配置产品身份或云连接，请联系产品服务人员');
        }
        rememberIdentity(info);
        final result = await cloud.request(
          'POST',
          '/claims',
          body: {
            'device_id': info['device_id'],
            'workspace_id': cloud.workspaceId,
          },
        );
        if (!mounted) return;
        claim = (result as Map).cast<String, dynamic>();
        claimId.text = '${claim!['claim_id']}';
        await cloud.rememberPending('claim', claim);
        await bleCommand('product.claim.prepare', {
          'claim_id': claim!['claim_id'],
          'challenge': claim!['challenge'],
        });
        if (mounted) message = '请在灯具屏幕明确确认绑定，然后点“读取实体确认并提交”。';
      }, enabled: near),
      action('读取实体确认并提交', () async {
        if (claim == null) throw ArgumentError('请先开始绑定');
        final proof = await bleCommand('product.claim.proof', {
          'claim_id': claim!['claim_id'],
        });
        if (!mounted) return;
        if (proof['proof'] == null) throw ArgumentError('灯具尚未完成实体确认');
        claim = {
          ...claim!,
          ...(await cloud.request(
                    'POST',
                    '/claims/${ProductCloud.id('${claim!['claim_id']}')}/confirm',
                    body: {'proof': proof['proof']},
                  )
                  as Map)
              .cast<String, dynamic>(),
        };
        await cloud.rememberPending('claim', claim);
        message = '云归属已提交，请查询设备权限同步结果';
      }, enabled: near && claim != null),
    ],
    if (claim != null) action('刷新绑定进度', queryClaim),
    ExpansionTile(
      title: const Text('高级绑定恢复'),
      children: [
        field(claimId, '绑定事务 ID'),
        action('恢复绑定查询', () async {
          if (claimId.text.trim().isEmpty) throw ArgumentError('请输入绑定事务 ID');
          await queryClaim();
        }),
      ],
    ),
    if (claim != null)
      Text(
        '绑定状态：${{'awaiting_physical': '等待灯具实体确认', 'owned_pending_sync': '云归属确认，等待设备权限同步', 'owned': '云归属与设备权限已确认'}[status] ?? status}',
      ),
    action('刷新账号灯具与迁移', load),
    for (final d in devices)
      Panel(
        title: '${d['name'] ?? d['sn'] ?? d['device_id']}',
        children: [
          Text(
            '型号：${d['model_id'] ?? '尚未提供'}\nSN：${d['sn']}\n${operationStatus('${d['status'] ?? d['ownership_status'] ?? ''}')}',
          ),
          action('刷新设备同步状态', () async {
            final value = await cloud.request(
              'GET',
              '/devices/${ProductCloud.id('${d['device_id'] ?? d['id']}')}',
            );
            message =
                '型号：${value['model_id']}\nSN：${value['sn']}\n${operationStatus('${value['status']}')}';
          }),
          action('转让给其他账号', () async {
            final target = await prompt('转让设备', '目标账号手机号或邮箱');
            if (target == null || !mounted) return;
            if (!await confirm(
                  '确认转让',
                  '接收方接受后，你将失去此灯的云控制权限；附近蓝牙配对需另外在设备上处理。',
                ) ||
                !mounted) {
              return;
            }
            await cloud.request(
              'POST',
              '/devices/${ProductCloud.id('${d['device_id'] ?? d['id']}')}/transfers',
              body: {'target_contact': target.trim()},
            );
            message = '转让邀请已发送，等待接收方接受';
            await load();
          }),
          action('解除云归属', () async {
            if (!await confirm('解除云归属', '云控制权限将撤销。离线灯具需等待权限同步；本机蓝牙配对不会自动删除。') ||
                !mounted) {
              return;
            }
            await cloud.request(
              'POST',
              '/devices/${ProductCloud.id('${d['device_id'] ?? d['id']}')}/unbind',
            );
            message = '解绑已提交，等待灯具撤权同步';
            await load();
          }),
        ],
      ),
    for (final op in operations)
      ListTile(
        title: Text(
          '${op['type'] == 'transfer' ? '设备转让' : '设备归属变更'} · ${op['sn'] ?? '灯具'}',
        ),
        subtitle: Text(operationStatus('${op['status']}')),
        trailing:
            op['type'] == 'transfer' &&
                op['target_id'] == cloud.user?['id'] &&
                ['pending', 'awaiting_accept', 'offered'].contains(op['status'])
            ? TextButton(
                onPressed: busy
                    ? null
                    : () => run(() async {
                        if (cloud.workspaceId == null) {
                          throw ArgumentError('请先选择接收工作室');
                        }
                        await cloud.request(
                          'POST',
                          '/transfers/${ProductCloud.id('${op['transfer_id'] ?? op['operation_id'] ?? op['id']}')}/accept',
                          body: {'workspace_id': cloud.workspaceId},
                        );
                        await load();
                      }),
                child: const Text('接受转让'),
              )
            : null,
      ),
    ExpansionTile(
      title: const Text('高级转让恢复'),
      children: [
        field(transferId, '转让事务 ID'),
        action('接受设备转让', () async {
          if (cloud.workspaceId == null || transferId.text.trim().isEmpty) {
            throw ArgumentError('请选择工作室并输入转让事务 ID');
          }
          await cloud.request(
            'POST',
            '/transfers/${ProductCloud.id(transferId.text.trim())}/accept',
            body: {'workspace_id': cloud.workspaceId},
          );
          message = '接收已提交，设备权限同步后可云控制';
          await load();
        }),
      ],
    ),
    const SizedBox(height: 16),
    const Text(
      '更换手机：在灯具的实体配对管理页面清除旧配对并再次确认，然后重新配对。仅打开配对窗口不会清除旧手机。本机配对与云归属相互独立。',
    ),
  ]);
  String operationStatus(String status) =>
      {
        'pending': '等待接收方或设备确认',
        'awaiting_accept': '等待接收方接受',
        'owned_pending_sync': '归属已提交，等待设备同步',
        'transferring_pending_sync': '转让已接受，等待设备权限同步',
        'unbinding_pending_sync': '云归属已解除，等待灯具撤权同步',
        'awaiting_physical': '等待灯具实体确认',
        'unowned': '灯具没有云账号归属',
        'released': '原归属已解除，请刷新设备列表',
        'expired': '操作已过期，请核对后重新发起',
        'failed': '操作未完成，请刷新并联系产品服务人员',
        'pending_sync': '等待设备权限同步',
        'completed': '设备权限同步已完成',
        'owned': '云归属与设备权限已确认',
      }[status] ??
      '归属状态：$status';
}
