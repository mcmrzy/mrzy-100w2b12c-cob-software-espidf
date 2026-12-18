import 'dart:async';
import 'package:flutter/material.dart';
import '../ble_controller.dart';
import '../ui_kit.dart' show BleRemember;

class VoiceControlPage extends StatefulWidget {
  const VoiceControlPage({
    super.key,
    required this.ble,
    required this.remoteId,
  });
  final BleController ble;
  final String remoteId;
  @override
  State<VoiceControlPage> createState() => _VoiceControlPageState();
}

class _VoiceControlPageState extends State<VoiceControlPage> {
  Timer? timer;
  bool working = false;
  Map<String, dynamic> status = {};
  String? error;
  bool get live =>
      widget.ble.ready && widget.ble.connectedRemoteId == widget.remoteId;
  @override
  void initState() {
    super.initState();
    widget.ble.addListener(changed);
    timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
    unawaited(refresh());
  }

  @override
  void dispose() {
    widget.ble.removeListener(changed);
    timer?.cancel();
    super.dispose();
  }

  void changed() {
    if (mounted) setState(() {});
  }

  Future<void> refresh() async {
    if (!mounted || !live || working || widget.ble.busy) return;
    working = true;
    try {
      final next = await widget.ble.command('voice.status');
      if (mounted) {
        setState(() {
          status = next;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> send(String op) async {
    if (!live || working || widget.ble.busy) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      await widget.ble.command(op);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
    await refresh();
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'offline': '未连接',
      'connecting': '正在连接',
      'activation_required': '等待绑定',
      'ready': '可以开始',
      'listening': '正在听',
      'thinking': '正在理解',
      'speaking': '正在回复',
      'error': '连接失败',
    };
    final ready = status['state'] == 'ready';
    final enabled = live && !working && !widget.ble.busy;
    final code = status['activation_code']?.toString() ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('小智语音调灯')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            labels[status['state']] ?? status['state']?.toString() ?? '正在读取状态',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          const Text('先为灯具连接 Wi-Fi，再连接小智官方服务。首次使用需在 xiaozhi.me 绑定设备。'),
          if (code.isNotEmpty) ...[
            const SizedBox(height: 16),
            SelectableText(
              '设备验证码：$code',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(status['activation_message']?.toString() ?? ''),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: enabled ? () => send('voice.connect') : null,
            child: const Text('连接官方服务'),
          ),
          FilledButton(
            onPressed: enabled && ready ? () => send('voice.listen') : null,
            child: const Text('开始对话'),
          ),
          OutlinedButton(
            onPressed: enabled ? () => send('voice.stop') : null,
            child: const Text('结束对话并断开'),
          ),
          OutlinedButton(
            onPressed: enabled && (ready || status['state'] == 'offline')
                ? () => send('voice.speaker_test')
                : null,
            child: const Text('测试喇叭'),
          ),
          const SizedBox(height: 16),
          const Text('例如：“亮度调到百分之三十，色温四千开”。回复结束后会继续听下一句；暂需点击开始，尚未支持唤醒词。'),
          if ((status['text']?.toString() ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(status['text'].toString()),
            ),
          if (!live) const Text('请先连接这盏灯的蓝牙。'),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (status['error'] != null && status['error'] != 'ESP_OK')
            Text('设备：${status['error']}'),
        ],
      ),
    );
  }
}
