enum AuthRole {
  viewer,
  moderator,
  admin;

  static AuthRole fromWire(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'admin':
      case 'owner':
      case 'operator':
        return AuthRole.admin;
      case 'moderator':
      case 'mod':
      case 'staff':
        return AuthRole.moderator;
      default:
        return AuthRole.viewer;
    }
  }

  String get labelZh => switch (this) {
        AuthRole.viewer => '只读',
        AuthRole.moderator => '运维',
        AuthRole.admin => '管理员',
      };

  bool get canReadConsole => this == AuthRole.admin;
  bool get canExecuteConsole => this == AuthRole.admin;
  bool get canModeratePlayers => this == AuthRole.moderator || this == AuthRole.admin;
  bool get canManageOp => this == AuthRole.admin;
  bool get canModifyEconomy => this == AuthRole.admin;
  bool get canModifyLuckPerms => this == AuthRole.admin;
}

class AuthInfo {
  final String tokenId;
  final AuthRole role;

  const AuthInfo({
    required this.tokenId,
    required this.role,
  });

  factory AuthInfo.fromJson(Map<String, dynamic> json) {
    return AuthInfo(
      tokenId: (json['tokenId'] ?? 'default').toString(),
      role: AuthRole.fromWire(json['role']?.toString()),
    );
  }
}

class MetricSample {
  final DateTime timestamp;
  final double systemCpu;
  final double processCpu;
  final double vpsRamPercent;
  final double jvmHeapPercent;
  final double tps;
  final int onlinePlayers;

  const MetricSample({
    required this.timestamp,
    required this.systemCpu,
    required this.processCpu,
    required this.vpsRamPercent,
    required this.jvmHeapPercent,
    required this.tps,
    this.onlinePlayers = 0,
  });
}

class HeatmapPoint {
  final int timestampMs;
  final double cpu;
  final double ram;
  final double tps;
  final int players;
  final double intensity;

  const HeatmapPoint({
    required this.timestampMs,
    required this.cpu,
    required this.ram,
    required this.tps,
    required this.players,
    required this.intensity,
  });

  factory HeatmapPoint.fromJson(Map<String, dynamic> json) {
    return HeatmapPoint(
      timestampMs: _toInt(json['ts']),
      cpu: _toDouble(json['cpu']),
      ram: _toDouble(json['ram']),
      tps: _toDouble(json['tps'], 20.0),
      players: _toInt(json['players']),
      intensity: _toDouble(json['intensity']).clamp(0.0, 1.0),
    );
  }
}

class WeeklyHeatmapCell {
  final int day; // 0 = Mon .. 6 = Sun
  final int slot; // 0..11 (each slot = 2 hours)
  final double intensity; // 0.0 .. 1.0
  final int peakPlayers;
  final double avgCpu;
  final int samples;

  const WeeklyHeatmapCell({
    required this.day,
    required this.slot,
    required this.intensity,
    required this.peakPlayers,
    required this.avgCpu,
    required this.samples,
  });

  factory WeeklyHeatmapCell.fromJson(Map<String, dynamic> json) {
    return WeeklyHeatmapCell(
      day: _toInt(json['day']),
      slot: _toInt(json['slot']),
      intensity: _toDouble(json['intensity']).clamp(0.0, 1.0),
      peakPlayers: _toInt(json['peakPlayers']),
      avgCpu: _toDouble(json['avgCpu']),
      samples: _toInt(json['samples']),
    );
  }
}

class HeatmapData {
  final List<HeatmapPoint> recent;
  final int weeklyRows;
  final int weeklyCols;
  final List<WeeklyHeatmapCell> weekly;

  const HeatmapData({
    required this.recent,
    this.weeklyRows = 7,
    this.weeklyCols = 12,
    required this.weekly,
  });

