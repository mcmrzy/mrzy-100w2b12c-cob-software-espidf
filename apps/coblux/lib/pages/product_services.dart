import 'package:flutter/material.dart';
import '../local_store.dart';
import '../ui_kit.dart';
import 'account_page.dart';
import 'ownership_page.dart';
import 'upgrade_center.dart';
import 'app_update_page.dart';

enum ProductService { account, ownership, firmware, appVersion, help, privacy }

void openProductService(
  BuildContext context,
  ProductService service,
  AppStore store,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ProductServicePage(service: service, store: store),
  ),
);

/// 服务入口统一路由；连接指南和权限说明保留在本地。
class ProductServicePage extends StatelessWidget {
  const ProductServicePage({
    super.key,
    required this.service,
    required this.store,
  });
  final ProductService service;
  final AppStore store;
  String get title => switch (service) {
    ProductService.account => '账号与云服务',
    ProductService.ownership => '设备归属与换手机',
    ProductService.firmware => '灯具固件升级',
    ProductService.appVersion => 'App 版本与更新',
    ProductService.help => '帮助与连接指南',
    ProductService.privacy => '数据与权限说明',
  };
  @override
  Widget build(BuildContext context) => switch (service) {
    ProductService.account => const AccountPage(),
    ProductService.ownership => OwnershipPage(store: store),
    ProductService.firmware => const UpgradeCenterPage(),
    ProductService.appVersion => const AppUpdatePage(),
    _ => helpBody(context),
  };
  Widget helpBody(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: StudioBackdrop(
      child: AnimatedBuilder(
        animation: store,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(20),
          children: [
            ...content(context),
            if (service != ProductService.help)
              OutlinedButton.icon(
                onPressed: () =>
                    openProductService(context, ProductService.help, store),
                icon: const Icon(Icons.help_outline),
                label: const Text('查看连接指南'),
              ),
          ],
        ),
      ),
    ),
  );
  Widget section(String heading, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Panel(
      title: heading,
      children: [Text(text, style: const TextStyle(height: 1.8))],
    ),
  );
  List<Widget> content(BuildContext context) => switch (service) {
    ProductService.help => [
      section(
        '首次连接',
        '1. 在灯具上打开蓝牙配对窗口。\n2. 手机开启蓝牙，允许附近设备权限。\n3. 在「灯具」页点添加，选择附近灯具或扫描灯具屏幕二维码。\n4. 在手机系统配对弹窗输入灯具屏幕上的六位配对码。\n5. 连接后核对 SN，命名并指定角色，再开始调光。',
      ),
      section(
        '未连接时',
        '确认灯具供电、距离和手机蓝牙状态。历史参数只是上次读取的快照，不能说明当前输出。灯具已被另一部手机配对时，需在设备旁按灯具配对管理指引处理。',
      ),
      section(
        '操作结果待确认',
        '发送后断线或超时，可能已经改变灯具。先重新连接并读取实际状态，确认目标参数，再决定是否重新操作，避免直接重复发送。',
      ),
      section(
        '灯组与布光方案',
        '灯组操作逐盏进行。统一色温保留亮度；统一亮度保留色温。完整方案可能开灯，应用前检查每盏灯的参数，执行后查看逐灯结果。',
      ),
      section(
        '联系支持前',
        '准备型号、SN、App 与固件版本、发生时间及现象。不要提供 Wi-Fi 密码、验证码或服务密钥。本版本没有联网反馈入口，可复制设备 SN 后交给你的产品服务联系人。',
      ),
    ],
    ProductService.privacy => [
      section(
        '本地数据',
        '这部手机保存工作室名称、设备 SN、蓝牙标识、灯组、方案、外观和品牌提示语言。移除本机灯具记录不会解除灯具侧系统配对，也不等于云端解绑。',
      ),
      section(
        '按需授予权限',
        '附近设备权限用于搜索和连接灯具；相机只用于你主动扫描二维码。Wi-Fi 密码只在你主动配网时经已配对的蓝牙连接传给灯具，不保存为布光方案。',
      ),
      section(
        '可选网络服务',
        '主动获取天气时会请求 Open-Meteo 服务。灯具语音助手使用你配置的语音服务，可能传输灯具麦克风音频，使用前确认服务的数据处理规则。进入语音页面不等于开始收音。',
      ),
      section(
        '账号资料',
        '附近控制无需账号。你主动注册或登录时，联系方式和验证码仅提交至已配置的产品服务。请在账号页查看该服务的条款与隐私政策；可验证身份后导出数据或发起注销。手机端会话存放在平台安全存储；浏览器联调会话仅保存在内存。',
      ),
    ],
    _ => const [],
  };
}
