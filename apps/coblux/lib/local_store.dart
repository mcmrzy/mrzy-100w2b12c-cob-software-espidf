import 'brand.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'lamp_color.dart';

/// 角色标签集合（设计稿 §6 决策点 2，采用建议值）。
const defaultRoles = ['主光', '辅光', '轮廓光', '背景光', '自定义'];

/// Language for branded prompts only; business screens retain their own copy.
enum PromptLanguage { zh, en }

/// App 本地预设：一组亮度与色温参数，单灯快捷参数，应用时单条 `set` 原子提交。
class LightPreset {
  const LightPreset({required this.name, required this.bri, required this.cct});
  final String name;
  final int bri;
  final int cct;

  Map<String, dynamic> toJson() => {'name': name, 'bri': bri, 'cct': cct};

  factory LightPreset.fromJson(Map<String, dynamic> json) => LightPreset(
    name: json['name'] is String ? json['name'] as String : '预设',
    bri: ((json['bri'] as num?) ?? 0).clamp(0, 100).toInt(),
    cct: ((json['cct'] as num?) ?? 4000).clamp(2700, 6500).toInt(),
  );
}

/// 已记住的灯具：BLE 断开后保留在列表（设计稿 §3.1）。
/// 协议限制最大连接数与绑定数均为 1，App 同一时刻只连一台。
class KnownDevice {
  const KnownDevice({
    required this.remoteId,
    required this.name,
    required this.sn,
    required this.lastConnectedAt,
    this.role = '',
    this.groupId = '',
    this.lastBri,
    this.lastCct,
    this.lastOn,
    this.lastHsl,
    this.modelId = '',
    this.hardwareRevision = '',
    this.firmwareVersion = '',
    this.deviceId = '',
  });
  final String remoteId;
  final String name;
  final String sn;
  final int lastConnectedAt;
  final String modelId;
  final String hardwareRevision;
  final String firmwareVersion;

  /// 随机产品身份；SN 与 BLE 地址均不能替代此字段或证明归属。
  final String deviceId;

  /// 仅已知产品的完整 SN 可用于旧设备型号兼容展示。
  String get displayModel {
    if (modelId.trim().isNotEmpty) return modelId.trim();
    return RegExp(r'^ME-MY120WY-[0-9A-Fa-f]{12}$').hasMatch(sn)
        ? 'MY-COB-120W-WY'
        : '尚未提供';
  }

  /// 用户分配的角色标签（主光/辅光/轮廓光/背景光/自定义）。
  final String role;

  /// 所属灯组 id；空串表示未分组。
  final String groupId;

  /// 最近一次确认的参数快照，用于离线时展示"上次"。
  final int? lastBri;
  final int? lastCct;
  final bool? lastOn;
  final LampHsl? lastHsl;

  KnownDevice copyWith({
    String? name,
    String? sn,
    int? lastConnectedAt,
    String? role,
    String? groupId,
    String? modelId,
    String? hardwareRevision,
    String? firmwareVersion,
    String? deviceId,
    Object? lastBri = _sentinel,
    Object? lastCct = _sentinel,
    Object? lastOn = _sentinel,
    Object? lastHsl = _sentinel,
  }) => KnownDevice(
    remoteId: remoteId,
    name: name ?? this.name,
    sn: sn ?? this.sn,
    lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    role: role ?? this.role,
    groupId: groupId ?? this.groupId,
    modelId: modelId ?? this.modelId,
    hardwareRevision: hardwareRevision ?? this.hardwareRevision,
    firmwareVersion: firmwareVersion ?? this.firmwareVersion,
    deviceId: deviceId ?? this.deviceId,
    lastBri: lastBri == _sentinel ? this.lastBri : lastBri as int?,
    lastCct: lastCct == _sentinel ? this.lastCct : lastCct as int?,
    lastOn: lastOn == _sentinel ? this.lastOn : lastOn as bool?,
    lastHsl: lastHsl == _sentinel ? this.lastHsl : lastHsl as LampHsl?,
  );

