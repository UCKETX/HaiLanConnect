import 'dart:math' as math;

import '../models/console_log.dart';
import '../models/economy_models.dart';
import '../models/luckperms_models.dart';
import '../models/player_models.dart';
import '../models/server_profile.dart';
import '../models/system_metrics.dart';
import 'api_client.dart';

/// Fully interactive in-memory Paper 1.21.4 + VPS + Vault + LuckPerms simulator.
/// Lets users preview every connected screen, chart, economy edit, permission change,
/// and console command without deploying the plugin on a live server first.
class DemoBridgeApiClient extends BridgeApiClient {
  static const ServerProfile demoProfile = ServerProfile(
    id: '__demo_paper_121__',
    name: '海蓝生存服',
    host: 'demo.hailan.mc',
    port: 25580,
    token: 'demo-preview-token',
    useTls: true,
  );

  final void Function(ConsoleLogEntry entry)? onLogGenerated;

  int _tick = 0;
  int _nextLogId = 1;
  int _serverUptimeMs = const Duration(days: 3, hours: 14, minutes: 22).inMilliseconds;
  int _vpsUptimeMs = const Duration(days: 42, hours: 8, minutes: 15).inMilliseconds;

  late List<PlayerInfo> _onlinePlayers;
  late List<BannedPlayerInfo> _bannedPlayers;
  late List<WhitelistEntry> _whitelistPlayers;
  bool _whitelistEnabled = false;
  bool _whitelistEnforced = false;
  late List<LpGroupInfo> _groups;
  late Map<String, LpUserDetails> _lpUsers;
  late List<ConsoleLogEntry> _logs;

  DemoBridgeApiClient({this.onLogGenerated}) : super(demoProfile) {
    _seedInitialState();
  }

  ConsoleLogEntry _makeLog({
    required int timestampMs,
    required String level,
    required String logger,
    required String message,
    String thread = 'Server thread',
  }) {
    return ConsoleLogEntry(
      id: _nextLogId++,
      timestampMs: timestampMs,
      level: level,
      logger: logger,
      thread: thread,
      message: message,
    );
  }

  void _seedInitialState() {
    _onlinePlayers = [
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5001',
        name: 'Hakimi_MC',
        displayName: 'Hakimi_MC',
        online: true,
        op: true,
        world: 'world',
        x: 128,
        y: 72,
        z: -244,
        health: 20,
        maxHealth: 20,
        foodLevel: 20,
        level: 68,
        gameMode: 'CREATIVE',
        ping: 18,
        ip: '114.242.19.88',
        balance: 128450.00,
        balanceFormatted: '\$128,450.00',
        primaryGroup: 'owner',
        prefix: '&6[服主] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5002',
        name: 'Steve_CN',
        displayName: 'Steve_CN',
        online: true,
        op: true,
        world: 'world',
        x: -412,
        y: 64,
        z: 890,
        health: 19,
        maxHealth: 20,
        foodLevel: 18,
        level: 42,
        gameMode: 'SURVIVAL',
        ping: 27,
        ip: '183.14.92.11',
        balance: 84200.50,
        balanceFormatted: '\$84,200.50',
        primaryGroup: 'admin',
        prefix: '&c[管理] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5003',
        name: 'Sakura_Tea',
        displayName: 'Sakura_Tea',
        online: true,
        op: false,
        world: 'world_nether',
        x: 64,
        y: 96,
        z: 182,
        health: 16,
        maxHealth: 20,
        foodLevel: 17,
        level: 31,
        gameMode: 'SURVIVAL',
        ping: 34,
        ip: '58.246.12.7',
        balance: 62880.00,
        balanceFormatted: '\$62,880.00',
        primaryGroup: 'mvp',
        prefix: '&b[MVP] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5004',
        name: 'Alex_Builder',
        displayName: 'Alex_Builder',
        online: true,
        op: false,
        world: 'world',
        x: 520,
        y: 112,
        z: -62,
        health: 20,
        maxHealth: 20,
        foodLevel: 20,
        level: 25,
        gameMode: 'SURVIVAL',
        ping: 41,
        ip: '221.178.44.5',
        balance: 45120.00,
        balanceFormatted: '\$45,120.00',
        primaryGroup: 'mvp',
        prefix: '&b[MVP] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5005',
        name: 'RedstonePro',
        displayName: 'RedstonePro',
        online: true,
        op: false,
        world: 'world_the_end',
        x: -18,
        y: 62,
        z: 45,
        health: 18,
        maxHealth: 20,
        foodLevel: 19,
        level: 54,
        gameMode: 'SURVIVAL',
        ping: 63,
        ip: '120.230.88.14',
        balance: 29600.00,
        balanceFormatted: '\$29,600.00',
        primaryGroup: 'vip',
        prefix: '&a[VIP] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5006',
        name: 'NetherKing',
        displayName: 'NetherKing',
        online: true,
        op: false,
        world: 'world_nether',
        x: -220,
        y: 44,
        z: -512,
        health: 12,
        maxHealth: 20,
        foodLevel: 14,
        level: 19,
        gameMode: 'SURVIVAL',
        ping: 92,
        ip: '36.110.22.9',
        balance: 18350.25,
        balanceFormatted: '\$18,350.25',
        primaryGroup: 'vip',
        prefix: '&a[VIP] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5007',
        name: 'PixelArtist',
        displayName: 'PixelArtist',
        online: true,
        op: false,
        world: 'world',
        x: 18,
        y: 65,
        z: 24,
        health: 20,
        maxHealth: 20,
        foodLevel: 19,
        level: 12,
        gameMode: 'SURVIVAL',
        ping: 48,
        ip: '101.86.17.30',
        balance: 7420.00,
        balanceFormatted: '\$7,420.00',
        primaryGroup: 'default',
        prefix: '&7[玩家] ',
      ),
      const PlayerInfo(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5008',
        name: 'CreeperHunter',
        displayName: 'CreeperHunter',
        online: true,
        op: false,
        world: 'world',
        x: 910,
        y: 68,
        z: -1120,
        health: 14,
        maxHealth: 20,
        foodLevel: 15,
        level: 8,
        gameMode: 'SURVIVAL',
        ping: 146,
        ip: '112.64.55.102',
        balance: 3150.00,
        balanceFormatted: '\$3,150.00',
        primaryGroup: 'default',
        prefix: '&7[玩家] ',
      ),
    ];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _whitelistEnabled = false;
    _whitelistEnforced = false;
    _whitelistPlayers = [
      WhitelistEntry(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5001',
        name: 'Hakimi_MC',
        online: true,
        op: true,
        lastSeen: nowMs,
      ),
      WhitelistEntry(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5002',
        name: 'Steve_CN',
        online: true,
        op: true,
        lastSeen: nowMs,
      ),
      WhitelistEntry(
        uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5003',
        name: 'Sakura_Tea',
        online: true,
        op: false,
        lastSeen: nowMs,
      ),
    ];
    _bannedPlayers = [
      BannedPlayerInfo(
        uuid: '9a001122-3344-5566-7788-9900aabbcc01',
        name: 'GriefBot_99',
        reason: '恶意高频破坏主城建筑',
        source: 'Hakimi_MC',
        createdAt: nowMs - const Duration(days: 5).inMilliseconds,
        expiresAt: 0,
      ),
      BannedPlayerInfo(
        uuid: '9a001122-3344-5566-7788-9900aabbcc02',
        name: 'SpeedHack_X',
        reason: '检测到异常移动数据包 (AntiCheat)',
        source: 'Console',
        createdAt: nowMs - const Duration(hours: 9).inMilliseconds,
        expiresAt: nowMs + const Duration(days: 6).inMilliseconds,
      ),
    ];

