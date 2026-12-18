import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'mesh_gateway.dart';

class MeshGatewayCandidate {
  const MeshGatewayCandidate({
    required this.address,
    required this.name,
    this.identity,
  });

  final MeshGatewayAddress address;
  final String name;
  final MeshGatewayIdentity? identity;

  static MeshGatewayCandidate? fromDiscovery(Map<Object?, Object?> result) {
    final address = result['address'];
    final port = result['port'];
    final id = result['id'];
    final group = result['group'];
    if (address is! String ||
        port != 8080 ||
        id is! String ||
        group is! int ||
        group < 1 ||
        group > 65535) {
      return null;
    }
    final normalized = id.toLowerCase();
    final name = result['name'];
    if (!MeshGatewayIdentity.isValidId(normalized) ||
        name is! String ||
        name.toLowerCase() != 'coblux-$normalized') {
      return null;
    }
    try {
      return MeshGatewayCandidate(
        address: MeshGatewayAddress.parse('$address:$port'),
        name: 'CobLux-$normalized',
        identity: MeshGatewayIdentity(id: normalized, group: group),
      );
    } on FormatException {
      return null;
    }
  }
}

Future<List<MeshGatewayCandidate>> discoverMeshGateways() async {
  const channel = MethodChannel('coblux/mesh-discovery');
  final raw = await channel
      .invokeListMethod<Object?>('discover')
      .timeout(const Duration(seconds: 5));
  final found = <String, MeshGatewayCandidate>{};
  for (final item in (raw ?? []).whereType<Map<Object?, Object?>>()) {
    final gateway = MeshGatewayCandidate.fromDiscovery(item);
    if (gateway != null) {
      final identity = gateway.identity!;
      found['${identity.id}:${identity.group}:${gateway.address.uri}'] =
          gateway;
    }
  }
  return found.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

class MeshPairedGateway {
  const MeshPairedGateway({
    required this.address,
    required this.identity,
    required this.code,
  });

  final MeshGatewayAddress address;
  final MeshGatewayIdentity identity;
  final MeshGatewayCode code;

  MeshGatewayCandidate get candidate => MeshGatewayCandidate(
    address: address,
    name: 'CobLux-${identity.id}',
    identity: identity,
  );
}

abstract class MeshGatewayPairingStore {
  const MeshGatewayPairingStore();

  Future<MeshPairedGateway?> last();
  Future<MeshGatewayCode?> codeFor(MeshGatewayIdentity identity);
  Future<void> remember(MeshPairedGateway gateway);
}

class SecureMeshGatewayPairingStore extends MeshGatewayPairingStore {
  const SecureMeshGatewayPairingStore();

  static const _storage = FlutterSecureStorage();
  static const _lastKey = 'coblux.mesh.recent.v1';
  static String _key(MeshGatewayIdentity identity) =>
      'coblux.mesh.code.v1.${identity.id}.${identity.group}';

  @override
  Future<MeshGatewayCode?> codeFor(MeshGatewayIdentity identity) async {
    final stored = await _storage.read(key: _key(identity));
    if (stored == null) return null;
    try {
      return MeshGatewayCode.parse(stored);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<MeshPairedGateway?> last() async {
    final stored = await _storage.read(key: _lastKey);
    if (stored == null) return null;
    try {
      final fields = jsonDecode(stored);
      if (fields is! Map<String, dynamic>) return null;
      final id = fields['id'];
      final group = fields['group'];
      final address = fields['address'];
      if (id is! String ||
          !MeshGatewayIdentity.isValidId(id) ||
          group is! int ||
          group < 1 ||
          group > 65535 ||
          address is! String) {
        return null;
      }
      final identity = MeshGatewayIdentity(id: id, group: group);
      final code = await codeFor(identity);
      if (code == null) return null;
      return MeshPairedGateway(
        address: MeshGatewayAddress.parse(address),
        identity: identity,
        code: code,
      );
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> remember(MeshPairedGateway gateway) async {
    await _storage.write(
      key: _key(gateway.identity),
      value: gateway.code.storageValue,
    );
    await _storage.write(
      key: _lastKey,
      value: jsonEncode({
        'id': gateway.identity.id,
        'group': gateway.identity.group,
        'address': gateway.address.uri.toString(),
      }),
    );
  }
}
