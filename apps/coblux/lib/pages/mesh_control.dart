import 'dart:async';

import 'package:flutter/material.dart';

import '../mesh_discovery.dart';
import '../mesh_gateway.dart';
import '../ui_kit.dart';

class MeshControlPage extends StatefulWidget {
  const MeshControlPage({
    super.key,
    this.client,
    this.discover,
    this.pairingStore,
  });

  final MeshGatewayClient? client;
  final Future<List<MeshGatewayCandidate>> Function()? discover;
  final MeshGatewayPairingStore? pairingStore;

  @override
  State<MeshControlPage> createState() => _MeshControlPageState();
}

class _MeshControlPageState extends State<MeshControlPage> {
  late final _client = widget.client ?? MeshGatewayClient();
  late final _store =
      widget.pairingStore ?? const SecureMeshGatewayPairingStore();
  final _address = TextEditingController();
  final _key = TextEditingController();
  final _manualTile = ExpansibleController();
  Future<List<MeshGatewayCandidate>>? _discovery;
  List<MeshGatewayCandidate> _nearby = [];
  MeshGatewayCandidate? _gateway;
  MeshPairedGateway? _paired;
  MeshGatewayStatus? _status;
  String? _notice;
  bool _failed = false;
  bool _busy = false;
  bool _scanning = false;
  bool _manual = false;
  MeshLightMode _mode = MeshLightMode.cct;
  MeshEffect _effect = MeshEffect.steady;
  int _brightness = 10;
  int _cct = 4600;
  int _hue = 218;
  int _saturation = 100;
  int _lightness = 50;
  int _period = 5;

  @override
  void initState() {
    super.initState();
    unawaited(_search(reconnectFirst: true));
  }

