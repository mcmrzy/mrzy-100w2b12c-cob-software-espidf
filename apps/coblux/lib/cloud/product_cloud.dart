import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

abstract class SessionVault {
  const SessionVault();
  Future<Map<String, dynamic>?> read();
  Future<void> write(Map<String, dynamic> session);
  Future<void> clear();
  Future<Map<String, dynamic>?> readDeletion() async => null;
  Future<void> writeDeletion(Map<String, dynamic> value) async {}
}

class MemorySessionVault extends SessionVault {
  Map<String, dynamic>? _value;
  Map<String, dynamic>? _deletion;
  @override
  Future<Map<String, dynamic>?> readDeletion() async => _deletion;
  @override
  Future<void> writeDeletion(Map<String, dynamic> value) async {
    _deletion = Map.of(value);
  }

  @override
  Future<Map<String, dynamic>?> read() async =>
      _value == null ? null : Map.of(_value!);
  @override
  Future<void> write(Map<String, dynamic> session) async {
    _value = Map.of(session);
  }

  @override
  Future<void> clear() async {
    _value = null;
  }
}

class SecureSessionVault extends SessionVault {
  const SecureSessionVault();
  static const storage = FlutterSecureStorage();
  static const key = 'coblux.product.session.v1';
  @override
  Future<Map<String, dynamic>?> read() async {
    final value = await storage.read(key: key);
    return value == null
        ? null
        : (jsonDecode(value) as Map).cast<String, dynamic>();
  }

  @override
  Future<void> write(Map<String, dynamic> session) =>
      storage.write(key: key, value: jsonEncode(session));
  @override
  Future<void> clear() => storage.delete(key: key);
  @override
  Future<Map<String, dynamic>?> readDeletion() async {
    final value = await storage.read(key: '$key.deletion');
    return value == null
        ? null
        : (jsonDecode(value) as Map).cast<String, dynamic>();
  }

  @override
  Future<void> writeDeletion(Map<String, dynamic> value) =>
      storage.write(key: '$key.deletion', value: jsonEncode(value));
}

class CloudException implements Exception {
  const CloudException(this.code, this.message, [this.status = 0]);
  final String code;
  final String message;
  final int status;
  @override
  String toString() => message;
}

class ProductCloud extends ChangeNotifier {
  ProductCloud({
    http.Client? client,
    SessionVault? vault,
    String endpoint = const String.fromEnvironment('PRODUCT_API_URL'),
    this.allowLocal = const bool.fromEnvironment('PRODUCT_ALLOW_LOCAL'),
    bool? debugMode,
  }) : _client = client ?? http.Client(),
       vault =
           vault ??
           (kIsWeb ? MemorySessionVault() : const SecureSessionVault()),
       debugMode = debugMode ?? kDebugMode {
    configure(endpoint);
  }
  final http.Client _client;
  final SessionVault vault;
  final bool allowLocal;
  final bool debugMode;
  String endpoint = '';
  Map<String, dynamic>? _session;
  Future<void>? _refreshing;
  String? workspaceId;
  Map<String, dynamic>? deletion;
  bool _disposed = false;
  int _contextGeneration = 0;
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  bool get configured => endpoint.isNotEmpty;
  bool get authenticated =>
      (_session?['access_token'] as String?)?.isNotEmpty == true;
  Map<String, dynamic>? get user =>
      (_session?['user'] as Map?)?.cast<String, dynamic>();
  String? get sessionId => _session?['session_id'] as String?;
  Map<String, dynamic> get pending =>
      (_session?['_pending'] as Map?)?.cast<String, dynamic>() ?? {};
  Future<void> rememberPending(String key, dynamic value) async {
    if (_session == null) return;
    _session!['_pending'] = {...pending, key: value};
    await vault.write(_session!);
    notifyListeners();
  }