  Map<String, dynamic> toJson() => {
    'remoteId': remoteId,
    'name': name,
    'sn': sn,
    'lastConnectedAt': lastConnectedAt,
    'role': role,
    'groupId': groupId,
    'modelId': modelId,
    'hardwareRevision': hardwareRevision,
    'firmwareVersion': firmwareVersion,
    'deviceId': deviceId,
    'lastBri': lastBri,
    'lastCct': lastCct,
    'lastOn': lastOn,
    if (lastHsl != null) 'lastHsl': lastHsl!.toJson(),
  };

  factory KnownDevice.fromJson(Map<String, dynamic> json) => KnownDevice(
    remoteId: json['remoteId'] is String ? json['remoteId'] as String : '',
    name: json['name'] is String ? json['name'] as String : AppBrand.lampName,
    sn: json['sn'] is String ? json['sn'] as String : '',
    lastConnectedAt: ((json['lastConnectedAt'] as num?) ?? 0).toInt(),
    role: json['role'] is String ? json['role'] as String : '',
    groupId: json['groupId'] is String ? json['groupId'] as String : '',
    modelId: json['modelId'] is String ? json['modelId'] as String : '',
    hardwareRevision: json['hardwareRevision'] is String
        ? json['hardwareRevision'] as String
        : '',
    firmwareVersion: json['firmwareVersion'] is String
        ? json['firmwareVersion'] as String
        : '',
    deviceId: json['deviceId'] is String ? json['deviceId'] as String : '',
    lastBri: (json['lastBri'] as num?)?.toInt(),
    lastCct: (json['lastCct'] as num?)?.toInt(),
    lastOn: json['lastOn'] is bool ? json['lastOn'] as bool : null,
    lastHsl: LampHsl.fromState(json['lastHsl']),
  );
}

/// 灯组：按用途由用户分配（不假装灯具能自动识别主光）。
class LampGroup {
  const LampGroup({required this.id, required this.name});
  final String id;
  final String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  factory LampGroup.fromJson(Map<String, dynamic> json) => LampGroup(
    id: json['id'] is String ? json['id'] as String : '',
    name: json['name'] is String ? json['name'] as String : '灯组',
  );
}

/// 方案条目：单盏灯具的独立参数（不存组平均值）。
class SceneEntry {
  const SceneEntry({
    required this.remoteId,
    required this.bri,
    required this.cct,
    required this.on,
    this.hsl,
  });
  final String remoteId;
  final int bri;
  final int cct;
  final bool on;
  final LampHsl? hsl;

  Map<String, dynamic> get controlPatch => {
    'bri': on ? bri : 0,
    if (hsl case final color?) 'hsl': color.toJson() else 'cct': cct,
  };

  Map<String, dynamic> toJson() => {
    'remoteId': remoteId,
    'bri': bri,
    'cct': cct,
    'on': on,
    if (hsl != null) 'hsl': hsl!.toJson(),
  };

  factory SceneEntry.fromJson(Map<String, dynamic> json) => SceneEntry(
    remoteId: json['remoteId'] is String ? json['remoteId'] as String : '',
    bri: ((json['bri'] as num?) ?? 0).clamp(0, 100).toInt(),
    cct: ((json['cct'] as num?) ?? 4000).clamp(2700, 6500).toInt(),
    on: json['on'] is bool ? json['on'] as bool : true,
    hsl: LampHsl.fromState(json['hsl']),
  );
}

/// 布光方案：保存各灯独立参数、备注与版本时间；云同步属阶段 C。
class Scene {
  const Scene({
    required this.id,
    required this.name,
    required this.entries,
    required this.updatedAt,
    this.note = '',
  });
  final String id;
  final String name;
  final List<SceneEntry> entries;
  final int updatedAt;
  final String note;

