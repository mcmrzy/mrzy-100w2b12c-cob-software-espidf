import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

enum MeshLightMode { cct, hsl }

enum MeshEffect { steady, fade, rainbow, pulse }

class MeshGatewayAddress {
  const MeshGatewayAddress._(this.uri);

  final Uri uri;

  factory MeshGatewayAddress.parse(String input) {
    final address = input.trim();
    final uri = Uri.tryParse(
      address.contains('://') ? address : 'http://$address',
    );
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        !_isPrivateIpv4(uri.host) ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw const FormatException('请输入局域网 IP 和端口，如 192.168.1.25:8080。');
    }
    return MeshGatewayAddress._(
      Uri(
        scheme: uri.scheme,
        host: uri.host,
        port: uri.hasPort ? uri.port : 8080,
      ),
    );
  }

  static bool _isPrivateIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final octet = int.tryParse(part);
      // Reject alternative IPv4 spellings that system resolvers could interpret differently.
      if (octet == null ||
          octet < 0 ||
          octet > 255 ||
          octet.toString() != part) {
        return false;
      }
      octets.add(octet);
    }
    return octets[0] == 10 ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
        (octets[0] == 192 && octets[1] == 168);
  }
}

class MeshGatewayCode {
  const MeshGatewayCode._(this._value);

  final String _value;

  String get storageValue => _value;

  factory MeshGatewayCode.parse(String input) {
    final code = input.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(code)) {
      throw const FormatException('请输入 32 位十六进制授权码。');
    }
    return MeshGatewayCode._(code);
  }
}

class MeshGatewayIdentity {
  const MeshGatewayIdentity({required this.id, required this.group});

  final String id;
  final int group;

  static bool isValidId(String id) => RegExp(r'^[0-9a-f]{6}$').hasMatch(id);
}

class MeshLightCommand {
  const MeshLightCommand({
    required this.group,
    this.mode = MeshLightMode.cct,
    this.brightness = 10,
    this.cct = 4600,
    this.hue = 218,
    this.saturation = 100,
    this.lightness = 50,
    this.effect = MeshEffect.steady,
    this.periodMs = 5000,
  });

  final int group;
  final MeshLightMode mode;
  final int brightness;
  final int cct;
  final int hue;
  final int saturation;
  final int lightness;
  final MeshEffect effect;
  final int periodMs;

  Map<String, Object> toJson() {
    if (group < 1 ||
        group > 65535 ||
        brightness < 0 ||
        brightness > 100 ||
        cct < 2700 ||
        cct > 6500 ||
        hue < 0 ||
        hue > 359 ||
        saturation < 0 ||
        saturation > 100 ||
        lightness < 0 ||
        lightness > 100 ||
        periodMs < 1000 ||
        periodMs > 30000 ||
        (effect == MeshEffect.rainbow && mode != MeshLightMode.hsl)) {
      throw const FormatException('联控参数超出允许范围。');
    }
    return {
      'group': group,
      'mode': mode.name,
      'brightness': brightness,
      'cct': cct,
      'hue': hue,
      'saturation': saturation,
      'lightness': lightness,
      'effect': effect.name,
      'period_ms': periodMs,
    };
  }
}

class MeshGatewayStatus {
  const MeshGatewayStatus({
    required this.group,
    required this.enabled,
    required this.active,
    required this.channel,
    required this.effect,
    required this.sequence,
  });

  final int group;
  final bool enabled;
  final bool active;
  final int channel;
  final String effect;
  final int sequence;
}

class MeshGatewayReceipt {
  const MeshGatewayReceipt(this.sequence);

  final int sequence;
}

class MeshGatewayException implements Exception {
  const MeshGatewayException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;
}

