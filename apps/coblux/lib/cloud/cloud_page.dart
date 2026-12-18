import 'package:flutter/material.dart';
import '../ui_kit.dart';
import '../pages/account_page.dart';
import 'product_cloud.dart';

abstract class CloudPageState<T extends StatefulWidget> extends State<T> {
  bool busy = false;
  String? error;
  String? message;
  ProductCloud? _cloud;
  ProductCloud get cloud => _cloud ?? CloudScope.of(context);
  String? _cloudKey;
  Future<void> refreshOnConnect() async {}
  void resetCloudData() {}
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cloud = CloudScope.of(context);
    final c = cloud;
    final key = '${c.endpoint}|${c.user?['id']}|${c.workspaceId}';
    if (_cloudKey != key) {
      _cloudKey = key;
      error = null;
      message = null;
      resetCloudData();
      if (c.authenticated) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && cloud.authenticated) run(refreshOnConnect);
        });
      }
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      error = null;
      message = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) error = e is ArgumentError ? '${e.message}' : e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget frame(
    String title,
    List<Widget> children, {
    bool loginRequired = true,
  }) {
    final allowed = !loginRequired || (cloud.configured && cloud.authenticated);
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: StudioBackdrop(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(message!),
              ),
            if (!allowed) ...[
              StudioHero(
                title: cloud.configured ? '登录后连接你的工作室' : '连接产品服务',
                subtitle: '附近控制和本机布光方案仍可使用',
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const AccountPage()),
                ),
                child: const Text('账号与服务设置'),
              ),
            ] else
              ...children,
            const SizedBox(height: 28),
          ],
        ),
      ),
    );
  }

  Widget action(
    String label,
    Future<void> Function() callback, {
    bool enabled = true,
  }) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: OutlinedButton(
      onPressed: busy || !enabled ? null : () => run(callback),
      child: Text(label),
    ),
  );
  Widget field(
    TextEditingController controller,
    String label, {
    TextInputType? keyboard,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      enabled: !busy,
      keyboardType: keyboard,
      decoration: InputDecoration(labelText: label),
    ),
  );
  Future<String?> prompt(String title, String label, {String? initial}) =>
      askText(
        context,
        title: title,
        label: label,
        initial: initial,
        maxLength: 200,
      );
  Future<bool> confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ==
      true;
  List<Map<String, dynamic>> rows(dynamic value, [String? key]) {
    final list = value is List
        ? value
        : value is Map
        ? value[key ?? 'items']
        : null;
    return list is List
        ? list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
        : [];
  }
}
