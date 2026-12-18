import 'dart:convert';
import 'package:flutter/material.dart';
import '../brand.dart';
import 'package:flutter/services.dart';
import '../cloud/product_cloud.dart';
import '../cloud/cloud_page.dart';
import '../ui_kit.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends CloudPageState<AccountPage> {
  final contact = TextEditingController();
  final code = TextEditingController();
  final nickname = TextEditingController();
  bool registering = false;
  bool accepted = false;
  String? termsVersion;
  String kind = 'phone';
  String? challengeId;
  String? challengedContact;
  String? challengedPurpose;
  DateTime? retryAt;
  List<Map<String, dynamic>> sessions = [];
  @override
  void resetCloudData() {
    sessions = [];
    challengeId = null;
    challengedContact = null;
    challengedPurpose = null;
    retryAt = null;
    termsVersion = null;
    accepted = false;
    code.clear();
  }

  @override
  void dispose() {
    contact.dispose();
    code.dispose();
    nickname.dispose();
    super.dispose();
  }

  Future<void> send(String purpose, {String? target}) async {
    final value = target ?? contact.text.trim();
    if (value.isEmpty) throw ArgumentError('请输入手机号或邮箱');
    if (retryAt != null && DateTime.now().isBefore(retryAt!)) {
      throw ArgumentError('请稍后再获取验证码');
    }
    final data = await cloud.challenge(value, purpose, kind: kind);
    if (!mounted) return;
    challengeId = '${data['challenge_id']}';
    challengedContact = value;
    challengedPurpose = purpose;
    retryAt = DateTime.now().add(
      Duration(seconds: (data['retry_after'] as num?)?.toInt() ?? 60),
    );
    message = '验证码已发送，请查看你的手机号或邮箱';
  }

  void check(String purpose, String target) {
    if (challengeId == null ||
        challengedPurpose != purpose ||
        challengedContact != target.trim()) {
      throw ArgumentError('请为当前操作重新获取验证码');
    }
    if (code.text.trim().isEmpty) throw ArgumentError('请输入验证码');
  }

  Future<void> sensitive(String operation) async {
    final current = '${cloud.user?['contact'] ?? ''}';
    if (!await confirm(
          operation == 'delete' ? '验证注销身份' : '验证导出身份',
          '验证码将发送至 $current，请先确认能接收验证码。',
        ) ||
        !mounted) {
      return;
    }
    await send(operation, target: current);
    if (!mounted) return;
    final entered = await prompt('验证身份', '输入刚收到的验证码');
    if (entered == null || !mounted) return;
    if (operation == 'delete') {
      if (!await confirm('确认注销账号', '云会话立即撤销。设备清理进度可查询；本机附近配对需要在灯具实体页面另行处理。') ||
          !mounted) {
        return;
      }
      await cloud.deleteAccount(challengeId!, entered.trim());
      if (mounted) message = '注销已受理，云资格已撤销';
    } else {
      final data = await cloud.request(
        'POST',
        '/account/export',
        body: {'challenge_id': challengeId, 'code': entered.trim()},
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('账号数据导出'),
          content: SingleChildScrollView(
            child: SelectableText(
              const JsonEncoder.withIndent('  ').convert(data),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: jsonEncode(data)));
                if (c.mounted) Navigator.pop(c);
              },
              child: const Text('复制数据'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> changeContact() async {
    final old = '${cloud.user?['contact'] ?? ''}';
    final otp = await cloud.challenge(
      old,
      'login',
      kind: old.contains('@') ? 'email' : 'phone',
    );
    if (!mounted) return;
    final oldCode = await prompt('验证当前账号', '输入发送至 $old 的验证码');
    if (oldCode == null || !mounted) return;
    await cloud.login('${otp['challenge_id']}', oldCode.trim());
    if (!mounted) return;
    final next = await prompt('变更联系方式', '新手机号或邮箱');
    if (next == null || next.trim().isEmpty || !mounted) return;
    final challenge = await cloud.challenge(
      next.trim(),
      'change_contact',
      kind: next.contains('@') ? 'email' : 'phone',
    );
    if (!mounted) return;
    final newCode = await prompt('验证新联系方式', '输入发送至 $next 的验证码');
    if (newCode == null || !mounted) return;
    await cloud.request(
      'POST',
      '/account/contact',
      body: {'challenge_id': challenge['challenge_id'], 'code': newCode.trim()},
    );
    await cloud.logout();
    if (mounted) message = '联系方式已更新，请重新登录';
  }

  @override
  Widget build(BuildContext _) {
    final c = cloud;
    return frame('账号与云服务', [
      StudioHero(
        illustration: AppBrand.mascot,
        title: c.authenticated
            ? '${c.user?['nickname'] ?? '你的账号'}'
            : '让每一次布光，都有延续',
        subtitle: c.authenticated
            ? '${c.user?['contact'] ?? ''}'
            : '附近控制无需账号 · 登录后使用云工作室',
      ),
      const SizedBox(height: 20),
      if (!c.configured) const Text('设置产品服务地址后可注册或登录。当前附近控制不受影响。'),
      action('设置服务地址', () async {
        final endpoint = await prompt(
          '产品服务地址',
          'HTTPS API 地址',
          initial: c.endpoint,
        );
        if (endpoint != null && mounted) {
          await c.setEndpoint(endpoint);
        }
      }),
      if (c.configured && !c.authenticated) ...[
        const SizedBox(height: 18),
        Wrap(
          spacing: 10,
          children: [
            ChoiceChip(
              label: const Text('登录账号'),
              selected: !registering,
              onSelected: busy
                  ? null
                  : (_) => setState(() {
                      registering = false;
                      challengeId = null;
                    }),
            ),
            ChoiceChip(
              label: const Text('创建账号'),
              selected: registering,
              onSelected: busy
                  ? null
                  : (_) => setState(() {
                      registering = true;
                      challengeId = null;
                    }),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final item in [('phone', '手机号'), ('email', '邮箱')])
              ChoiceChip(
                label: Text(item.$2),
                selected: kind == item.$1,
                onSelected: busy
                    ? null
                    : (_) => setState(() {
                        kind = item.$1;
                        challengeId = null;
                      }),
              ),
          ],
        ),
        field(
          contact,
          kind == 'phone' ? '手机号（含国家代码）' : '邮箱',
          keyboard: kind == 'phone'
              ? TextInputType.phone
              : TextInputType.emailAddress,
        ),
        field(code, '验证码', keyboard: TextInputType.number),
        action('获取验证码', () => send(registering ? 'register' : 'login')),
        if (registering) ...[
          field(nickname, '昵称'),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: accepted,
            onChanged: busy
                ? null
                : (v) => setState(() => accepted = v ?? false),
            title: const Text('我已阅读并同意服务条款与隐私政策'),
          ),
          action('阅读服务条款与隐私政策', () async {
            final data = await c.request('GET', '/legal', authenticated: false);
            if (!mounted) return;
            if (data is! Map ||
                '${data['version'] ?? ''}'.isEmpty ||
                '${data['terms'] ?? ''}'.isEmpty ||
                '${data['privacy'] ?? ''}'.isEmpty) {
              throw ArgumentError('服务条款尚未配置，暂时不能创建账号');
            }
            termsVersion = '${data['version']}';
            await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('服务条款与隐私政策'),
                content: SingleChildScrollView(
                  child: SelectableText(
                    '${data['terms']}\n\n${data['privacy']}',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            );
          }),
        ],
        action(registering ? '确认注册' : '验证码登录', () async {
          final purpose = registering ? 'register' : 'login';
          check(purpose, contact.text);
          if (registering) {
            if (termsVersion == null) throw ArgumentError('请先打开并阅读服务条款与隐私政策');
            await c.register(
              challengeId!,
              code.text.trim(),
              nickname.text.trim(),
              termsAccepted: accepted,
              termsVersion: termsVersion,
            );
          } else {
            await c.login(challengeId!, code.text.trim());
          }
          if (mounted) {
            code.clear();
            message = '账号已登录';
          }
        }),
      ],
      if (c.authenticated) ...[
        action('修改昵称', () async {
          final name = await prompt(
            '昵称',
            '名称',
            initial: '${c.user?['nickname'] ?? ''}',
          );
          if (name == null || !mounted) return;
          await c.request('PATCH', '/account', body: {'nickname': name});
          await c.refreshAccount();
          message = '昵称已保存';
        }),
        action('变更联系方式', changeContact),
        action('查看登录会话', () async {
          sessions = rows(
            await c.request('GET', '/account/sessions'),
            'sessions',
          );
        }),
        for (final s in sessions)
          ListTile(
            title: Text('${s['id']}'),
            subtitle: Text('${s['created_at'] ?? ''}'),
            trailing: IconButton(
              tooltip: '退出此会话',
              icon: const Icon(Icons.logout),
              onPressed: busy
                  ? null
                  : () => run(() async {
                      await c.request(
                        'DELETE',
                        '/account/sessions/${ProductCloud.id('${s['id']}')}',
                      );
                      sessions.remove(s);
                      if ('${s['id']}' == c.sessionId) await c.clearSession();
                    }),
            ),
          ),
        action('导出账号数据', () => sensitive('export')),
        action('注销账号', () => sensitive('delete')),
        action('退出登录', c.logout),
      ],
      if (c.deletion != null)
        action('查询注销清理进度', () async {
          final data = await c.deletionStatus();
          message = '清理进度：$data';
        }),
    ], loginRequired: false);
  }
}
