import '../brand.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../cloud/cloud_page.dart';
import '../ui_kit.dart';

class AppUpdatePage extends StatefulWidget {
  const AppUpdatePage({super.key});
  @override
  State<AppUpdatePage> createState() => _AppUpdatePageState();
}

class _AppUpdatePageState extends CloudPageState<AppUpdatePage> {
  PackageInfo? info;
  Map<String, dynamic>? release;
  bool checked = false;
  @override
  void resetCloudData() {
    release = null;
    checked = false;
  }

  static const channel = String.fromEnvironment(
    'APP_CHANNEL',
    defaultValue: 'direct',
  );
  String get platform => kIsWeb
      ? 'web'
      : defaultTargetPlatform == TargetPlatform.iOS
      ? 'ios'
      : defaultTargetPlatform == TargetPlatform.android
      ? 'android'
      : 'unsupported';
  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform()
        .then((v) {
          if (mounted) setState(() => info = v);
        })
        .catchError((Object _) {});
  }

  Future<void> check() async {
    if (platform == 'web' || platform == 'unsupported') {
      throw ArgumentError('此预览环境不能安装手机 App，请在已安装的手机 App 中检查更新');
    }
    final package = info ?? await PackageInfo.fromPlatform();
    final result = await cloud.request(
      'GET',
      '/app/releases/latest?platform=$platform&channel=${Uri.encodeComponent(channel)}&build=${package.buildNumber}',
      authenticated: false,
    );
    if (!mounted) return;
    checked = true;
    release = (result['release'] as Map?)?.cast<String, dynamic>();
    if (release != null) {
      try {
        validate(package);
      } catch (_) {
        resetCloudData();
        rethrow;
      }
    }
  }

  Uri validate(PackageInfo package) {
    final r = release!;
    final uri = Uri.tryParse('${r['url']}');
    if (r['platform'] != platform ||
        r['channel'] != channel ||
        r['package_id'] != package.packageName ||
        (r['build'] as num?) == null ||
        (r['build'] as num).toInt() <=
            (int.tryParse(package.buildNumber) ?? 0) ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw ArgumentError('发布信息与当前 App、平台或渠道不匹配，已停止更新');
    }
    const expectedSigner = String.fromEnvironment('APP_SIGNING_IDENTITY');
    if (channel == 'direct' &&
        (expectedSigner.isEmpty ||
            r['signing_identity'] != expectedSigner ||
            !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch('${r['sha256']}') ||
            (r['size'] as num? ?? 0) <= 0)) {
      throw ArgumentError('直装更新尚未配置可信签名身份或完整包信息，不能安装');
    }
    if (channel == 'play' && uri.host != 'play.google.com') {
      throw ArgumentError('Google Play 版只能前往官方商店');
    }
    if (channel == 'ios' && uri.host != 'apps.apple.com') {
      throw ArgumentError('App Store 版只能前往官方商店');
    }
    return uri;
  }

  @override
  Widget build(BuildContext context) => frame('App 版本与更新', [
    StudioHero(
      title: AppBrand.name,
      illustration: AppBrand.mascot,
      subtitle: '${info?.version ?? '读取版本中'} · 构建 ${info?.buildNumber ?? '—'}',
    ),
    const SizedBox(height: 20),
    Text(
      '发行渠道：${{'direct': '官方安卓直装', 'play': 'Google Play', 'ios': 'App Store', 'cnStore': '中国大陆安卓商店'}[channel] ?? channel}',
    ),
    const SizedBox(height: 12),
    const Text('手机 App 更新与灯具固件升级是两项独立操作。通过原发行渠道升级，安装由系统或商店确认。'),
    if (!cloud.configured)
      action('设置产品服务地址', () async {
        final value = await prompt('产品服务地址', 'HTTPS API 地址');
        if (value != null && mounted) await cloud.setEndpoint(value);
      }),
    action('检查 App 更新', check, enabled: cloud.configured),
    if (checked && release == null)
      const Padding(
        padding: EdgeInsets.only(top: 14),
        child: Text('当前渠道没有可用的新版本'),
      ),
    if (release != null)
      Panel(
        title: '新版本 ${release!['version']}',
        children: [
          Text('${release!['notes'] ?? ''}'),
          action('前往原渠道更新', () async {
            final package = info ?? await PackageInfo.fromPlatform();
            final url = validate(package);
            if (!await confirm('前往发行渠道', '安装交由系统或商店确认。先保存方案并结束正在进行的灯具升级。') ||
                !mounted) {
              return;
            }
            if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
              throw ArgumentError('无法打开更新地址，请稍后重试');
            }
          }),
        ],
      ),
    action('开源许可', () async {
      showLicensePage(
        context: context,
        applicationName: AppBrand.name,
        applicationVersion: info?.version,
      );
    }),
  ], loginRequired: false);
}