class MeshGatewayClient {
  MeshGatewayClient({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 4),
  }) : _client = httpClient ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  void close() => _client.close();

  Future<MeshGatewayIdentity> verifyIdentity(
    MeshGatewayAddress address,
    MeshGatewayCode code, {
    MeshGatewayIdentity? expected,
  }) async {
    final random = Random.secure();
    final nonce = List.generate(
      16,
      (_) => random.nextInt(256),
    ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    final payload = await _request(
      address,
      null,
      '/api/mesh/proof',
      query: {'nonce': nonce},
    );
    final id = payload['id'];
    final group = payload['group'];
    final proof = payload['proof'];
    if (id is! String ||
        !MeshGatewayIdentity.isValidId(id) ||
        group is! int ||
        group < 1 ||
        group > 65535 ||
        proof is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(proof) ||
        (expected != null && (expected.id != id || expected.group != group))) {
      throw const MeshGatewayException('无法确认网关身份，请重新搜索。');
    }
    final key = List.generate(
      16,
      (i) => int.parse(code._value.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final digest = Hmac(sha256, key)
        .convert(
          ascii.encode(
            'coblux-mesh-proof:$nonce:$id:$group:${address.uri.host}:${address.uri.port}',
          ),
        )
        .toString();
    var difference = 0;
    for (var i = 0; i < digest.length; ++i) {
      difference |= digest.codeUnitAt(i) ^ proof.codeUnitAt(i);
    }
    if (difference != 0) {
      throw const MeshGatewayException('网关身份验证失败，请检查授权码。');
    }
    return MeshGatewayIdentity(id: id, group: group);
  }

  Future<MeshGatewayStatus> status(
    MeshGatewayAddress address,
    MeshGatewayCode code,
  ) async {
    final payload = await _request(address, code, '/api/mesh/status');
    final group = payload['group'];
    final enabled = payload['enabled'];
    final active = payload['active'];
    final channel = payload['channel'];
    final effect = payload['effect'];
    final sequence = payload['sequence'];
    if (group is! int ||
        group < 1 ||
        group > 65535 ||
        enabled is! bool ||
        active is! bool ||
        channel is! int ||
        effect is! String ||
        sequence is! int) {
      throw const MeshGatewayException('网关状态数据不完整。');
    }
    return MeshGatewayStatus(
      group: group,
      enabled: enabled,
      active: active,
      channel: channel,
      effect: effect,
      sequence: sequence,
    );
  }

  Future<MeshGatewayReceipt> send(
    MeshGatewayAddress address,
    MeshGatewayCode code,
    MeshLightCommand command,
  ) async {
    final payload = await _request(
      address,
      code,
      '/api/mesh/lights',
      body: command.toJson(),
    );
    final sequence = payload['sequence'];
    if (payload['accepted'] != true || sequence is! int) {
      throw const MeshGatewayException('网关未确认受理这条指令。');
    }
    return MeshGatewayReceipt(sequence);
  }

  Future<Map<String, dynamic>> _request(
    MeshGatewayAddress address,
    MeshGatewayCode? code,
    String path, {
    Map<String, Object>? body,
    Map<String, String>? query,
  }) async {
    final request = http.Request(
      body == null ? 'GET' : 'POST',
      address.uri.replace(path: path, queryParameters: query),
    )..followRedirects = false;
    if (code != null) {
      request.headers['authorization'] = 'Bearer ${code._value}';
    }
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on TimeoutException {
      throw const MeshGatewayException('网关响应超时。请检查网关地址和手机 Wi-Fi。');
    } on Exception {
      throw const MeshGatewayException('无法连接。请确认手机与灯具网关在同一局域网。');
    }
    switch (response.statusCode) {
      case 401 || 403:
        throw const MeshGatewayException('网关拒绝访问，请检查授权码和局域网连接。');
      case 404:
        throw const MeshGatewayException(
          '设备未提供对应的 Mesh 接口，请检查固件和端口。',
          statusCode: 404,
        );
      case 409:
        throw const MeshGatewayException('网关当前分组与设定不同，请刷新网关状态。');
      case 429 || 503:
        throw const MeshGatewayException('网关暂时无法受理，请稍后重试。');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MeshGatewayException('网关未受理请求（HTTP ${response.statusCode}）。');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const MeshGatewayException('设备返回了无法识别的 Mesh 响应。');
    }
    if (decoded is! Map<String, dynamic> || decoded['ok'] != true) {
      throw const MeshGatewayException('网关未确认请求。');
    }
    return decoded;
  }
}