  @override
  void dispose() {
    _address.dispose();
    _key.dispose();
    _manualTile.dispose();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  bool get _connected => _paired != null && _status != null && !_manual;

  void _error(Object error) {
    if (!mounted) return;
    setState(() {
      _notice = switch (error) {
        FormatException(:final message) => message,
        MeshGatewayException(:final message) => message,
        _ => '连接暂不可用，请重新搜索。',
      };
      _failed = true;
    });
  }

  Future<List<MeshGatewayCandidate>> _discoverNearby() async {
    try {
      return await (widget.discover ?? discoverMeshGateways)();
    } on Exception {
      return [];
    }
  }

  Future<void> _search({bool reconnectFirst = false}) async {
    if (_busy) return;
    if (_manualTile.isExpanded) _manualTile.collapse();
    final current = _connected ? _paired : null;
    setState(() {
      _busy = true;
      _scanning = true;
      _manual = false;
      _nearby = [];
      if (current == null) {
        _gateway = null;
        _paired = null;
        _status = null;
      }
      _notice = null;
      _failed = false;
    });
    _key.clear();
    Future<MeshPairedGateway?> last() async {
      try {
        return await _store.last();
      } on Exception {
        return null;
      }
    }

    final discovery = _discovery ??= _discoverNearby().whenComplete(() {
      _discovery = null;
    });
    try {
      final recent = await last();
      if (!mounted) return;
      Object? savedError;
      if (reconnectFirst && recent != null) {
        setState(() => _gateway = recent.candidate);
        try {
          await _connect(recent.candidate, recent.code);
          return;
        } on Exception catch (error) {
          savedError = error;
        }
      }
      final nearby = await discovery;
      if (!mounted) return;
      if (current != null) {
        setState(() {
          _nearby = nearby;
          for (final candidate in nearby) {
            if (candidate.identity?.id == current.identity.id &&
                candidate.identity?.group == current.identity.group &&
                candidate.address.uri == current.address.uri) {
              _gateway = candidate;
              break;
            }
          }
        });
        return;
      }
      MeshGatewayCandidate? selected;
      if (recent != null) {
        for (final candidate in nearby) {
          if (candidate.identity?.id == recent.identity.id &&
              candidate.identity?.group == recent.identity.group &&
              (savedError == null ||
                  candidate.address.uri != recent.address.uri)) {
            selected = candidate;
            break;
          }
        }
        if (nearby.isEmpty) selected = recent.candidate;
      } else if (nearby.length == 1) {
        selected = nearby.single;
      }
      setState(() {
        _scanning = false;
        _nearby = nearby;
        _gateway = selected;
      });
      if (selected != null &&
          (savedError == null || selected.address.uri != recent?.address.uri)) {
        await _connectSaved(selected);
      } else if (savedError != null) {
        _error(savedError);
      }
    } on Exception catch (error) {
      _error(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _scanning = false;
        });
      }
    }
  }

  Future<void> _select(MeshGatewayCandidate gateway) async {
    if (_busy) return;
    _key.clear();
    setState(() {
      _busy = true;
      _gateway = gateway;
      _paired = null;
      _status = null;
      _notice = null;
    });
    try {
      await _connectSaved(gateway);
    } on Exception catch (error) {
      _error(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectSaved(MeshGatewayCandidate gateway) async {
    final identity = gateway.identity;
    if (identity == null) return;
    MeshGatewayCode? code;
    try {
      code = await _store.codeFor(identity);
    } on Exception {
      // Manual pairing remains available if system secure storage is locked.
    }
    if (code != null && mounted) await _connect(gateway, code);
  }

  Future<void> _pair() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _notice = null;
      _paired = null;
      _status = null;
    });
    try {
      final gateway = _manual
          ? MeshGatewayCandidate(
              address: MeshGatewayAddress.parse(_address.text),
              name: '手动连接',
            )
          : _gateway!;
      final code = MeshGatewayCode.parse(_key.text);
      await _connect(gateway, code);
    } on Exception catch (error) {
      _error(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect(
    MeshGatewayCandidate gateway,
    MeshGatewayCode code,
  ) async {
    // The unauthenticated mDNS records can suggest endpoints but cannot authorize them.
    final identity = await _client.verifyIdentity(
      gateway.address,
      code,
      expected: gateway.identity,
    );
    if (!mounted) return;
    final status = await _client.status(gateway.address, code);
    if (!mounted) return;
    if (!status.enabled || status.group != identity.group) {
      throw const MeshGatewayException('网关组已变化或 Mesh 未开启，请重新搜索。');
    }
    final paired = MeshPairedGateway(
      address: gateway.address,
      identity: identity,
      code: code,
    );
    if (_manualTile.isExpanded) _manualTile.collapse();
    setState(() {
      _paired = paired;
      _gateway = _nearby.contains(gateway) ? gateway : paired.candidate;
      _status = status;
      _manual = false;
      _notice = null;
    });
    _key.clear();
    try {
      await _store.remember(paired);
    } on Exception {
      _error(const MeshGatewayException('已连接。系统暂无法保存授权码，下次可能需要重新授权。'));
    }
  }

  Future<void> _run({bool off = false}) async {
    final paired = _paired;
    if (_busy || !_connected || paired == null) return;
    setState(() {
      _busy = true;
      _notice = null;
      _failed = false;
    });
    try {
      // Recheck before sending if DHCP reassigned the address while this page stayed open.
      await _client.verifyIdentity(
        paired.address,
        paired.code,
        expected: paired.identity,
      );
      if (!mounted) return;
      final receipt = await _client.send(
        paired.address,
        paired.code,
        MeshLightCommand(
          group: paired.identity.group,
          mode: _mode,
          brightness: off ? 0 : _brightness,
          cct: _cct,
          hue: _hue,
          saturation: _saturation,
          lightness: _lightness,
          effect: off ? MeshEffect.steady : _effect,
          periodMs: _period * 1000,
        ),
      );
      if (mounted) {
        setState(
          () =>
              _notice = '${off ? '关灯指令' : '灯效指令'}已由网关受理 · #${receipt.sequence}',
        );
      }
    } on Exception catch (error) {
      _error(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Mesh 联控')),
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                _gatewayPanel(),
                if (_connected) ...[
                  const SizedBox(height: 12),
                  _lightingPanel(),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_notice case final notice?) ...[
                StatusBanner(
                  text: notice,
                  sub: _failed ? null : '逐灯执行状态需在灯具端核对。',
                  color: _failed ? cx.errorBannerText : cx.accent,
                  background: _failed ? cx.errorBg : cx.infoBg,
                  icon: _failed ? Icons.error_outline : Icons.outbox_outlined,
                ),
                const SizedBox(height: 8),
              ],
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    key: const Key('mesh-off'),
                    onPressed: _busy || !_connected
                        ? null
                        : () => _run(off: true),
                    icon: const Icon(Icons.power_settings_new),
                    label: const Text('关灯组'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('mesh-send'),
                      onPressed: _busy || !_connected ? null : _run,
                      icon: const Icon(Icons.send_outlined),
                      label: const Text('发送到灯组'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _gatewayPanel() {
    final gateway = _gateway;
    final status = _status;
    return Panel(
      title: '灯组连接',
      children: [
        if (_scanning) ...[
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 12),
          Text(gateway == null ? '正在搜索同一 Wi-Fi 中的灯具' : '正在重连上次连接的灯组'),
        ] else if (_nearby.length > 1 ||
            (_nearby.isNotEmpty && !_nearby.contains(gateway))) ...[
          DropdownButton<MeshGatewayCandidate>(
            key: const Key('mesh-gateway-picker'),
            isExpanded: true,
            value: _nearby.contains(gateway) ? gateway : null,
            hint: const Text('选择灯组'),
            items: [
              for (final candidate in _nearby)
                DropdownMenuItem(
                  value: candidate,
                  child: Text(
                    '组 ${candidate.identity!.group} · ${candidate.name}',
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (choice) {
                    if (choice != null) unawaited(_select(choice));
                  },
          ),
          const SizedBox(height: 8),
        ],
        if (status != null && !_manual) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.link),
            title: Text('已连接灯组 ${status.group}'),
            subtitle: Text('${gateway!.name} · 信道 ${status.channel}'),
          ),
        ] else if (!_scanning && gateway != null && !_manual) ...[
          Text('灯组 ${gateway.identity!.group} · ${gateway.name}'),
          const SizedBox(height: 10),
          if (!_busy) _authorizationFields(),
        ] else if (!_scanning && _nearby.isEmpty && !_manual)
          const Text('未发现灯具。请确认手机和灯具已接入同一个可信 Wi-Fi。'),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('mesh-refresh'),
            onPressed: _busy ? null : _search,
            icon: const Icon(Icons.refresh),
            label: Text(_connected ? '搜索其他灯组' : '重新搜索'),
          ),
        ),
        ExpansionTile(
          key: const Key('mesh-manual'),
          controller: _manualTile,
          tilePadding: EdgeInsets.zero,
          title: const Text('手动输入地址'),
          onExpansionChanged: (expanded) {
            _key.clear();
            setState(() {
              _manual = expanded;
              _notice = null;
            });
          },
          children: [
            if (_manual) ...[
              TextField(
                key: const Key('mesh-address'),
                controller: _address,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '网关地址',
                  hintText: '192.168.1.25',
                ),
              ),
              const SizedBox(height: 10),
              _authorizationFields(),
            ],
          ],
        ),
      ],
    );
  }

  Widget _authorizationFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextField(
        key: const Key('mesh-key'),
        controller: _key,
        enabled: !_busy,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        decoration: const InputDecoration(labelText: '首次连接授权码'),
      ),
      const SizedBox(height: 10),
      FilledButton(
        key: const Key('mesh-pair'),
        onPressed: _busy ? null : _pair,
        child: const Text('连接灯组'),
      ),
    ],
  );

  Widget _lightingPanel() {
    final hsl = _mode == MeshLightMode.hsl;
    final swatch = HSLColor.fromAHSL(
      1,
      _hue.toDouble(),
      _saturation / 100,
      _lightness / 100,
    );
    return Panel(
      title: '灯效与亮度',
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (label, mode, value) in const [
              ('暖光 3200 K', MeshLightMode.cct, 3200),
              ('日光 5600 K', MeshLightMode.cct, 5600),
              ('青色 180°', MeshLightMode.hsl, 180),
            ])
              ActionChip(
                label: Text(label),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _mode = mode;
                        _effect = MeshEffect.steady;
                        if (mode == MeshLightMode.cct) {
                          _cct = value;
                        } else {
                          _hue = value;
                          _saturation = 100;
                          _lightness = 50;
                        }
                      }),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SegmentedButton<MeshLightMode>(
          segments: const [
            ButtonSegment(value: MeshLightMode.cct, label: Text('白光 CCT')),
            ButtonSegment(value: MeshLightMode.hsl, label: Text('彩光 HSL')),
          ],
          selected: {_mode},
          onSelectionChanged: _busy
              ? null
              : (value) => setState(() {
                  _mode = value.single;
                  if (_mode == MeshLightMode.cct &&
                      _effect == MeshEffect.rainbow) {
                    _effect = MeshEffect.steady;
                  }
                }),
        ),
        const SizedBox(height: 10),
        Wrap(
          runSpacing: 4,
          spacing: 8,
          children: [
            for (final effect in MeshEffect.values)
              if (hsl || effect != MeshEffect.rainbow)
                ChoiceChip(
                  label: Text(_effectLabel(effect.name)),
                  selected: _effect == effect,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _effect = effect),
                ),
          ],
        ),
        const SizedBox(height: 6),
        _slider('亮度', _brightness, 0, 100, '%', (n) => _brightness = n),
        if (!hsl)
          _slider('色温', _cct, 2700, 6500, ' K', (n) => _cct = n, step: 100)
        else ...[
          Container(
            key: const Key('mesh-target-color'),
            height: 24,
            decoration: BoxDecoration(
              color: swatch.toColor(),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          _slider('色相', _hue, 0, 359, '°', (n) => _hue = n),
          _slider('饱和度', _saturation, 0, 100, '%', (n) => _saturation = n),
          _slider('HSL 明度', _lightness, 0, 100, '%', (n) => _lightness = n),
        ],
        if (_effect != MeshEffect.steady)
          _slider(
            _effect == MeshEffect.fade ? '渐变时间' : '循环周期',
            _period,
            1,
            30,
            ' 秒',
            (n) => _period = n,
          ),
      ],
    );
  }

  Widget _slider(
    String label,
    int value,
    int min,
    int max,
    String suffix,
    ValueChanged<int> update, {
    int step = 1,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text('$label $value$suffix'),
      ),
      Slider(
        min: min.toDouble(),
        max: max.toDouble(),
        value: value.toDouble(),
        divisions: (max - min) ~/ step,
        label: '$value$suffix',
        semanticFormatterCallback: (value) => '$label ${value.round()}$suffix',
        onChanged: _busy
            ? null
            : (value) => setState(() => update(value.round())),
      ),
    ],
  );

  String _effectLabel(String name) => switch (name) {
    'steady' => '常亮',
    'fade' => '渐变',
    'rainbow' => '彩虹',
    'pulse' => '呼吸',
    _ => '其他',
  };
}
