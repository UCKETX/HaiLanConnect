import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

import '../models/console_log.dart';
import '../models/economy_models.dart';
import '../models/luckperms_models.dart';
import '../models/player_models.dart';
import '../models/server_profile.dart';
import '../models/system_metrics.dart';
import 'tls_http_client.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class BridgeApiClient {
  final ServerProfile profile;
  final Duration timeout;

  const BridgeApiClient(
    this.profile, {
    this.timeout = const Duration(seconds: 12),
  });

  Map<String, String> get _headers => {
        'Authorization': 'Bearer ${profile.token}',
        'Content-Type': 'application/json; charset=UTF-8',
        'Accept': 'application/json',
      };

  Uri _uri(String path, [Map<String, String>? query]) {
    return Uri(
      scheme: profile.useTls ? 'https' : 'http',
      host: profile.host,
      port: profile.port,
      path: path,
      queryParameters: query,
    );
  }

  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    UntrustedCertificateException? certError;
    final client = createPinnedIoClient(
      profile,
      timeout: timeout,
      onUntrustedCert: (err) => certError = err,
    );
    try {
      final resp = await client.get(_uri(path, query), headers: _headers).timeout(timeout);
      return _decodeResponse(resp);
    } on TimeoutException {
      throw const ApiException(408, '请求超时，请检查服务器地址、端口及防火墙设置');
    } on ApiException {
      rethrow;
    } catch (e) {
      if (certError != null) {
        throw certError!;
      }
      throw ApiException(0, '网络连接失败: $e');
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> _postEnvelope(String path, Map<String, dynamic> body) async {
    UntrustedCertificateException? certError;
    final client = createPinnedIoClient(
      profile,
      timeout: timeout,
      onUntrustedCert: (err) => certError = err,
    );
    try {
      final resp = await client
          .post(
            _uri(path),
            headers: _headers,
            body: jsonEncode(body),
          )
          .timeout(timeout);
      return _decodeEnvelope(resp);
    } on TimeoutException {
      throw const ApiException(408, '请求超时，请检查服务器是否在线');
    } on ApiException {
      rethrow;
    } catch (e) {
      if (certError != null) {
        throw certError!;
      }
      throw ApiException(0, '网络连接失败: $e');
    } finally {
      client.close();
    }
  }

  Map<String, dynamic> _decodeEnvelope(http.Response resp) {
    final bodyText = utf8.decode(resp.bodyBytes);
    Map<String, dynamic> envelope;
    try {
      final decoded = jsonDecode(bodyText);
      if (decoded is Map<String, dynamic>) {
        envelope = decoded;
      } else {
        throw const FormatException('Not an object');
      }
    } catch (_) {
      throw ApiException(resp.statusCode, '服务端返回格式异常 (HTTP ${resp.statusCode})');
    }

    final ok = envelope['ok'] == true;
    final code = (envelope['code'] is num) ? (envelope['code'] as num).toInt() : resp.statusCode;
    final message = (envelope['message'] ?? '请求失败').toString();

    if (!ok || resp.statusCode >= 400) {
      throw ApiException(code, message);
    }
    return envelope;
  }

  dynamic _decodeResponse(http.Response resp) {
    return _decodeEnvelope(resp)['data'];
  }

  Future<AuthInfo> fetchAuthMe() async {
    final data = await _get('/api/v1/auth/me');
    return AuthInfo.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<OverviewData> fetchOverview() async {
    final data = await _get('/api/v1/overview');
    return OverviewData.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<PlayersOverview> fetchPlayers() async {
    final data = await _get('/api/v1/players');
    return PlayersOverview.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<PlayerInfo> lookupPlayer(String query) async {
    final data = await _get('/api/v1/players/lookup', {'query': query});
    return PlayerInfo.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<String> playerAction({
    required String action,
    String target = '',
    String reason = '',
    String value = '',
    int durationMinutes = 0,
  }) async {
    final env = await _postEnvelope('/api/v1/players/action', {
      'target': target,
      'action': action,
      'reason': reason,
      'value': value,
      'durationMinutes': durationMinutes,
    });
    return (env['message'] ?? '操作成功').toString();
  }

  Future<WhitelistOverview> fetchWhitelist() async {
    final data = await _get('/api/v1/whitelist');
    return WhitelistOverview.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<WhitelistOverview> updateWhitelistSettings({
    bool? enabled,
    bool? enforced,
  }) async {
    final body = <String, dynamic>{};
    if (enabled != null) body['enabled'] = enabled;
    if (enforced != null) body['enforced'] = enforced;
    final env = await _postEnvelope('/api/v1/whitelist/toggle', body);
    return WhitelistOverview.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<WhitelistOverview> addWhitelistPlayer(String player) async {
    final env = await _postEnvelope('/api/v1/whitelist/add', {'player': player});
    return WhitelistOverview.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<WhitelistOverview> removeWhitelistPlayer(String player) async {
    final env = await _postEnvelope('/api/v1/whitelist/remove', {'player': player});
    return WhitelistOverview.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<EconomyTopResponse> fetchEconomyTop({int limit = 40}) async {
    final data = await _get('/api/v1/economy/top', {'limit': limit.toString()});
    return EconomyTopResponse.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<Map<String, dynamic>> modifyEconomy({
    required String player,
    required String operation,
    required double amount,
  }) async {
    final env = await _postEnvelope('/api/v1/economy/modify', {
      'player': player,
      'operation': operation,
      'amount': amount,
    });
    return Map<String, dynamic>.from((env['data'] as Map?) ?? const {});
  }

  Future<List<LpGroupInfo>> fetchLuckPermsGroups() async {
    final data = await _get('/api/v1/luckperms/groups');
    final map = Map<String, dynamic>.from(data as Map);
    final listRaw = map['groups'] as List? ?? const [];
    return listRaw
        .whereType<Map>()
        .map((e) => LpGroupInfo.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<LpGroupInfo> createLuckPermsGroup({
    required String name,
    int weight = 0,
  }) async {
    final env = await _postEnvelope('/api/v1/luckperms/groups/create', {
      'name': name,
      'weight': weight,
    });
    return LpGroupInfo.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<void> deleteLuckPermsGroup(String name) async {
    await _postEnvelope('/api/v1/luckperms/groups/delete', {'name': name});
  }

  Future<LpGroupInfo> modifyLuckPermsGroup({
    required String group,
    required String action,
    String node = '',
    bool value = true,
    int priority = 100,
    int durationSeconds = 0,
  }) async {
    final env = await _postEnvelope('/api/v1/luckperms/groups/modify', {
      'group': group,
      'action': action,
      'node': node,
      'value': value,
      'priority': priority,
      'durationSeconds': durationSeconds,
    });
    return LpGroupInfo.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<LpUserDetails> fetchLuckPermsUser(String player) async {
    final data = await _get('/api/v1/luckperms/user', {'player': player});
    return LpUserDetails.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<LpUserDetails> modifyLuckPermsUser({
    required String player,
    required String action,
    String target = '',
    bool value = true,
    int priority = 100,
    int durationSeconds = 0,
  }) async {
    final env = await _postEnvelope('/api/v1/luckperms/user/modify', {
      'player': player,
      'action': action,
      'target': target,
      'value': value,
      'priority': priority,
      'durationSeconds': durationSeconds,
    });
    return LpUserDetails.fromJson(Map<String, dynamic>.from(env['data'] as Map));
  }

  Future<List<ConsoleLogEntry>> fetchConsoleHistory({int limit = 200}) async {
    final data = await _get('/api/v1/console/history', {'limit': limit.toString()});
    final map = Map<String, dynamic>.from(data as Map);
    final entries = map['entries'] as List? ?? const [];
    return entries
        .whereType<Map>()
        .map((e) => ConsoleLogEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<String> sendConsoleCommand(String command) async {
    final env = await _postEnvelope('/api/v1/console/command', {'command': command});
    return (env['message'] ?? '指令已执行').toString();
  }
}