    _groups = [
      const LpGroupInfo(
        name: 'owner',
        displayName: '服主',
        weight: 100,
        prefix: '&6[服主] ',
        suffix: '',
        parents: ['admin'],
        permissionCount: 4,
        permissions: [
          LpPermissionNode(key: '*', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'luckperms.*', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'hailanconnect.admin', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'worldedit.*', value: true, temporary: false, expiryEpochSec: 0),
        ],
      ),
      const LpGroupInfo(
        name: 'admin',
        displayName: '管理员',
        weight: 80,
        prefix: '&c[管理] ',
        suffix: '',
        parents: ['helper'],
        permissionCount: 4,
        permissions: [
          LpPermissionNode(key: 'essentials.kick', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'essentials.ban', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'essentials.tp', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(
            key: 'coreprotect.inspect',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
        ],
      ),
      const LpGroupInfo(
        name: 'helper',
        displayName: '协管',
        weight: 50,
        prefix: '&e[协管] ',
        suffix: '',
        parents: ['mvp'],
        permissionCount: 3,
        permissions: [
          LpPermissionNode(key: 'essentials.mute', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'essentials.jail', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(
            key: 'essentials.helpop.receive',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
        ],
      ),
      const LpGroupInfo(
        name: 'mvp',
        displayName: 'MVP',
        weight: 30,
        prefix: '&b[MVP] ',
        suffix: ' &b✦',
        parents: ['vip'],
        permissionCount: 3,
        permissions: [
          LpPermissionNode(key: 'essentials.fly', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(
            key: 'essentials.enderchest',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
          LpPermissionNode(
            key: 'essentials.sethome.multiple.mvp',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
        ],
      ),
      const LpGroupInfo(
        name: 'vip',
        displayName: 'VIP',
        weight: 20,
        prefix: '&a[VIP] ',
        suffix: '',
        parents: ['default'],
        permissionCount: 3,
        permissions: [
          LpPermissionNode(key: 'essentials.hat', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(
            key: 'essentials.workbench',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
          LpPermissionNode(
            key: 'essentials.sethome.multiple.vip',
            value: true,
            temporary: false,
            expiryEpochSec: 0,
          ),
        ],
      ),
      const LpGroupInfo(
        name: 'default',
        displayName: '玩家',
        weight: 0,
        prefix: '&7[玩家] ',
        suffix: '',
        parents: [],
        permissionCount: 3,
        permissions: [
          LpPermissionNode(key: 'essentials.spawn', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'essentials.tpa', value: true, temporary: false, expiryEpochSec: 0),
          LpPermissionNode(key: 'essentials.home', value: true, temporary: false, expiryEpochSec: 0),
        ],
      ),
    ];

    _lpUsers = {
      for (final p in _onlinePlayers)
        p.uuid: LpUserDetails(
          uuid: p.uuid,
          username: p.name,
          primaryGroup: p.primaryGroup,
          prefix: p.prefix,
          suffix: p.primaryGroup == 'mvp' ? ' &b✦' : '',
          groups: [
            LpInheritedGroup(group: p.primaryGroup, temporary: false, expiryEpochSec: 0),
            if (p.primaryGroup != 'default')
              const LpInheritedGroup(group: 'default', temporary: false, expiryEpochSec: 0),
          ],
          permissions: p.op
              ? const [
                  LpPermissionNode(
                    key: 'essentials.fly',
                    value: true,
                    temporary: false,
                    expiryEpochSec: 0,
                  ),
                  LpPermissionNode(
                    key: 'coreprotect.rollback',
                    value: true,
                    temporary: false,
                    expiryEpochSec: 0,
                  ),
                ]
              : const [
                  LpPermissionNode(
                    key: 'essentials.back',
                    value: true,
                    temporary: false,
                    expiryEpochSec: 0,
                  ),
                ],
        ),
    };

    _logs = [
      _makeLog(
        timestampMs: nowMs - 540000,
        level: 'INFO',
        logger: 'Paper',
        message: 'Starting minecraft server version 1.21.4 (Paper-192)',
      ),
      _makeLog(
        timestampMs: nowMs - 510000,
        level: 'INFO',
        logger: 'Vault',
        message: '[Economy] Essentials Economy found: Waiting -> Hooked successfully',
      ),
      _makeLog(
        timestampMs: nowMs - 495000,
        level: 'INFO',
        logger: 'LuckPerms',
        message: 'Loaded 6 permission groups & synced SQL storage in 42ms',
      ),
      _makeLog(
        timestampMs: nowMs - 480000,
        level: 'INFO',
        logger: 'HaiLanConnect',
        message: 'Bridge HTTP & WebSocket server listening on 0.0.0.0:25580 (Vault + LuckPerms linked)',
      ),
      _makeLog(
        timestampMs: nowMs - 390000,
        level: 'INFO',
        logger: 'Server',
        message: 'Done (4.82s)! For help, type "help"',
      ),
      _makeLog(
        timestampMs: nowMs - 260000,
        level: 'INFO',
        logger: 'Server',
        message: 'Hakimi_MC joined the game (world: 128, 72, -244)',
      ),
      _makeLog(
        timestampMs: nowMs - 210000,
        level: 'INFO',
        logger: 'Server',
        message: 'Sakura_Tea joined the game',
      ),
      _makeLog(
        timestampMs: nowMs - 165000,
        level: 'WARN',
        logger: 'PaperWatchdog',
        message: 'Chunk [-14, 22] in world_nether took 31.4ms (82 entities)',
      ),
      _makeLog(
        timestampMs: nowMs - 120000,
        level: 'INFO',
        logger: 'Vault',
        message: 'Transaction: Sakura_Tea paid Alex_Builder \$1,200.00 (ShopChest)',
      ),
      _makeLog(
        timestampMs: nowMs - 78000,
        level: 'INFO',
        logger: 'LuckPerms',
        message: 'Updated group "mvp" metadata prefix -> "&b[MVP] "',
      ),
      _makeLog(
        timestampMs: nowMs - 35000,
        level: 'INFO',
        logger: 'Chat',
        message: '<Steve_CN> 主城交易所刚补完货，欢迎来逛！',
      ),
      _makeLog(
        timestampMs: nowMs - 14000,
        level: 'INFO',
        logger: 'HaiLanConnect',
        message: 'Android client connected via WSS (demo.hailan.mc · 21ms)',
      ),
    ];
  }

  /// Pre-generates smooth historical telemetry points so sparklines look rich immediately.
  List<MetricSample> generateInitialHistory({int count = 26}) {
    final now = DateTime.now();
    final samples = <MetricSample>[];
    for (int i = count - 1; i >= 0; i--) {
      final step = i;
      final sysCpu = (31.0 + 9.5 * math.sin(step * 0.38) + 4.2 * math.cos(step * 0.71))
          .clamp(12.0, 78.0);
      final procCpu = (sysCpu * 0.66 + 2.5 * math.sin(step * 0.55)).clamp(8.0, 60.0);
      final vpsRam = (43.5 + 2.8 * math.sin(step * 0.24)).clamp(32.0, 72.0);
      final jvmHeap = (49.0 + 6.5 * math.sin(step * 0.31)).clamp(34.0, 76.0);
      samples.add(
        MetricSample(
          timestamp: now.subtract(Duration(milliseconds: i * 1500)),
          systemCpu: sysCpu,
          processCpu: procCpu,
          vpsRamPercent: vpsRam,
          jvmHeapPercent: jvmHeap,
          tps: 19.96,
        ),
      );
    }
    return samples;
  }

  OverviewData buildOverview({bool advanceTick = false}) {
    if (advanceTick) {
      _tick++;
      _serverUptimeMs += 1500;
      _vpsUptimeMs += 1500;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final t = _tick * 0.42;
    final sysCpu = (33.4 + 10.2 * math.sin(t) + 4.8 * math.cos(t * 1.7)).clamp(14.0, 82.0);
    final procCpu = (sysCpu * 0.68 + 2.4 * math.sin(t * 1.3)).clamp(9.0, 62.0);

    const totalRam = 16 * 1024 * 1024 * 1024;
    final ramRatio = (0.442 + 0.024 * math.sin(t * 0.55)).clamp(0.35, 0.72);
    final usedRam = (totalRam * ramRatio).round();

    const maxHeap = 8 * 1024 * 1024 * 1024;
    final heapRatio = (0.515 + 0.068 * math.sin(t * 0.72)).clamp(0.36, 0.78);
    final usedHeap = (maxHeap * heapRatio).round();

    const swapTotal = 4 * 1024 * 1024 * 1024;
    const swapUsed = 384 * 1024 * 1024;

    final tps1m = (19.98 - 0.14 * math.max(0.0, math.sin(t * 0.9))).clamp(19.4, 20.0);
    final mspt = 12.4 + 3.6 * (0.5 + 0.5 * math.sin(t * 1.1));

    return OverviewData(
      timestampMs: nowMs,
      server: ServerMetricsInfo(
        name: '海蓝生存服',
        version: 'git-Paper-192 (MC: 1.21.4)',
        bukkitVersion: 'Paper 1.21.4',
        motd: '海蓝原版生存 · 液态玻璃远程运维',
        port: 25565,
        onlinePlayers: _onlinePlayers.length,
        maxPlayers: 100,
        tps1m: tps1m,
        tps5m: 19.95,
        tps15m: 19.97,
        mspt: mspt,
        uptimeMs: _serverUptimeMs,
        startedAtEpochMs: nowMs - _serverUptimeMs,
        worldsCount: 3,
        loadedChunks: 1482 + (_tick % 17) * 3,
        totalEntities: 642 + (_tick % 23) * 4,
      ),
      vps: VpsMetricsInfo(
        osName: 'Ubuntu 24.04.2 LTS',
        osArch: 'amd64',
        hostname: 'hk-node-01',
        cpuCores: 8,
        systemCpuPercent: sysCpu,
        processCpuPercent: procCpu,
        loadAvg1m: 1.28 + 0.34 * math.sin(t),
        loadAvg5m: 1.16,
        loadAvg15m: 1.04,
        totalMemoryBytes: totalRam,
        usedMemoryBytes: usedRam,
        availableMemoryBytes: totalRam - usedRam,
        memoryUsagePercent: ramRatio * 100.0,
        swapTotalBytes: swapTotal,
        swapUsedBytes: swapUsed,
        vpsUptimeMs: _vpsUptimeMs,
      ),
      jvm: JvmMetricsInfo(
        javaVersion: '21.0.5',
        heapUsedBytes: usedHeap,
        heapCommittedBytes: (maxHeap * 0.72).round(),
        heapMaxBytes: maxHeap,
        heapUsagePercent: heapRatio * 100.0,
        threadCount: 94,
      ),
      integrations: const IntegrationsInfo(
        vaultAvailable: true,
        economyProvider: 'EssentialsX Economy',
        currencySingular: '金币',
        currencyPlural: '金币',
        luckPermsAvailable: true,
      ),
      heatmap: _buildDemoHeatmap(nowMs),
      auth: const AuthInfo(tokenId: 'demo-admin', role: AuthRole.admin),
    );
  }

  HeatmapData _buildDemoHeatmap(int nowMs) {
    // 60 live rolling load samples (5x12 matrix)
    final recent = <HeatmapPoint>[];
    for (int i = 59; i >= 0; i--) {
      final step = _tick - i;
      final s = step * 0.42;
      final cpu = (33.4 + 13.5 * math.sin(s) + 6.5 * math.cos(s * 1.7)).clamp(10.0, 88.0);
      final ram = (44.0 + 4.5 * math.sin(s * 0.55)).clamp(32.0, 74.0);
      final tps = (19.98 - 0.16 * math.max(0.0, math.sin(s * 0.9))).clamp(19.2, 20.0);
      final intensity = ((cpu / 100.0) * 0.65 + (ram / 100.0) * 0.25 + 0.10).clamp(0.05, 0.98);
      recent.add(
        HeatmapPoint(
          timestampMs: nowMs - i * 2000,
          cpu: double.parse(cpu.toStringAsFixed(1)),
          ram: double.parse(ram.toStringAsFixed(1)),
          tps: double.parse(tps.toStringAsFixed(2)),
          players: _onlinePlayers.length,
          intensity: double.parse(intensity.toStringAsFixed(2)),
        ),
      );
    }

    // 7 days x 12 two-hour slots (84 cells) modeling authentic MC evening & weekend peaks
    const timeCurve = [
      0.16, 0.08, 0.05, 0.08, // 00h - 08h (quiet late night / morning)
      0.22, 0.36, 0.44, 0.52, // 08h - 16h (daytime steady)
      0.66, 0.88, 0.94, 0.58, // 16h - 24h (prime evening peak!)
    ];
    const dayWeight = [0.76, 0.72, 0.80, 0.78, 0.92, 1.08, 1.02]; // Fri/Sat/Sun busiest

    final weekly = <WeeklyHeatmapCell>[];
    for (int d = 0; d < 7; d++) {
      for (int slot = 0; slot < 12; slot++) {
        final wave = 0.09 * math.sin(d * 1.7 + slot * 0.95);
        final raw = (timeCurve[slot] * dayWeight[d] + wave).clamp(0.0, 1.0);
        // Leave a couple of quiet 04:00-06:00 slots genuinely idle (0) for visual breathing room
        final idle = slot == 2 && (d == 1 || d == 3);
        final intensity = idle ? 0.0 : double.parse(raw.toStringAsFixed(2));
        final peakPlayers = idle ? 0 : (raw * 24).round().clamp(1, 28);
        final avgCpu = idle ? 0.0 : double.parse((12.0 + raw * 46.0).toStringAsFixed(1));
        weekly.add(
          WeeklyHeatmapCell(
            day: d,
            slot: slot,
            intensity: intensity,
            peakPlayers: peakPlayers,
            avgCpu: avgCpu,
            samples: idle ? 0 : 120 + (d * 17 + slot * 9) % 80,
          ),
        );
      }
    }

    return HeatmapData(
      recent: recent,
      weeklyRows: 7,
      weeklyCols: 12,
      weekly: weekly,
    );
  }

  int nextSimulatedLatencyMs() => 19 + ((_tick * 7) % 11);

  ConsoleLogEntry? maybeEmitAmbientLog() {
    if (_tick % 4 != 0) return null;
    const pool = [
      ('INFO', 'Server', '<Sakura_Tea> 地狱交通冰道刚铺通，速度超快！'),
      ('INFO', 'Vault', 'Auto-save economy ledger complete (8 active accounts)'),
      ('INFO', 'Server', 'Automatic world backup snapshot completed in 182ms'),
      ('WARN', 'Paper', 'Entity activation range adjusted for world_the_end (14.2ms)'),
      ('INFO', 'LuckPerms', 'Synchronized group permissions cache across context'),
    ];
    final picked = pool[(_tick ~/ 4) % pool.length];
    final entry = _makeLog(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: picked.$1,
      logger: picked.$2,
      message: picked.$3,
    );
    _appendLog(entry);
    return entry;
  }

  void _appendLog(ConsoleLogEntry entry) {
    _logs.add(entry);
    if (_logs.length > 400) _logs.removeAt(0);
    onLogGenerated?.call(entry);
  }

  static String _fmtCurrency(double amount) {
    final neg = amount < 0;
    final abs = amount.abs();
    final fixed = abs.toStringAsFixed(2);
    final parts = fixed.split('.');
    final digits = parts[0];
    final buf = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return '${neg ? '-' : ''}\$${buf.toString()}.${parts[1]}';
  }

  int _findOnlineIdx(String query) {
    final q = query.trim().toLowerCase();
    return _onlinePlayers.indexWhere(
      (p) => p.uuid.toLowerCase() == q || p.name.toLowerCase() == q,
    );
  }

  @override
  Future<OverviewData> fetchOverview() async => buildOverview(advanceTick: false);

  @override
  Future<PlayersOverview> fetchPlayers() async => PlayersOverview(
        onlineCount: _onlinePlayers.length,
        maxPlayers: 100,
        online: List<PlayerInfo>.from(_onlinePlayers),
        banned: List<BannedPlayerInfo>.from(_bannedPlayers),
      );

  @override
  Future<PlayerInfo> lookupPlayer(String query) async {
    final idx = _findOnlineIdx(query);
    if (idx >= 0) return _onlinePlayers[idx];
    throw ApiException(404, '演示模式未找到玩家 "$query"（试试输入 Hakimi_MC 或 Steve_CN）');
  }

  @override
  Future<String> playerAction({
    required String action,
    String target = '',
    String reason = '',
    String value = '',
    int durationMinutes = 0,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (action == 'broadcast') {
      _appendLog(_makeLog(
        timestampMs: nowMs,
        level: 'INFO',
        logger: 'Broadcast',
        message: '[全服公告] $value',
      ));
      return '演示模式：已广播全服公告';
    }
    if (action == 'unban') {
      final before = _bannedPlayers.length;
      _bannedPlayers.removeWhere(
        (b) => b.uuid == target || b.name.toLowerCase() == target.toLowerCase(),
      );
      if (_bannedPlayers.length < before) {
        final effectiveReason = reason.trim().isEmpty ? '管理员解封' : reason.trim();
        _appendLog(_makeLog(
          timestampMs: nowMs,
          level: 'INFO',
          logger: 'BanManager',
          message: 'Unbanned player $target ($effectiveReason) [demo]',
        ));
        return '已解除封禁 $target（理由: $effectiveReason）';
      }
      throw ApiException(404, '未在封禁列表中找到 $target');
    }

    final idx = _findOnlineIdx(target);
    if (idx < 0) throw ApiException(404, '未找到在线玩家 $target');
    final p = _onlinePlayers[idx];

    switch (action) {
      case 'gamemode':
        final gm = value.toUpperCase();
        _onlinePlayers[idx] = _copyPlayer(p, gameMode: gm);
        _appendLog(_makeLog(
          timestampMs: nowMs,
          level: 'INFO',
          logger: 'Server',
          message: 'Set ${p.name} game mode to $gm',
        ));
        return '已将 ${p.name} 游戏模式切换为 $gm';
      case 'heal':
        _onlinePlayers[idx] = _copyPlayer(p, health: p.maxHealth, foodLevel: 20);
        return '已为 ${p.name} 恢复满血和饱食度';
      case 'op':
        _onlinePlayers[idx] = _copyPlayer(p, op: true);
        return '已授予 ${p.name} 管理员权限 (OP)';
      case 'deop':
        _onlinePlayers[idx] = _copyPlayer(p, op: false);
        return '已取消 ${p.name} 的 OP 权限';
      case 'msg':
        _appendLog(_makeLog(
          timestampMs: nowMs,
          level: 'INFO',
          logger: 'Msg',
          message: '[Console -> ${p.name}] $value',
        ));
        return '已发送私信给 ${p.name}';
      case 'tp':
        return '已将 ${p.name} 传送至 $value';
      case 'kick':
        _onlinePlayers.removeAt(idx);
        _appendLog(_makeLog(
          timestampMs: nowMs,
          level: 'WARN',
          logger: 'Server',
          message: '${p.name} was kicked: ${reason.isEmpty ? "Kicked by admin" : reason}',
        ));
        return '已踢出玩家 ${p.name}';
      case 'ban':
        _onlinePlayers.removeAt(idx);
        _bannedPlayers.insert(
          0,
          BannedPlayerInfo(
            uuid: p.uuid,
            name: p.name,
            reason: reason.isEmpty ? '违反服务器规则' : reason,
            source: 'HaiLanConnect Demo',
            createdAt: nowMs,
            expiresAt: durationMinutes > 0
                ? nowMs + Duration(minutes: durationMinutes).inMilliseconds
                : 0,
          ),
        );
        _appendLog(_makeLog(
          timestampMs: nowMs,
          level: 'WARN',
          logger: 'BanManager',
          message: 'Banned ${p.name} (${reason.isEmpty ? "No reason" : reason})',
        ));
        return '已封禁玩家 ${p.name}';
      default:
        return '演示模式：已执行操作 $action';
    }
  }

  @override
  Future<EconomyTopResponse> fetchEconomyTop({int limit = 40}) async {
    final sorted = List<PlayerInfo>.from(_onlinePlayers)
      ..sort((a, b) => (b.balance ?? 0).compareTo(a.balance ?? 0));
    final entries = <EconomyRankEntry>[];
    for (int i = 0; i < sorted.length && i < limit; i++) {
      final p = sorted[i];
      final bal = p.balance ?? 0.0;
      entries.add(
        EconomyRankEntry(
          rank: i + 1,
          uuid: p.uuid,
          name: p.name,
          online: p.online,
          balance: bal,
          formatted: p.balanceFormatted.isNotEmpty ? p.balanceFormatted : _fmtCurrency(bal),
        ),
      );
    }
    return EconomyTopResponse(
      status: const EconomyStatus(
        available: true,
        provider: 'EssentialsX Economy',
        currencySingular: '金币',
        currencyPlural: '金币',
      ),
      entries: entries,
    );
  }

  @override
  Future<Map<String, dynamic>> modifyEconomy({
    required String player,
    required String operation,
    required double amount,
  }) async {
    final idx = _findOnlineIdx(player);
    if (idx < 0) throw ApiException(404, '未找到玩家 $player');
    final p = _onlinePlayers[idx];
    final current = p.balance ?? 0.0;
    final double next = switch (operation) {
      'add' => current + amount,
      'remove' => math.max(0.0, current - amount),
      _ => amount,
    };
    final formatted = _fmtCurrency(next);
    _onlinePlayers[idx] = _copyPlayer(p, balance: next, balanceFormatted: formatted);
    _appendLog(_makeLog(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: 'INFO',
      logger: 'Vault',
      message: 'Economy $operation ${_fmtCurrency(amount)} for ${p.name} -> $formatted',
    ));
    return {'newBalance': next, 'formatted': formatted};
  }

  @override
  Future<List<LpGroupInfo>> fetchLuckPermsGroups() async {
    final copy = List<LpGroupInfo>.from(_groups)
      ..sort((a, b) => b.weight.compareTo(a.weight));
    return copy;
  }

  @override
  Future<LpGroupInfo> createLuckPermsGroup({
    required String name,
    int weight = 0,
  }) async {
    final clean = name.trim().toLowerCase();
    if (_groups.any((g) => g.name == clean)) {
      throw ApiException(409, '权限组 $clean 已存在');
    }
    final created = LpGroupInfo(
      name: clean,
      displayName: clean,
      weight: weight,
      prefix: '',
      suffix: '',
      parents: const ['default'],
      permissionCount: 0,
      permissions: const [],
    );
    _groups.add(created);
    return created;
  }

  @override
  Future<void> deleteLuckPermsGroup(String name) async {
    _groups.removeWhere((g) => g.name == name);
  }

  @override
  Future<LpGroupInfo> modifyLuckPermsGroup({
    required String group,
    required String action,
    String node = '',
    bool value = true,
    int priority = 100,
    int durationSeconds = 0,
  }) async {
    final idx = _groups.indexWhere((g) => g.name == group);
    if (idx < 0) throw ApiException(404, '未找到权限组 $group');
    final g = _groups[idx];
    var perms = List<LpPermissionNode>.from(g.permissions);
    var parents = List<String>.from(g.parents);
    var weight = g.weight;
    var prefix = g.prefix;
    var suffix = g.suffix;

    switch (action) {
      case 'set_weight':
        weight = priority;
        break;
      case 'set_prefix':
        prefix = node;
        break;
      case 'set_suffix':
        suffix = node;
        break;
      case 'add_perm':
      case 'set_perm':
        LpPermissionNode? existing;
        for (final p in perms) {
          if (p.key.toLowerCase() == node.toLowerCase()) {
            existing = p;
            break;
          }
        }
        perms.removeWhere((p) => p.key.toLowerCase() == node.toLowerCase());
        final keepExistingExpiry = action == 'set_perm' && durationSeconds <= 0 && existing != null;
        final exp = durationSeconds > 0
            ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + durationSeconds
            : (keepExistingExpiry ? existing.expiryEpochSec : 0);
        perms.add(
          LpPermissionNode(
            key: existing?.key ?? node,
            value: value,
            temporary: durationSeconds > 0 || (keepExistingExpiry && existing.temporary),
            expiryEpochSec: exp,
          ),
        );
        perms.sort((a, b) => a.key.compareTo(b.key));
        break;
      case 'remove_perm':
        perms.removeWhere((p) => p.key == node);
        break;
      case 'add_parent':
        if (!parents.contains(node)) parents.add(node);
        break;
      case 'remove_parent':
        parents.remove(node);
        break;
    }

    final updated = LpGroupInfo(
      name: g.name,
      displayName: g.displayName,
      weight: weight,
      prefix: prefix,
      suffix: suffix,
      parents: parents,
      permissionCount: perms.length,
      permissions: perms,
    );
    _groups[idx] = updated;
    return updated;
  }

  @override
  Future<LpUserDetails> fetchLuckPermsUser(String player) async {
    final idx = _findOnlineIdx(player);
    if (idx < 0) throw ApiException(404, '未找到玩家 $player 的 LuckPerms 数据');
    final p = _onlinePlayers[idx];
    return _lpUsers[p.uuid]!;
  }

  @override
  Future<LpUserDetails> modifyLuckPermsUser({
    required String player,
    required String action,
    String target = '',
    bool value = true,
    int priority = 100,
    int durationSeconds = 0,
  }) async {
    final idx = _findOnlineIdx(player);
    if (idx < 0) throw ApiException(404, '未找到玩家 $player');
    final p = _onlinePlayers[idx];
    final cur = _lpUsers[p.uuid]!;
    var primary = cur.primaryGroup;
    var prefix = cur.prefix;
    var suffix = cur.suffix;
    var groups = List<LpInheritedGroup>.from(cur.groups);
    var perms = List<LpPermissionNode>.from(cur.permissions);

    final expSec = durationSeconds > 0
        ? (DateTime.now().millisecondsSinceEpoch ~/ 1000) + durationSeconds
        : 0;

    switch (action) {
      case 'set_primary_group':
        primary = target;
        if (!groups.any((g) => g.group == target)) {
          groups.insert(
            0,
            LpInheritedGroup(group: target, temporary: false, expiryEpochSec: 0),
          );
        }
        _onlinePlayers[idx] = _copyPlayer(p, primaryGroup: target);
        break;
      case 'add_group':
        groups.removeWhere((g) => g.group == target);
        groups.add(
          LpInheritedGroup(
            group: target,
            temporary: durationSeconds > 0,
            expiryEpochSec: expSec,
          ),
        );
        break;
      case 'remove_group':
        groups.removeWhere((g) => g.group == target);
        break;
      case 'add_perm':
      case 'set_perm':
        LpPermissionNode? existing;
        for (final n in perms) {
          if (n.key.toLowerCase() == target.toLowerCase()) {
            existing = n;
            break;
          }
        }
        perms.removeWhere((n) => n.key.toLowerCase() == target.toLowerCase());
        final keepExistingExpiry = action == 'set_perm' && durationSeconds <= 0 && existing != null;
        perms.add(
          LpPermissionNode(
            key: existing?.key ?? target,
            value: value,
            temporary: durationSeconds > 0 || (keepExistingExpiry && existing.temporary),
            expiryEpochSec: durationSeconds > 0
                ? expSec
                : (keepExistingExpiry ? existing.expiryEpochSec : 0),
          ),
        );
        perms.sort((a, b) => a.key.compareTo(b.key));
        break;
      case 'remove_perm':
        perms.removeWhere((n) => n.key == target);
        break;
      case 'set_prefix':
        prefix = target;
        _onlinePlayers[idx] = _copyPlayer(p, prefix: target);
        break;
      case 'clear_prefix':
        prefix = '';
        _onlinePlayers[idx] = _copyPlayer(p, prefix: '');
        break;
      case 'set_suffix':
        suffix = target;
        break;
      case 'clear_suffix':
        suffix = '';
        break;
    }

    final updated = LpUserDetails(
      uuid: cur.uuid,
      username: cur.username,
      primaryGroup: primary,
      prefix: prefix,
      suffix: suffix,
      groups: groups,
      permissions: perms,
    );
    _lpUsers[p.uuid] = updated;
    return updated;
  }

  WhitelistOverview _buildWhitelistOverview() {
    final sorted = List<WhitelistEntry>.from(_whitelistPlayers)
      ..sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return WhitelistOverview(
      enabled: _whitelistEnabled,
      enforced: _whitelistEnforced,
      count: sorted.length,
      players: sorted,
    );
  }

  @override
  Future<WhitelistOverview> fetchWhitelist() async => _buildWhitelistOverview();

  @override
  Future<WhitelistOverview> updateWhitelistSettings({
    bool? enabled,
    bool? enforced,
  }) async {
    if (enabled != null) _whitelistEnabled = enabled;
    if (enforced != null) _whitelistEnforced = enforced;
    _appendLog(_makeLog(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: 'INFO',
      logger: 'Whitelist',
      message: 'Whitelist updated: enabled=$_whitelistEnabled, enforced=$_whitelistEnforced (demo)',
    ));
    return _buildWhitelistOverview();
  }

  @override
  Future<WhitelistOverview> addWhitelistPlayer(String player) async {
    final clean = player.trim();
    if (clean.isEmpty) {
      throw const ApiException(400, '玩家名称或 UUID 不能为空');
    }
    final already = _whitelistPlayers.any(
      (e) => e.name.toLowerCase() == clean.toLowerCase() || e.uuid.toLowerCase() == clean.toLowerCase(),
    );
    if (!already) {
      final onlineIdx = _findOnlineIdx(clean);
      if (onlineIdx >= 0) {
        final p = _onlinePlayers[onlineIdx];
        _whitelistPlayers.add(
          WhitelistEntry(
            uuid: p.uuid,
            name: p.name,
            online: true,
            op: p.op,
            lastSeen: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      } else {
        final suffix = (_whitelistPlayers.length + 10).toRadixString(16).padLeft(4, '0');
        _whitelistPlayers.add(
          WhitelistEntry(
            uuid: '7f2e91a0-4c1b-4b68-9f11-8a2c3d4e$suffix',
            name: clean,
            online: false,
            op: false,
            lastSeen: 0,
          ),
        );
      }
      _appendLog(_makeLog(
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        level: 'INFO',
        logger: 'Whitelist',
        message: 'Added $clean to server whitelist (demo)',
      ));
    }
    return _buildWhitelistOverview();
  }

  @override
  Future<WhitelistOverview> removeWhitelistPlayer(String player) async {
    final clean = player.trim().toLowerCase();
    final before = _whitelistPlayers.length;
    _whitelistPlayers.removeWhere(
      (e) => e.uuid.toLowerCase() == clean || e.name.toLowerCase() == clean,
    );
    if (_whitelistPlayers.length == before) {
      throw ApiException(404, '白名单中未找到该玩家: $player');
    }
    _appendLog(_makeLog(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: 'INFO',
      logger: 'Whitelist',
      message: 'Removed $player from server whitelist (demo)',
    ));
    return _buildWhitelistOverview();
  }

  @override
  Future<List<ConsoleLogEntry>> fetchConsoleHistory({int limit = 200}) async {
    if (_logs.length <= limit) return List<ConsoleLogEntry>.from(_logs);
    return _logs.sublist(_logs.length - limit);
  }

  @override
  Future<String> sendConsoleCommand(String command) async {
    final clean = command.trim().replaceFirst(RegExp(r'^/'), '');
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _appendLog(_makeLog(
      timestampMs: nowMs,
      level: 'INFO',
      logger: 'RemoteCmd',
      message: '> /$clean',
    ));

    final lower = clean.toLowerCase();
    String reply;
    if (lower == 'tps') {
      reply = 'TPS from last 1m, 5m, 15m: *20.0, *19.95, *19.97 (MSPT: 12.6ms)';
    } else if (lower == 'list') {
      reply =
          'There are ${_onlinePlayers.length} of a max of 100 players online: ${_onlinePlayers.map((e) => e.name).join(", ")}';
    } else if (lower == 'gc') {
      reply = 'Uptime: 3d 14h 22m | TPS: 20.0 | Heap: 4.1 GB / 8.0 GB | Chunks: 1488';
    } else if (lower == 'save-all') {
      reply = 'Saved the game (3 worlds flushed in 94ms)';
    } else if (lower.startsWith('lp')) {
      reply = '[LP] Synced ${_groups.length} groups and ${_onlinePlayers.length} online users.';
    } else if (lower.startsWith('whitelist')) {
      reply = 'Whitelist is currently disabled (0 entries).';
    } else {
      reply = 'Executed "/$clean" on main server thread (Demo Mode).';
    }

    _appendLog(_makeLog(
      timestampMs: nowMs + 20,
      level: 'INFO',
      logger: 'Server',
      message: reply,
    ));
    return '演示指令已执行';
  }

  static PlayerInfo _copyPlayer(
    PlayerInfo p, {
    bool? op,
    double? health,
    int? foodLevel,
    String? gameMode,
    double? balance,
    String? balanceFormatted,
    String? primaryGroup,
    String? prefix,
  }) {
    return PlayerInfo(
      uuid: p.uuid,
      name: p.name,
      displayName: p.displayName,
      online: p.online,
      op: op ?? p.op,
      world: p.world,
      x: p.x,
      y: p.y,
      z: p.z,
      health: health ?? p.health,
      maxHealth: p.maxHealth,
      foodLevel: foodLevel ?? p.foodLevel,
      level: p.level,
      gameMode: gameMode ?? p.gameMode,
      ping: p.ping,
      ip: p.ip,
      balance: balance ?? p.balance,
      balanceFormatted: balanceFormatted ?? p.balanceFormatted,
      primaryGroup: primaryGroup ?? p.primaryGroup,
      prefix: prefix ?? p.prefix,
    );
  }
}