  void configure(String value) {
    final clean = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (clean.isNotEmpty) {
      final uri = Uri.tryParse(clean);
      final local =
          uri != null &&
          ['127.0.0.1', 'localhost', '10.0.2.2'].contains(uri.host);
      if (uri == null ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          (uri.scheme != 'https' &&
              !(uri.scheme == 'http' && local && debugMode && allowLocal))) {
        throw ArgumentError('服务地址需使用 HTTPS；本地 HTTP 仅限明确启用的调试环境');
      }
    }
    if (endpoint != clean) {
      _contextGeneration++;
      endpoint = clean;
      _session = null;
      workspaceId = null;
      deletion = null;
      notifyListeners();
    }
  }

  Future<void> restore() async {
    if (!configured) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = prefs.getString('productApiUrl');
        if (saved != null) configure(saved);
      } catch (_) {}
    }
    if (!configured) return;
    try {
      final stored = await vault.read();
      if (stored?['_endpoint'] == endpoint) {
        _session = stored;
        workspaceId = stored?['_workspaceId'] as String?;
      }
      final savedDeletion = await vault.readDeletion();
      if (savedDeletion?['_endpoint'] == endpoint) deletion = savedDeletion;
    } catch (_) {
      try {
        await vault.clear();
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> setEndpoint(String value) async {
    configure(value);
    await clearSession();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('productApiUrl', endpoint);
  }

  Future<void> refreshAccount() async {
    final value = await request('GET', '/account');
    if (_session != null) await _save({..._session!, 'user': value});
  }

  Future<void> _save(Map<String, dynamic> session) async {
    final oldId = user?['id'];
    final oldPending = pending;
    _session = {...session, '_endpoint': endpoint};
    if (oldId == user?['id']) {
      _session!['_pending'] = oldPending;
      _session!['_workspaceId'] = workspaceId;
    }
    if (oldId != user?['id']) {
      workspaceId = null;
      _contextGeneration++;
    }
    await vault.write(_session!);
    notifyListeners();
  }

  Future<void> clearSession() async {
    _contextGeneration++;
    _session = null;
    workspaceId = null;
    await vault.clear();
    notifyListeners();
  }

  Future<dynamic> request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool authenticated = true,
  }) async {
    if (!configured) {
      throw const CloudException('UNCONFIGURED', '请先设置服务地址，附近控制仍可使用');
    }
    if (authenticated && !this.authenticated) {
      throw const CloudException('LOGIN_REQUIRED', '请先登录账号');
    }
    final token = _session?['access_token'];
    try {
      return await _send(
        method,
        path,
        body,
        authenticated ? 'Bearer $token' : null,
      );
    } on CloudException catch (error) {
      if (error.status != 401 || !authenticated) rethrow;
      if (_session?['access_token'] == token) {
        _refreshing ??= _refresh();
        try {
          await _refreshing;
        } finally {
          _refreshing = null;
        }
      }
      if (!this.authenticated) {
        throw const CloudException('LOGIN_REQUIRED', '登录已过期，请重新登录');
      }
      return _send(method, path, body, 'Bearer ${_session!['access_token']}');
    }
  }

  Future<dynamic> _send(
    String method,
    String path,
    Map<String, dynamic>? body,
    String? authorization,
  ) async {
    final base = endpoint.endsWith('/v1') ? endpoint : '$endpoint/v1';
    final request = http.Request(method, Uri.parse('$base$path'));
    request.headers['content-type'] = 'application/json';
    if (authorization != null) request.headers['authorization'] = authorization;
    if (body != null) request.body = jsonEncode(body);
    final requestEndpoint = endpoint;
    final requestUser = user?['id'];
    final requestGeneration = _contextGeneration;
    http.Response response;
    try {
      response = await (() async => http.Response.fromStream(
        await _client.send(request),
      ))().timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const CloudException('NETWORK_UNKNOWN', '网络连接未完成；写操作请查询结果后再决定是否重试');
    }
    if (endpoint != requestEndpoint ||
        user?['id'] != requestUser ||
        requestGeneration != _contextGeneration) {
      throw const CloudException('CONTEXT_CHANGED', '账号或服务已切换，已忽略旧请求结果');
    }
    dynamic json;
    try {
      json = jsonDecode(response.body);
    } catch (_) {
      throw CloudException('INVALID_RESPONSE', '服务响应无法读取', response.statusCode);
    }
    if (json is! Map || json['ok'] != true || response.statusCode >= 400) {
      final error = json is Map ? json['error'] : null;
      throw CloudException(
        error is Map
            ? '${error['code'] ?? 'REQUEST_FAILED'}'
            : 'REQUEST_FAILED',
        error is Map
            ? readableError('${error['code']}', '${error['message'] ?? '请求失败'}')
            : '请求失败',
        response.statusCode,
      );
    }
    return json['data'];
  }

  Future<void> _refresh() async {
    final refresh = _session?['refresh_token'];
    if (refresh == null) {
      await clearSession();
      return;
    }
    try {
      await _save(
        (await _send('POST', '/auth/refresh', {'refresh_token': refresh}, null)
                as Map)
            .cast<String, dynamic>(),
      );
    } on CloudException catch (e) {
      if (e.status == 401 || e.status == 403) await clearSession();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> challenge(
    String contact,
    String purpose, {
    String kind = 'phone',
  }) async =>
      (await request(
                'POST',
                '/auth/challenges',
                authenticated: false,
                body: {
                  'contact': contact.trim(),
                  'kind': kind,
                  'purpose': purpose,
                },
              )
              as Map)
          .cast<String, dynamic>();
  Future<void> login(String challengeId, String code) async => _save(
    (await request(
              'POST',
              '/auth/login',
              authenticated: false,
              body: {'challenge_id': challengeId, 'code': code},
            )
            as Map)
        .cast<String, dynamic>(),
  );
  Future<void> register(
    String challengeId,
    String code,
    String nickname, {
    required bool termsAccepted,
    String? termsVersion,
  }) async {
    if (!termsAccepted) throw ArgumentError('请阅读并主动同意服务条款与隐私政策');
    await _save(
      (await request(
                'POST',
                '/auth/register',
                authenticated: false,
                body: {
                  'challenge_id': challengeId,
                  'code': code,
                  'nickname': nickname,
                  'terms_accepted': true,
                  'accepted_terms_version': ?termsVersion,
                },
              )
              as Map)
          .cast<String, dynamic>(),
    );
  }

  Future<void> logout() async {
    try {
      if (authenticated) await request('POST', '/auth/logout');
    } finally {
      await clearSession();
    }
  }

  void selectWorkspace(String id) {
    _contextGeneration++;
    workspaceId = id;
    if (_session != null) {
      _session!['_workspaceId'] = id;
      unawaited(vault.write(Map.of(_session!)).catchError((Object _) {}));
    }
    notifyListeners();
  }

  static String readableError(String code, String fallback) =>
      {
        'FORBIDDEN': '你没有此操作的权限，请联系工作室所有者',
        'NOT_FOUND': '记录不存在或已不可访问，请刷新列表',
        'OTP_INVALID': '验证码不正确，请核对后重试',
        'OTP_EXPIRED': '验证码已过期，请重新获取',
        'CODE_INVALID': '验证码不正确，请核对后重试',
        'CODE_EXPIRED': '验证码已过期，请重新获取',
        'CODE_LOCKED': '验证码错误次数过多，请重新获取并稍后重试',
        'CODE_USED': '验证码已使用，请重新获取',
        'CHALLENGE_PURPOSE': '验证码与当前操作不匹配，请重新获取',
        'AUTH_FAILED': '账号或验证码无法验证，请核对后重试',
        'UNAUTHORIZED': '登录已失效，请重新登录',
        'SESSION_REUSED': '登录凭据已失效，请重新验证身份',
        'INVALID_CONTACT': '手机号或邮箱格式不正确，请核对后重试',
        'CONTACT_UNAVAILABLE': '此联系方式无法用于变更，请换一个联系方式',
        'TERMS_CHANGED': '服务条款已更新，请重新阅读并确认',
        'TERMS_REQUIRED': '请先主动同意服务条款与隐私政策',
        'LEGAL_NOT_CONFIGURED': '服务条款尚未配置，暂时不能创建账号',
        'OTP_NOT_CONFIGURED': '验证码服务尚未配置，请联系产品服务人员',
        'RATE_LIMIT': '操作过于频繁，请稍后重试',
        'REVISION_CONFLICT': '云方案已有新版本。保留本机草稿，刷新后再另存或合并',
        'CONFLICT': '记录已改变，请刷新后重新核对',
        'STATE_CHANGED': '灯具实际参数已改变，请先读取现场状态',
        'DEVICE_OFFLINE': '灯具未在线，附近控制仍可使用',
        'EPOCH_PENDING': '等待灯具权限同步，完成后可操作',
        'DEVICE_PENDING': '灯具离线或权限尚未同步，请连接灯具并刷新状态',
        'CLAIM_EXPIRED': '绑定请求已过期，请在灯具旁重新开始绑定',
        'CLAIM_CONFLICT': '灯具归属已改变，请刷新并核对绑定结果',
        'DEVICE_OWNED': '这盏灯已有账号归属，请由原所有者转让或解绑',
        'FIRMWARE_INCOMPATIBLE': '升级包与灯具型号、硬件或当前版本不兼容，未开始升级',
        'OTA_ACTIVE': '灯具已有升级任务，请先查看并等待当前任务完成',
        'CANNOT_CANCEL': '升级已进入不能取消的阶段，请保持供电',
        'OTA_AUTHORIZATION_CHANGED': '灯具权限已改变，升级任务需要重新核对',
        'OTA_STATE_INVALID': '设备任务状态仍待核对，请刷新任务进度',
        'OTA_CONFIRMATION_INVALID': '设备版本或自检结果尚未确认，不能视为升级成功',
        'TRANSFER_ACTIVE': '已有设备转让正在进行，请查询迁移进度',
        'TRANSFER_EXPIRED': '转让邀请已过期，请联系原所有者重新发起',
        'TRANSFER_TARGET_INVALID': '接收账号不可用，请核对联系方式',
        'INVITE_INVALID': '邀请无效、已使用或已过期，请联系工作室管理员',
        'ALREADY_MEMBER': '你已经是该工作室的成员，请刷新工作室列表',
        'REAUTH_REQUIRED': '请重新用当前联系方式验证身份',
      }[code] ??
      fallback;

  Future<void> deleteAccount(String challengeId, String code) async {
    deletion =
        (await request(
                  'POST',
                  '/account/delete',
                  body: {'challenge_id': challengeId, 'code': code},
                )
                as Map)
            .cast<String, dynamic>();
    deletion!['_endpoint'] = endpoint;
    await vault.writeDeletion(deletion!);
    await clearSession();
  }

  Future<dynamic> deletionStatus() {
    final receipt = deletion?['deletion_receipt'];
    if (receipt == null) throw const CloudException('NO_RECEIPT', '没有注销查询凭据');
    return _send('GET', '/account/deletion-status', null, 'Deletion $receipt');
  }

  static String id(String value) => Uri.encodeComponent(value);
  @override
  void dispose() {
    _disposed = true;
    _client.close();
    super.dispose();
  }
}

class CloudScope extends InheritedNotifier<ProductCloud> {
  const CloudScope({
    super.key,
    required ProductCloud cloud,
    required super.child,
  }) : super(notifier: cloud);
  static ProductCloud? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CloudScope>()?.notifier;
  static final ProductCloud _unconfigured = ProductCloud(
    endpoint: '',
    vault: MemorySessionVault(),
  );
  static ProductCloud of(BuildContext context) =>
      maybeOf(context) ?? _unconfigured;
}
