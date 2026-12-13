import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/console_log.dart';
import '../models/economy_models.dart';
import '../models/luckperms_models.dart';
import '../models/player_models.dart';
import '../models/server_profile.dart';
import '../models/system_metrics.dart';
import '../theme/flclash_theme.dart';
import 'api_client.dart';
import 'demo_bridge_client.dart';
import 'tls_http_client.dart';
import 'token_storage.dart';

enum BridgeConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  error,
}

class BridgeController extends ChangeNotifier {
  static const _kProfilesKey = 'lj_profiles_v1';
  static const _kActiveProfileKey = 'lj_active_profile_v1';
  static const _kThemeModeKey = 'lj_theme_mode_v1';
  static const _kPureBlackKey = 'lj_pure_black_v1';
  static const _kDynamicColorKey = 'lj_dynamic_color_v1';
  static const _kSeedIndexKey = 'lj_seed_index_v1';
  static const _kLiquidGlassKey = 'lj_liquid_glass_v1';
  static const _kLiquidGlassHighQualityKey = 'lj_liquid_glass_hq_v1';

  static const int _maxSamples = 60;
  static const int _maxConsoleLogs = 600;

  final TokenStorage _tokenStorage;

  BridgeController({TokenStorage? tokenStorage})
      : _tokenStorage = tokenStorage ?? const SecureTokenStorage();

  // Appearance state (uses dedicated notifier so MaterialApp never rebuilds on logs/metrics)
  final ValueNotifier<int> appearanceRevision = ValueNotifier<int>(0);
  ThemeMode themeMode = ThemeMode.system;
  bool pureBlack = false;
  bool useDynamicColor = false;
  int seedColorIndex = 0;
  bool liquidGlassEnabled = true;
  bool liquidGlassHighQuality = true;

  // Profiles state
  List<ServerProfile> profiles = [];
  String? activeProfileId;

  // Connection & security state
  BridgeConnectionState connectionState = BridgeConnectionState.disconnected;
  String? lastError;
  int? wsLatencyMs;
  bool isDemoMode = false;
  AuthInfo? authInfo;
  UntrustedCertificateException? pendingCertChallenge;

  bool _shouldStayConnected = false;
  int _reconnectAttempts = 0;
  int _connectEpoch = 0;

  DemoBridgeApiClient? _demoClient;
  Timer? _demoTimer;
  HttpClient? _wsHttpClient;
  WebSocketChannel? _channel;
  StreamSubscription? _wsSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  DateTime? _lastPingSentAt;

  // Live data state
  OverviewData? overview;
  final List<MetricSample> metricHistory = [];
  final List<ConsoleLogEntry> consoleLogs = [];
  final List<String> commandHistory = [];

  PlayersOverview? playersOverview;
  bool loadingPlayers = false;
  String? playersError;

  EconomyTopResponse? economyTop;
  bool loadingEconomy = false;
  String? economyError;

  List<LpGroupInfo> luckPermsGroups = [];
  bool loadingGroups = false;
  String? groupsError;

  WhitelistOverview? whitelistOverview;
  bool loadingWhitelist = false;
  String? whitelistError;

  Color get seedColor =>
      FlClashTheme.presets[seedColorIndex.clamp(0, FlClashTheme.presets.length - 1)].color;

  AuthRole get currentRole => authInfo?.role ?? AuthRole.admin;
  bool get canReadConsole => currentRole.canReadConsole;
  bool get canExecuteConsole => currentRole.canExecuteConsole;
  bool get canModeratePlayers => currentRole.canModeratePlayers;
  bool get canManageOp => currentRole.canManageOp;
  bool get canModifyEconomy => currentRole.canModifyEconomy;
  bool get canModifyLuckPerms => currentRole.canModifyLuckPerms;

  ServerProfile? get activeProfile {
    if (isDemoMode) return DemoBridgeApiClient.demoProfile;
    if (profiles.isEmpty) return null;
    if (activeProfileId != null) {
      for (final p in profiles) {
        if (p.id == activeProfileId) return p;
      }
    }
    return profiles.first;
  }

