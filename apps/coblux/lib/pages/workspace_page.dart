import 'package:flutter/material.dart';
import '../cloud/cloud_page.dart';
import '../cloud/product_cloud.dart';
import '../ui_kit.dart';
import 'ownership_page.dart';
import 'cloud_presets_page.dart';
import 'upgrade_center.dart';

class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key});
  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends CloudPageState<WorkspacePage> {
  List<Map<String, dynamic>> spaces = [];
  Map<String, dynamic>? detail;
  @override
  void resetCloudData() {
    spaces = [];
    detail = null;
  }

  @override
  Future<void> refreshOnConnect() => load();
  Future<void> load() async {
    spaces = rows(await cloud.request('GET', '/workspaces'), 'workspaces');
    if (!mounted) return;
    if (cloud.workspaceId != null) {
      detail =
          (await cloud.request(
                    'GET',
                    '/workspaces/${ProductCloud.id(cloud.workspaceId!)}',
                  )
                  as Map)
              .cast<String, dynamic>();
    }
  }

  String get path => '/workspaces/${ProductCloud.id(cloud.workspaceId!)}';
  bool get owner => detail?['role'] == 'owner';
  bool get manage => owner || detail?['role'] == 'admin';
  @override
  Widget build(BuildContext _) => frame('云工作室', [
    const StudioHero(title: '把灯光变成协作', subtitle: '选择工作室，管理成员与现场方案'),
    action('刷新工作室', load),
    action('创建工作室', () async {
      final name = await prompt('创建工作室', '工作室名称');
      if (name == null || name.trim().isEmpty || !mounted) return;
      final data = await cloud.request(
        'POST',
        '/workspaces',
        body: {'name': name.trim()},
      );
      cloud.selectWorkspace('${data['id']}');
      await load();
    }),
    action('接受成员邀请', () async {
      final token = await prompt('加入工作室', '邀请 token');
      if (token == null || !mounted) return;
      await cloud.request(
        'POST',
        '/invites/accept',
        body: {'token': token.trim()},
      );
      await load();
    }),
    for (final s in spaces)
      ListTile(
        title: Text('${s['name']}'),
        subtitle: Text(roleName('${s['role'] ?? ''}')),
        selected: cloud.workspaceId == '${s['id']}',
        leading: const Icon(Icons.storefront_outlined),
        onTap: busy
            ? null
            : () => run(() async {
                cloud.selectWorkspace('${s['id']}');
                await load();
              }),
      ),
    if (detail != null) ...[
      const Divider(height: 24),
      Text(
        '${detail!['name']} · ${roleName('${detail!['role']}')}',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (manage)
        action('创建成员邀请', () async {
          final role = await showDialog<String>(
            context: context,
            builder: (c) => SimpleDialog(
              title: const Text('邀请角色'),
              children: [
                for (final role in ['operator', 'viewer', if (owner) 'admin'])
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, role),
                    child: Text(
                      {
                        'operator': '灯光控制',
                        'viewer': '只读成员',
                        'admin': '管理员',
                      }[role]!,
                    ),
                  ),
              ],
            ),
          );
          if (role == null || !mounted) return;
          final data = await cloud.request(
            'POST',
            '$path/invites',
            body: {'role': role, 'expires_in': 86400},
          );
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('分享邀请'),
              content: SelectableText(
                '${data['token']}\n有效期：${data['expires_at']}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('关闭'),
                ),
              ],
            ),
          );
        }),
      for (final member in rows(detail!['members']))
        ListTile(
          title: Text('${member['nickname'] ?? member['user_id']}'),
          subtitle: Text(roleName('${member['role']}')),
          trailing: !owner || member['role'] == 'owner'
              ? null
              : PopupMenuButton<String>(
                  onSelected: (role) => run(() async {
                    final id = ProductCloud.id(
                      '${member['user_id'] ?? member['id']}',
                    );
                    if (role == 'remove') {
                      if (!await confirm('移除成员', '该成员将失去此工作室的云权限。') ||
                          !mounted) {
                        return;
                      }
                      await cloud.request('DELETE', '$path/members/$id');
                    } else {
                      await cloud.request(
                        'PATCH',
                        '$path/members/$id',
                        body: {'role': role},
                      );
                    }
                    await load();
                  }),
                  itemBuilder: (_) => [
                    for (final r in ['admin', 'operator', 'viewer', 'remove'])
                      PopupMenuItem(
                        value: r,
                        child: Text(
                          {
                            'admin': '设为管理员',
                            'operator': '设为控制成员',
                            'viewer': '设为只读成员',
                            'remove': '移除成员',
                          }[r]!,
                        ),
                      ),
                  ],
                ),
        ),
      ListTile(
        title: const Text('灯具归属与迁移'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const OwnershipPage()),
        ),
      ),
      ListTile(
        title: const Text('云布光方案'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const CloudPresetsPage()),
        ),
      ),
      ListTile(
        title: const Text('固件升级中心'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const UpgradeCenterPage()),
        ),
      ),
    ],
  ]);
  String roleName(String role) =>
      {
        'owner': '所有者',
        'admin': '管理员',
        'operator': '操作员',
        'viewer': '查看者',
      }[role] ??
      '成员';
}
