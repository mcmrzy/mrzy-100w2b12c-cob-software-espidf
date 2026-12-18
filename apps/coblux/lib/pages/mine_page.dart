import '../brand.dart';
import '../studio_surfaces.dart';
import 'package:flutter/material.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import 'product_services.dart';
import '../cloud/product_cloud.dart';
import 'workspace_page.dart';
import 'cloud_presets_page.dart';

class MinePage extends StatelessWidget {
  const MinePage({super.key, required this.store});
  final AppStore store;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) => ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      children: [
        const Text(
          '我的',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 18),
        StudioPhoto(
          asset: AppBrand.setPhoto,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.account_circle_outlined,
                  color: studioGold,
                  size: 32,
                ),
                const SizedBox(height: 18),
                Text(
                  CloudScope.of(context).authenticated
                      ? '${CloudScope.of(context).user?['nickname'] ?? '你的工作室'}'
                      : '本机工作室',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  CloudScope.of(context).authenticated
                      ? '已登录 · 本机与云方案分别保存'
                      : '附近使用 · 方案保存在本机',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Panel(
          title: '工作室与账号',
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.storefront_outlined),
              title: Text(store.studioName),
              subtitle: const Text('工作室名称'),
              trailing: const Icon(Icons.edit_outlined, size: 18),
              onTap: () async {
                final name = await askText(
                  context,
                  title: '工作室名称',
                  label: '名称',
                  initial: store.studioName,
                );
                if (name != null) store.setStudioName(name);
              },
            ),
            item(
              context,
              Icons.person_outline,
              '账号与云服务',
              ProductService.account,
            ),
            item(
              context,
              Icons.verified_user_outlined,
              '设备归属与换手机',
              ProductService.ownership,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.groups_outlined),
              title: const Text('云工作室与成员'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const WorkspacePage()),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cloud_outlined),
              title: const Text('云方案与同步'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => CloudPresetsPage(store: store),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Panel(
          title: '外观',
          children: [
            const Text('所有页面使用同一套外观'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (mode, label) in [
                  (ThemeMode.light, '浅色'),
                  (ThemeMode.dark, '深色'),
                  (ThemeMode.system, '跟随系统'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: store.themeMode == mode,
                    onSelected: (_) => store.setThemeMode(mode),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        Panel(
          title: '提示语言',
          children: [
            const Text('设置引导页和品牌提示的语言。'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (language, label) in [
                  (PromptLanguage.zh, '中文'),
                  (PromptLanguage.en, 'English'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: store.promptLanguage == language,
                    onSelected: (_) => store.setPromptLanguage(language),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        Panel(
          title: '版本与服务',
          children: [
            item(
              context,
              Icons.system_update_alt,
              '灯具固件升级',
              ProductService.firmware,
            ),
            item(
              context,
              Icons.phone_android,
              'App 版本与更新',
              ProductService.appVersion,
            ),
            item(context, Icons.help_outline, '帮助与连接指南', ProductService.help),
            item(
              context,
              Icons.privacy_tip_outlined,
              '数据与权限说明',
              ProductService.privacy,
            ),
          ],
        ),
      ],
    ),
  );
  Widget item(
    BuildContext context,
    IconData icon,
    String title,
    ProductService service,
  ) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon, color: cobluxOf(context).accent),
    title: Text(title),
    trailing: const Icon(Icons.chevron_right, size: 20),
    onTap: () => openProductService(context, service, store),
  );
}