  BridgeApiClient? get apiClient {
    if (isDemoMode && _demoClient != null) return _demoClient;
    final p = activeProfile;
    if (p == null) return null;
    return BridgeApiClient(p);
  }

  bool get isConnected => connectionState == BridgeConnectionState.connected;
  bool get isActive =>
      connectionState == BridgeConnectionState.connected ||
      connectionState == BridgeConnectionState.connecting ||
      connectionState == BridgeConnectionState.reconnecting;

  Future<void> initialize({bool autoConnect = true}) async {
    final prefs = await SharedPreferences.getInstance();

    final modeIndex = prefs.getInt(_kThemeModeKey) ?? 0;
    themeMode = ThemeMode.values[modeIndex.clamp(0, ThemeMode.values.length - 1)];
    pureBlack = prefs.getBool(_kPureBlackKey) ?? false;
    useDynamicColor = prefs.getBool(_kDynamicColorKey) ?? false;
    seedColorIndex = prefs.getInt(_kSeedIndexKey) ?? 0;
    liquidGlassEnabled = prefs.getBool(_kLiquidGlassKey) ?? true;
    liquidGlassHighQuality = prefs.getBool(_kLiquidGlassHighQualityKey) ?? true;
    appearanceRevision.value++;

    final rawProfiles = prefs.getString(_kProfilesKey);
    bool migratedLegacyPlaintext = false;
    if (rawProfiles != null && rawProfiles.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawProfiles) as List;
        final loaded = <ServerProfile>[];
        for (final item in decoded) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final id = (map['id'] ?? '').toString();
          if (id.isEmpty) continue;

          // One-time migration: move any legacy plaintext token into Keystore and scrub SharedPreferences
          final legacyToken = (map['token'] ?? '').toString().trim();
          String resolvedToken;
          if (legacyToken.isNotEmpty) {
            await _tokenStorage.writeToken(id, legacyToken);
            resolvedToken = legacyToken;
            migratedLegacyPlaintext = true;
          } else {
            if (map.containsKey('token')) {
              migratedLegacyPlaintext = true;
            }
            resolvedToken = (await _tokenStorage.readToken(id)) ?? '';
          }

          loaded.add(ServerProfile.fromJson(map, tokenOverride: resolvedToken));
        }
        profiles = loaded;
      } catch (_) {
        profiles = [];
      }
    }

    activeProfileId = prefs.getString(_kActiveProfileKey);
    if (profiles.isNotEmpty &&
        (activeProfileId == null || !profiles.any((p) => p.id == activeProfileId))) {
      activeProfileId = profiles.first.id;
    }

    if (migratedLegacyPlaintext) {
      await _persistProfileMetadata();
    }

    notifyListeners();

    if (autoConnect && activeProfile != null) {
      unawaited(connect());
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kThemeModeKey, mode.index);
  }

  Future<void> setPureBlack(bool value) async {
    pureBlack = value;
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPureBlackKey, value);
  }

  Future<void> setUseDynamicColor(bool value) async {
    useDynamicColor = value;
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDynamicColorKey, value);
  }

  Future<void> setSeedColorIndex(int index) async {
    seedColorIndex = index.clamp(0, FlClashTheme.presets.length - 1);
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kSeedIndexKey, seedColorIndex);
  }

  Future<void> setLiquidGlassEnabled(bool value) async {
    liquidGlassEnabled = value;
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kLiquidGlassKey, value);
  }

  Future<void> setLiquidGlassHighQuality(bool value) async {
    liquidGlassHighQuality = value;
    appearanceRevision.value++;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kLiquidGlassHighQualityKey, value);
  }

  Future<void> saveProfile(
    ServerProfile profile, {
    bool selectAfterSave = true,
    bool connectAfterSave = true,
  }) async {
    if (isDemoMode && selectAfterSave) {
      _stopDemoInternal();
    }
    final idx = profiles.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      profiles[idx] = profile;
    } else {
      profiles.add(profile);
    }
    if (selectAfterSave || activeProfileId == null) {
      activeProfileId = profile.id;
    }
    await _tokenStorage.writeToken(profile.id, profile.token);
    await _persistProfileMetadata();
    notifyListeners();

    if (selectAfterSave && connectAfterSave && activeProfileId == profile.id) {
      await connect();
    }
  }

  Future<void> deleteProfile(String id) async {
    final wasActive = activeProfileId == id;
    profiles.removeWhere((p) => p.id == id);
    await _tokenStorage.deleteToken(id);
    if (pendingCertChallenge?.profileId == id) {
      pendingCertChallenge = null;
    }
    if (wasActive) {
      if (!isDemoMode) {
        disconnect();
      }
      activeProfileId = profiles.isNotEmpty ? profiles.first.id : null;
    }
    await _persistProfileMetadata();
    notifyListeners();
  }

  Future<void> clearPinnedCertificate(String profileId) async {
    final idx = profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) return;
    profiles[idx] = profiles[idx].copyWith(clearCertFingerprint: true);
    await _persistProfileMetadata();
    notifyListeners();
  }

  Future<void> pinCertificateForProfile(String profileId, String fingerprint) async {
    final normalized = ServerProfile.normalizeFingerprint(fingerprint);
    if (normalized == null) return;
    final idx = profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) return;
    profiles[idx] = profiles[idx].copyWith(certFingerprint: normalized);
    await _persistProfileMetadata();
    notifyListeners();
  }

  Future<void> trustPendingCertificate() async {
    final challenge = pendingCertChallenge;
    if (challenge == null) return;
    pendingCertChallenge = null;
    await pinCertificateForProfile(challenge.profileId, challenge.sha256Fingerprint);
    if (activeProfile?.id == challenge.profileId) {
      await connect();
    }
  }

  void dismissPendingCertificate() {
    if (pendingCertChallenge == null) return;
    pendingCertChallenge = null;
    notifyListeners();
  }

  Future<void> selectProfile(String id, {bool autoConnect = true}) async {
    if (isDemoMode) {
      _stopDemoInternal();
    }
    if (activeProfileId == id && isConnected) return;
    activeProfileId = id;
    await _persistProfileMetadata();
    _resetServerData();
    notifyListeners();
    if (autoConnect) {
      await connect();
    }
  }

  /// Writes ONLY non-secret metadata to SharedPreferences; auth tokens live exclusively in [TokenStorage].
  Future<void> _persistProfileMetadata() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kProfilesKey,
      jsonEncode(profiles.map((p) => p.toMetadataJson()).toList()),
    );
    if (activeProfileId != null) {
      await prefs.setString(_kActiveProfileKey, activeProfileId!);
    } else {
      await prefs.remove(_kActiveProfileKey);
    }
  }

  void _resetServerData() {
    overview = null;
    authInfo = null;
    pendingCertChallenge = null;
    metricHistory.clear();
    consoleLogs.clear();
    playersOverview = null;
    playersError = null;
    economyTop = null;
    economyError = null;
    luckPermsGroups = [];
    groupsError = null;
    whitelistOverview = null;
    whitelistError = null;
    wsLatencyMs = null;
    lastError = null;
  }

  bool _inDemoTick = false;

  Future<void> enterDemoMode({bool startTimers = true}) async {
    _connectEpoch++;
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupSocketOnly();
    _demoTimer?.cancel();
    _demoTimer = null;

    _resetServerData();
    isDemoMode = true;
    authInfo = const AuthInfo(tokenId: 'demo-admin', role: AuthRole.admin);
    final demo = DemoBridgeApiClient(
      onLogGenerated: (entry) {
        consoleLogs.add(entry);
        if (consoleLogs.length > _maxConsoleLogs) {
          consoleLogs.removeAt(0);
        }
        if (!_inDemoTick) {
          notifyListeners();
        }
      },
    );
    _demoClient = demo;

    connectionState = BridgeConnectionState.connected;
    wsLatencyMs = 21;
    lastError = null;

    metricHistory
      ..clear()
      ..addAll(demo.generateInitialHistory());
    overview = demo.buildOverview(advanceTick: false);

    final fetchedPlayers = await demo.fetchPlayers();
    final fetchedEconomy = await demo.fetchEconomyTop(limit: 50);
    final fetchedGroups = await demo.fetchLuckPermsGroups();
    final fetchedWhitelist = await demo.fetchWhitelist();
    final fetchedHistory = await demo.fetchConsoleHistory(limit: 200);

    // Guard against rapid exitDemoMode()/dispose() while awaits were in flight
    if (!isDemoMode || !identical(_demoClient, demo)) return;

    playersOverview = fetchedPlayers;
    economyTop = fetchedEconomy;
    luckPermsGroups = fetchedGroups;
    whitelistOverview = fetchedWhitelist;
    consoleLogs
      ..clear()
      ..addAll(fetchedHistory);

    notifyListeners();

    if (startTimers) {
      _demoTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
        if (!isDemoMode || !identical(_demoClient, demo)) return;
        _inDemoTick = true;
        try {
          _applyOverview(demo.buildOverview(advanceTick: true));
          wsLatencyMs = demo.nextSimulatedLatencyMs();
          demo.maybeEmitAmbientLog();
        } finally {
          _inDemoTick = false;
        }
        notifyListeners();
      });
    }
  }

  void _stopDemoInternal() {
    _demoTimer?.cancel();
    _demoTimer = null;
    isDemoMode = false;
    _demoClient = null;
  }

  void exitDemoMode() {
    if (!isDemoMode) return;
    _stopDemoInternal();
    _resetServerData();
    connectionState = BridgeConnectionState.disconnected;
    notifyListeners();
  }

  Future<void> toggleConnection() async {
    if (isDemoMode) {
      exitDemoMode();
      return;
    }
    if (isActive) {
      disconnect();
    } else {
      await connect();
    }
  }

  Future<void> connect() async {
    if (isDemoMode) {
      _stopDemoInternal();
    }
    final profile = activeProfile;
    if (profile == null) {
      lastError = '请先在“配置”页面添加服务器节点';
      connectionState = BridgeConnectionState.error;
      notifyListeners();
      return;
    }

    _connectEpoch++;
    _cleanupSocketOnly();
    pendingCertChallenge = null;
    _shouldStayConnected = true;
    _reconnectAttempts = 0;
    lastError = null;
    connectionState = BridgeConnectionState.connecting;
    notifyListeners();

    await _openWebSocket(profile);
  }

  void disconnect() {
    _connectEpoch++;
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupSocketOnly();
    pendingCertChallenge = null;
    connectionState = BridgeConnectionState.disconnected;
    wsLatencyMs = null;
    notifyListeners();
  }

  void _cleanupSocketOnly() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    try {
      _wsHttpClient?.close(force: true);
    } catch (_) {}
    _wsHttpClient = null;
  }

  Future<void> _openWebSocket(ServerProfile profile) async {
    final epoch = ++_connectEpoch;
    UntrustedCertificateException? certError;
    final httpClient = createPinnedHttpClient(
      profile,
      timeout: const Duration(seconds: 8),
      onUntrustedCert: (err) => certError = err,
    );
    _wsHttpClient = httpClient;

    try {
      final channel = IOWebSocketChannel.connect(
        profile.wsUri,
        headers: {'Authorization': 'Bearer ${profile.token}'},
        connectTimeout: const Duration(seconds: 8),
        pingInterval: const Duration(seconds: 20),
        customClient: httpClient,
      );
      _channel = channel;
      await channel.ready;

      // Ignore stale handshake if user switched nodes / disconnected while connecting
      if (epoch != _connectEpoch) {
        try {
          await channel.sink.close();
        } catch (_) {}
        try {
          httpClient.close(force: true);
        } catch (_) {}
        return;
      }

      connectionState = BridgeConnectionState.connected;
      _reconnectAttempts = 0;
      lastError = null;
      pendingCertChallenge = null;
      notifyListeners();

      _startHeartbeat();

      _wsSub = channel.stream.listen(
        (raw) {
          if (epoch != _connectEpoch) return;
          _handleWsMessage(raw);
        },
        onError: (Object err) {
          if (epoch != _connectEpoch) return;
          _handleSocketDropped('连接异常: $err');
        },
        onDone: () {
          if (epoch != _connectEpoch) return;
          _handleSocketDropped('连接已断开');
        },
        cancelOnError: true,
      );

      // Kick off initial REST loads in parallel
      unawaited(refreshPlayers(silent: true));
      unawaited(refreshEconomy(silent: true));
      unawaited(refreshLuckPermsGroups(silent: true));
      unawaited(refreshWhitelist(silent: true));
    } catch (e) {
      if (epoch != _connectEpoch) return;
      if (certError != null) {
        _handleUntrustedCertificate(certError!);
        return;
      }
      _handleSocketDropped('无法连接服务器: $e');
    }
  }

  void _handleUntrustedCertificate(UntrustedCertificateException err) {
    _shouldStayConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupSocketOnly();
    wsLatencyMs = null;
    pendingCertChallenge = err;
    lastError = err.toString();
    connectionState = BridgeConnectionState.error;
    notifyListeners();
  }

  void _startHeartbeat() {
    _pingTimer?.cancel();
    _sendWsPing();
    _pingTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      _sendWsPing();
    });
  }

  void _sendWsPing() {
    if (_channel == null || !isConnected) return;
    try {
      _lastPingSentAt = DateTime.now();
      _channel!.sink.add(jsonEncode({'type': 'ping'}));
    } catch (_) {}
  }

  String _scrubSecrets(String msg) {
    var out = msg;
    for (final p in profiles) {
      if (p.token.length >= 4 && out.contains(p.token)) {
        out = out.replaceAll(p.token, '***');
      }
    }
    return out;
  }

  void _handleSocketDropped(String reason) {
    reason = _scrubSecrets(reason);
    _cleanupSocketOnly();
    wsLatencyMs = null;
    if (!_shouldStayConnected) {
      connectionState = BridgeConnectionState.disconnected;
      notifyListeners();
      return;
    }

    lastError = reason;
    _reconnectAttempts++;
    connectionState = BridgeConnectionState.reconnecting;
    notifyListeners();

    final delaySec = (_reconnectAttempts <= 2)
        ? 3
        : (_reconnectAttempts <= 5 ? 6 : 10);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (!_shouldStayConnected) return;
      final profile = activeProfile;
      if (profile != null) {
        unawaited(_openWebSocket(profile));
      }
    });
  }

  void _handleWsMessage(dynamic raw) {
    if (raw is! String) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final type = (decoded['type'] ?? '').toString();
      final data = decoded['data'];

      switch (type) {
        case 'hello':
          if (data is Map) {
            final map = Map<String, dynamic>.from(data);
            if (map['auth'] is Map) {
              authInfo = AuthInfo.fromJson(Map<String, dynamic>.from(map['auth'] as Map));
            }
            if (map['overview'] is Map) {
              _applyOverview(
                OverviewData.fromJson(Map<String, dynamic>.from(map['overview'] as Map)),
              );
            }
            if (map['history'] is List) {
              consoleLogs.clear();
              for (final item in (map['history'] as List)) {
                if (item is Map) {
                  consoleLogs.add(
                    ConsoleLogEntry.fromJson(Map<String, dynamic>.from(item)),
                  );
                }
              }
              if (consoleLogs.length > _maxConsoleLogs) {
                consoleLogs.removeRange(0, consoleLogs.length - _maxConsoleLogs);
              }
            }
            notifyListeners();
          }
          break;

        case 'metrics':
          if (data is Map) {
            _applyOverview(OverviewData.fromJson(Map<String, dynamic>.from(data)));
            notifyListeners();
          }
          break;

        case 'console_log':
          if (data is Map) {
            consoleLogs.add(ConsoleLogEntry.fromJson(Map<String, dynamic>.from(data)));
            if (consoleLogs.length > _maxConsoleLogs) {
              consoleLogs.removeAt(0);
            }
            notifyListeners();
          }
          break;

        case 'players_changed':
          unawaited(refreshPlayers(silent: true));
          break;

        case 'pong':
          if (_lastPingSentAt != null) {
            wsLatencyMs = DateTime.now().difference(_lastPingSentAt!).inMilliseconds;
            notifyListeners();
          }
          break;
      }
    } catch (_) {
      // Ignore malformed frames
    }
  }

  void _applyOverview(OverviewData next) {
    overview = next;
    if (next.auth != null) {
      authInfo = next.auth;
    }
    metricHistory.add(
      MetricSample(
        timestamp: DateTime.now(),
        systemCpu: next.vps.systemCpuPercent,
        processCpu: next.vps.processCpuPercent,
        vpsRamPercent: next.vps.memoryUsagePercent,
        jvmHeapPercent: next.jvm.heapUsagePercent,
        tps: next.server.tps1m,
        onlinePlayers: next.server.onlinePlayers,
      ),
    );
    if (metricHistory.length > _maxSamples) {
      metricHistory.removeAt(0);
    }
  }

  Future<void> refreshOverview() async {
    final client = apiClient;
    if (client == null) return;
    try {
      final data = await client.fetchOverview();
      _applyOverview(data);
      notifyListeners();
    } on UntrustedCertificateException catch (err) {
      _handleUntrustedCertificate(err);
    } catch (_) {}
  }

  Future<void> refreshPlayers({bool silent = false}) async {
    final client = apiClient;
    if (client == null) return;
    if (!silent) {
      loadingPlayers = true;
      playersError = null;
      notifyListeners();
    }
    try {
      playersOverview = await client.fetchPlayers();
      playersError = null;
    } catch (e) {
      playersError = e.toString();
    } finally {
      loadingPlayers = false;
      notifyListeners();
    }
  }

  Future<void> refreshEconomy({bool silent = false}) async {
    final client = apiClient;
    if (client == null) return;
    if (!silent) {
      loadingEconomy = true;
      economyError = null;
      notifyListeners();
    }
    try {
      economyTop = await client.fetchEconomyTop(limit: 50);
      economyError = null;
    } catch (e) {
      economyError = e.toString();
    } finally {
      loadingEconomy = false;
      notifyListeners();
    }
  }

  Future<void> refreshLuckPermsGroups({bool silent = false}) async {
    final client = apiClient;
    if (client == null) return;
    if (!silent) {
      loadingGroups = true;
      groupsError = null;
      notifyListeners();
    }
    try {
      luckPermsGroups = await client.fetchLuckPermsGroups();
      groupsError = null;
    } catch (e) {
      groupsError = e.toString();
    } finally {
      loadingGroups = false;
      notifyListeners();
    }
  }

  Future<void> refreshWhitelist({bool silent = false}) async {
    final client = apiClient;
    if (client == null) return;
    if (!silent) {
      loadingWhitelist = true;
      whitelistError = null;
      notifyListeners();
    }
    try {
      whitelistOverview = await client.fetchWhitelist();
      whitelistError = null;
    } catch (e) {
      whitelistError = e.toString();
    } finally {
      loadingWhitelist = false;
      notifyListeners();
    }
  }

  void applyWhitelistOverview(WhitelistOverview updated) {
    whitelistOverview = updated;
    whitelistError = null;
    notifyListeners();
  }

  Future<String> sendConsoleCommand(String rawCommand) async {
    if (!canExecuteConsole) {
      throw const ApiException(403, '权限不足：仅管理员密钥可执行控制台指令');
    }
    final trimmed = rawCommand.trim();
    if (trimmed.isEmpty) {
      throw const ApiException(400, '指令不能为空');
    }
    commandHistory.remove(trimmed);
    commandHistory.insert(0, trimmed);
    if (commandHistory.length > 40) {
      commandHistory.removeLast();
    }
    final client = apiClient;
    if (client == null) {
      throw const ApiException(0, '尚未选择服务器节点');
    }
    final msg = await client.sendConsoleCommand(trimmed);
    notifyListeners();
    return msg;
  }

  void clearConsoleLocal() {
    consoleLogs.clear();
    notifyListeners();
  }

  Future<void> reloadConsoleHistory() async {
    if (!canReadConsole) return;
    final client = apiClient;
    if (client == null) return;
    final list = await client.fetchConsoleHistory(limit: 250);
    consoleLogs
      ..clear()
      ..addAll(list);
    notifyListeners();
  }

  @override
  void dispose() {
    _demoTimer?.cancel();
    _reconnectTimer?.cancel();
    _cleanupSocketOnly();
    appearanceRevision.dispose();
    super.dispose();
  }
}