  Scene copyWith({String? name, String? note, List<SceneEntry>? entries}) =>
      Scene(
        id: id,
        name: name ?? this.name,
        entries: entries ?? this.entries,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        note: note ?? this.note,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'entries': [for (final entry in entries) entry.toJson()],
    'updatedAt': updatedAt,
    'note': note,
  };

  factory Scene.fromJson(Map<String, dynamic> json) => Scene(
    id: json['id'] is String ? json['id'] as String : '',
    name: json['name'] is String ? json['name'] as String : '方案',
    entries: ((json['entries'] as List?) ?? const [])
        .whereType<Map>()
        .map((item) => SceneEntry.fromJson(item.cast<String, dynamic>()))
        .toList(),
    updatedAt: ((json['updatedAt'] as num?) ?? 0).toInt(),
    note: json['note'] is String ? json['note'] as String : '',
  );
}

/// App 本地数据与偏好：主题、拍摄深色、工作室、预设、灯组、已记住设备与方案。
class AppStore extends ChangeNotifier {
  AppStore();

  /// 同步构造（预览与测试用），不触发持久化读取。
  AppStore.seeded({
    ThemeMode? themeMode,
    PromptLanguage? promptLanguage,
    bool? shootingDark,
    String? studioName,
    List<LightPreset>? presets,
    List<LampGroup>? groups,
    List<KnownDevice>? devices,
    List<Scene>? scenes,
  }) {
    if (themeMode != null) _themeMode = themeMode;
    if (promptLanguage != null) _promptLanguage = promptLanguage;
    if (shootingDark != null) _shootingDark = shootingDark;
    if (studioName != null) _studioName = studioName;
    if (presets != null) _presets = List.of(presets);
    if (groups != null) _groups = List.of(groups);
    if (devices != null) _devices = List.of(devices);
    if (scenes != null) _scenes = List.of(scenes);
  }

  static const maxPresets = 6;
  static const _persistedKeys = [
    'themeMode',
    'promptLanguage',
    'presets',
    'devices',
    'shootingDark',
    'studioName',
    'groups',
    'scenes',
  ];

  ThemeMode _themeMode = ThemeMode.light;
  PromptLanguage _promptLanguage = PromptLanguage.zh;
  bool _shootingDark = false;
  String _studioName = '我的工作室';
  List<LightPreset> _presets = [];
  List<LampGroup> _groups = [];
  List<KnownDevice> _devices = [];
  List<Scene> _scenes = [];
  bool _loaded = false;