  factory HeatmapData.fromJson(Map<String, dynamic> json) {
    final recentRaw = json['recent'] as List? ?? const [];
    final weeklyRaw = json['weekly'] as List? ?? const [];
    return HeatmapData(
      recent: recentRaw
          .whereType<Map>()
          .map((e) => HeatmapPoint.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      weeklyRows: _toInt(json['weeklyRows'], 7),
      weeklyCols: _toInt(json['weeklyCols'], 12),
      weekly: weeklyRaw
          .whereType<Map>()
          .map((e) => WeeklyHeatmapCell.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class OverviewData {
  final int timestampMs;
  final ServerMetricsInfo server;
  final VpsMetricsInfo vps;
  final JvmMetricsInfo jvm;
  final IntegrationsInfo integrations;
  final HeatmapData? heatmap;
  final AuthInfo? auth;

  const OverviewData({
    required this.timestampMs,
    required this.server,
    required this.vps,
    required this.jvm,
    required this.integrations,
    this.heatmap,
    this.auth,
  });

  factory OverviewData.fromJson(Map<String, dynamic> json) {
    final hmRaw = json['heatmap'];
    final authRaw = json['auth'];
    return OverviewData(
      timestampMs: _toInt(json['timestampMs']),
      server: ServerMetricsInfo.fromJson(_toMap(json['server'])),
      vps: VpsMetricsInfo.fromJson(_toMap(json['vps'])),
      jvm: JvmMetricsInfo.fromJson(_toMap(json['jvm'])),
      integrations: IntegrationsInfo.fromJson(_toMap(json['integrations'])),
      heatmap: hmRaw is Map ? HeatmapData.fromJson(Map<String, dynamic>.from(hmRaw)) : null,
      auth: authRaw is Map ? AuthInfo.fromJson(Map<String, dynamic>.from(authRaw)) : null,
    );
  }
}

class ServerMetricsInfo {
  final String name;
  final String version;
  final String bukkitVersion;
  final String motd;
  final int port;
  final int onlinePlayers;
  final int maxPlayers;
  final double tps1m;
  final double tps5m;
  final double tps15m;
  final double mspt;
  final int uptimeMs;
  final int startedAtEpochMs;
  final int worldsCount;
  final int loadedChunks;
  final int totalEntities;

  const ServerMetricsInfo({
    required this.name,
    required this.version,
    required this.bukkitVersion,
    required this.motd,
    required this.port,
    required this.onlinePlayers,
    required this.maxPlayers,
    required this.tps1m,
    required this.tps5m,
    required this.tps15m,
    required this.mspt,
    required this.uptimeMs,
    required this.startedAtEpochMs,
    required this.worldsCount,
    required this.loadedChunks,
    required this.totalEntities,
  });

  factory ServerMetricsInfo.fromJson(Map<String, dynamic> json) {
    return ServerMetricsInfo(
      name: (json['name'] ?? 'Paper Server').toString(),
      version: (json['version'] ?? '').toString(),
      bukkitVersion: (json['bukkitVersion'] ?? '').toString(),
      motd: (json['motd'] ?? '').toString(),
      port: _toInt(json['port'], 25565),
      onlinePlayers: _toInt(json['onlinePlayers']),
      maxPlayers: _toInt(json['maxPlayers'], 20),
      tps1m: _toDouble(json['tps1m'], 20.0),
      tps5m: _toDouble(json['tps5m'], 20.0),
      tps15m: _toDouble(json['tps15m'], 20.0),
      mspt: _toDouble(json['mspt']),
      uptimeMs: _toInt(json['uptimeMs']),
      startedAtEpochMs: _toInt(json['startedAtEpochMs']),
      worldsCount: _toInt(json['worldsCount']),
      loadedChunks: _toInt(json['loadedChunks']),
      totalEntities: _toInt(json['totalEntities']),
    );
  }
}

class VpsMetricsInfo {
  final String osName;
  final String osArch;
  final String hostname;
  final int cpuCores;
  final double systemCpuPercent;
  final double processCpuPercent;
  final double loadAvg1m;
  final double loadAvg5m;
  final double loadAvg15m;
  final int totalMemoryBytes;
  final int usedMemoryBytes;
  final int availableMemoryBytes;
  final double memoryUsagePercent;
  final int swapTotalBytes;
  final int swapUsedBytes;
  final int vpsUptimeMs;

  const VpsMetricsInfo({
    required this.osName,
    required this.osArch,
    required this.hostname,
    required this.cpuCores,
    required this.systemCpuPercent,
    required this.processCpuPercent,
    required this.loadAvg1m,
    required this.loadAvg5m,
    required this.loadAvg15m,
    required this.totalMemoryBytes,
    required this.usedMemoryBytes,
    required this.availableMemoryBytes,
    required this.memoryUsagePercent,
    required this.swapTotalBytes,
    required this.swapUsedBytes,
    required this.vpsUptimeMs,
  });

  factory VpsMetricsInfo.fromJson(Map<String, dynamic> json) {
    return VpsMetricsInfo(
      osName: (json['osName'] ?? 'Linux').toString(),
      osArch: (json['osArch'] ?? '').toString(),
      hostname: (json['hostname'] ?? '').toString(),
      cpuCores: _toInt(json['cpuCores'], 1),
      systemCpuPercent: _toDouble(json['systemCpuPercent']),
      processCpuPercent: _toDouble(json['processCpuPercent']),
      loadAvg1m: _toDouble(json['loadAvg1m']),
      loadAvg5m: _toDouble(json['loadAvg5m']),
      loadAvg15m: _toDouble(json['loadAvg15m']),
      totalMemoryBytes: _toInt(json['totalMemoryBytes']),
      usedMemoryBytes: _toInt(json['usedMemoryBytes']),
      availableMemoryBytes: _toInt(json['availableMemoryBytes']),
      memoryUsagePercent: _toDouble(json['memoryUsagePercent']),
      swapTotalBytes: _toInt(json['swapTotalBytes']),
      swapUsedBytes: _toInt(json['swapUsedBytes']),
      vpsUptimeMs: _toInt(json['vpsUptimeMs'], -1),
    );
  }
}

class JvmMetricsInfo {
  final int heapUsedBytes;
  final int heapCommittedBytes;
  final int heapMaxBytes;
  final double heapUsagePercent;
  final String javaVersion;
  final int threadCount;

  const JvmMetricsInfo({
    required this.heapUsedBytes,
    required this.heapCommittedBytes,
    required this.heapMaxBytes,
    required this.heapUsagePercent,
    required this.javaVersion,
    required this.threadCount,
  });

  factory JvmMetricsInfo.fromJson(Map<String, dynamic> json) {
    return JvmMetricsInfo(
      heapUsedBytes: _toInt(json['heapUsedBytes']),
      heapCommittedBytes: _toInt(json['heapCommittedBytes']),
      heapMaxBytes: _toInt(json['heapMaxBytes']),
      heapUsagePercent: _toDouble(json['heapUsagePercent']),
      javaVersion: (json['javaVersion'] ?? '21').toString(),
      threadCount: _toInt(json['threadCount']),
    );
  }
}

class IntegrationsInfo {
  final bool vaultAvailable;
  final String economyProvider;
  final String currencySingular;
  final String currencyPlural;
  final bool luckPermsAvailable;
  final String banProvider;

  const IntegrationsInfo({
    required this.vaultAvailable,
    required this.economyProvider,
    required this.currencySingular,
    required this.currencyPlural,
    required this.luckPermsAvailable,
    this.banProvider = 'Vanilla',
  });

  factory IntegrationsInfo.fromJson(Map<String, dynamic> json) {
    final bp = (json['banProvider'] ?? 'Vanilla').toString().trim();
    return IntegrationsInfo(
      vaultAvailable: json['vaultAvailable'] == true,
      economyProvider: (json['economyProvider'] ?? '').toString(),
      currencySingular: (json['currencySingular'] ?? '').toString(),
      currencyPlural: (json['currencyPlural'] ?? '').toString(),
      luckPermsAvailable: json['luckPermsAvailable'] == true,
      banProvider: bp.isEmpty ? 'Vanilla' : bp,
    );
  }
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double value = bytes.toDouble();
  int idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  final decimals = idx <= 1 ? 0 : (value >= 100 ? 1 : 2);
  return '${value.toStringAsFixed(decimals)} ${units[idx]}';
}

String formatDurationZh(int milliseconds) {
  if (milliseconds < 0) return '不支持';
  final totalSec = milliseconds ~/ 1000;
  final days = totalSec ~/ 86400;
  final hours = (totalSec % 86400) ~/ 3600;
  final minutes = (totalSec % 3600) ~/ 60;
  final seconds = totalSec % 60;
  if (days > 0) {
    return '$days天 $hours小时 $minutes分';
  }
  if (hours > 0) {
    return '$hours小时 $minutes分 $seconds秒';
  }
  if (minutes > 0) {
    return '$minutes分 $seconds秒';
  }
  return '$seconds秒';
}

Map<String, dynamic> _toMap(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return const {};
}

int _toInt(dynamic raw, [int fallback = 0]) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? fallback;
}

double _toDouble(dynamic raw, [double fallback = 0.0]) {
  if (raw is double) return raw;
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw?.toString() ?? '') ?? fallback;
}