  ThemeMode get themeMode => _themeMode;
  PromptLanguage get promptLanguage => _promptLanguage;
  bool get shootingDark => _shootingDark;
  String get studioName => _studioName;
  List<LightPreset> get presets => List.unmodifiable(_presets);
  List<LampGroup> get groups => List.unmodifiable(_groups);
  List<KnownDevice> get devices => List.unmodifiable(_devices);
  List<Scene> get scenes => List.unmodifiable(_scenes);
  bool get loaded => _loaded;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _promptLanguage = prefs.getString('promptLanguage') == 'en'
          ? PromptLanguage.en
          : PromptLanguage.zh;
      if (prefs.containsKey('themeMode')) {
        final name = prefs.getString('themeMode');
        _themeMode = ThemeMode.values.firstWhere(
          (mode) => mode.name == name,
          orElse: () => ThemeMode.light,
        );
      }
      _shootingDark = prefs.getBool('shootingDark') ?? _shootingDark;
      _studioName = prefs.getString('studioName') ?? _studioName;
      _presets = _decodeList(
        prefs.getStringList('presets'),
        LightPreset.fromJson,
      );
      _groups = _decodeList(prefs.getStringList('groups'), LampGroup.fromJson);
      _devices = _decodeList(
        prefs.getStringList('devices'),
        KnownDevice.fromJson,
      );
      _scenes = _decodeList(prefs.getStringList('scenes'), Scene.fromJson);
    } catch (_) {
      // 存储不可用（如测试环境）时保持默认值，不阻塞界面。
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  List<T> _decodeList<T>(
    List<String>? raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw == null) return [];
    final items = <T>[];
    for (final item in raw) {
      try {
        final value = jsonDecode(item);
        if (value is Map<String, dynamic>) items.add(fromJson(value));
      } catch (_) {
        // 单条损坏时跳过，不影响其余数据。
      }
    }
    return items;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('themeMode', _themeMode.name);
      await prefs.setString('promptLanguage', _promptLanguage.name);
      await prefs.setBool('shootingDark', _shootingDark);
      await prefs.setString('studioName', _studioName);
      await prefs.setStringList('presets', [
        for (final preset in _presets) jsonEncode(preset.toJson()),
      ]);
      await prefs.setStringList('groups', [
        for (final group in _groups) jsonEncode(group.toJson()),
      ]);
      await prefs.setStringList('devices', [
        for (final device in _devices) jsonEncode(device.toJson()),
      ]);
      await prefs.setStringList('scenes', [
        for (final scene in _scenes) jsonEncode(scene.toJson()),
      ]);
    } catch (_) {
      // 持久化失败不影响本次会话内的使用。
    }
  }

  void setThemeMode(ThemeMode mode) {
    if (mode == _themeMode) return;
    _themeMode = mode;
    notifyListeners();
    unawaited(_persist());
  }

  void setPromptLanguage(PromptLanguage language) {
    if (language == _promptLanguage) return;
    _promptLanguage = language;
    notifyListeners();
    unawaited(_persist());
  }

  void setShootingDark(bool value) {
    if (value == _shootingDark) return;
    _shootingDark = value;
    notifyListeners();
    unawaited(_persist());
  }

  void setStudioName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _studioName) return;
    _studioName = trimmed;
    notifyListeners();
    unawaited(_persist());
  }

  // ---- 预设（单灯快捷参数） ----

  bool addPreset(String name, int bri, int cct) {
    if (_presets.length >= maxPresets) return false;
    final trimmed = name.trim();
    _presets.add(
      LightPreset(
        name: trimmed.isEmpty ? '预设 ${_presets.length + 1}' : trimmed,
        bri: bri.clamp(0, 100),
        cct: cct.clamp(2700, 6500),
      ),
    );
    notifyListeners();
    unawaited(_persist());
    return true;
  }

  void renamePreset(int index, String name) {
    if (index < 0 || index >= _presets.length) return;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _presets[index] = LightPreset(
      name: trimmed,
      bri: _presets[index].bri,
      cct: _presets[index].cct,
    );
    notifyListeners();
    unawaited(_persist());
  }

  void removePreset(int index) {
    if (index < 0 || index >= _presets.length) return;
    _presets.removeAt(index);
    notifyListeners();
    unawaited(_persist());
  }

  // ---- 灯具 ----

  KnownDevice? deviceByRemoteId(String remoteId) {
    for (final device in _devices) {
      if (device.remoteId == remoteId) return device;
    }
    return null;
  }

  void rememberDevice({
    required String remoteId,
    required String advName,
    required String sn,
    String role = '',
    String groupId = '',
    String modelId = '',
    String hardwareRevision = '',
    String firmwareVersion = '',
    String deviceId = '',
  }) {
    if (remoteId.isEmpty) return;
    final existing = deviceByRemoteId(remoteId);
    _devices.removeWhere((device) => device.remoteId == remoteId);
    _devices.insert(
      0,
      KnownDevice(
        remoteId: remoteId,
        name: existing?.name ?? (advName.isEmpty ? AppBrand.lampName : advName),
        sn: sn.isNotEmpty ? sn : existing?.sn ?? '',
        lastConnectedAt: DateTime.now().millisecondsSinceEpoch,
        role: role.isNotEmpty ? role : existing?.role ?? '',
        groupId: groupId.isNotEmpty ? groupId : existing?.groupId ?? '',
        modelId: modelId.trim().isNotEmpty
            ? modelId.trim()
            : existing?.modelId ?? '',
        hardwareRevision: hardwareRevision.trim().isNotEmpty
            ? hardwareRevision.trim()
            : existing?.hardwareRevision ?? '',
        firmwareVersion: firmwareVersion.trim().isNotEmpty
            ? firmwareVersion.trim()
            : existing?.firmwareVersion ?? '',
        deviceId: deviceId.trim().isNotEmpty
            ? deviceId.trim()
            : existing?.deviceId ?? '',
        lastBri: existing?.lastBri,
        lastCct: existing?.lastCct,
        lastOn: existing?.lastOn,
        lastHsl: existing?.lastHsl,
      ),
    );
    notifyListeners();
    unawaited(_persist());
  }

  void renameDevice(String remoteId, String alias) {
    _mutateDevice(remoteId, (device) => device.copyWith(name: alias.trim()));
  }

  void setDeviceRole(String remoteId, String role) {
    _mutateDevice(remoteId, (device) => device.copyWith(role: role));
  }

  void setDeviceGroup(String remoteId, String groupId) {
    _mutateDevice(remoteId, (device) => device.copyWith(groupId: groupId));
  }

  /// 记录最近一次确认参数（断开或应用后调用），供离线卡片展示"上次"。
  void updateDeviceParams(
    String remoteId, {
    required int? bri,
    required int? cct,
    required bool? on,
    Object? hsl = _sentinel,
  }) {
    _mutateDevice(
      remoteId,
      (device) =>
          device.copyWith(lastBri: bri, lastCct: cct, lastOn: on, lastHsl: hsl),
    );
  }

  void forgetDevice(String remoteId) {
    _devices.removeWhere((device) => device.remoteId == remoteId);
    notifyListeners();
    unawaited(_persist());
  }

  void _mutateDevice(String remoteId, KnownDevice Function(KnownDevice) fn) {
    final index = _devices.indexWhere((device) => device.remoteId == remoteId);
    if (index < 0) return;
    _devices[index] = fn(_devices[index]);
    notifyListeners();
    unawaited(_persist());
  }

  // ---- 灯组 ----

  String addGroup(String name) {
    final trimmed = name.trim();
    final id = 'g${DateTime.now().millisecondsSinceEpoch}';
    _groups.add(LampGroup(id: id, name: trimmed.isEmpty ? '灯组' : trimmed));
    notifyListeners();
    unawaited(_persist());
    return id;
  }

  void renameGroup(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final index = _groups.indexWhere((group) => group.id == id);
    if (index < 0) return;
    _groups[index] = LampGroup(id: id, name: trimmed);
    notifyListeners();
    unawaited(_persist());
  }

  void removeGroup(String id) {
    _groups.removeWhere((group) => group.id == id);
    for (var i = 0; i < _devices.length; i++) {
      if (_devices[i].groupId == id) {
        _devices[i] = _devices[i].copyWith(groupId: '');
      }
    }
    notifyListeners();
    unawaited(_persist());
  }

  // ---- 布光方案 ----

  /// 保存或按 id 覆盖方案（并发编辑的版本冲突在阶段 C 云同步时处理）。
  void saveScene(Scene scene) {
    final index = _scenes.indexWhere((item) => item.id == scene.id);
    if (index >= 0) {
      _scenes[index] = scene;
    } else {
      _scenes.insert(0, scene);
    }
    notifyListeners();
    unawaited(_persist());
  }

  void removeScene(String id) {
    _scenes.removeWhere((scene) => scene.id == id);
    notifyListeners();
    unawaited(_persist());
  }

  /// 测试辅助：清空持久化键，避免用例间串扰。
  static Future<void> resetPersisted() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in _persistedKeys) {
        await prefs.remove(key);
      }
    } catch (_) {
      // 忽略存储不可用。
    }
  }
}

const _sentinel = Object();
