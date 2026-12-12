class PlayerInfo {
  final String uuid;
  final String name;
  final String displayName;
  final bool online;
  final double health;
  final double maxHealth;
  final int foodLevel;
  final int level;
  final String gameMode;
  final int ping;
  final String world;
  final double x;
  final double y;
  final double z;
  final String ip;
  final bool op;
  final bool banned;
  final double? balance;
  final String balanceFormatted;
  final String primaryGroup;
  final String prefix;
  final String suffix;
  final int firstPlayed;
  final int lastSeen;

  const PlayerInfo({
    required this.uuid,
    required this.name,
    required this.displayName,
    required this.online,
    this.health = 20,
    this.maxHealth = 20,
    this.foodLevel = 20,
    this.level = 0,
    this.gameMode = 'SURVIVAL',
    this.ping = 0,
    this.world = '',
    this.x = 0,
    this.y = 0,
    this.z = 0,
    this.ip = '',
    this.op = false,
    this.banned = false,
    this.balance,
    this.balanceFormatted = '',
    this.primaryGroup = '',
    this.prefix = '',
    this.suffix = '',
    this.firstPlayed = 0,
    this.lastSeen = 0,
  });

  factory PlayerInfo.fromJson(Map<String, dynamic> json) {
    return PlayerInfo(
      uuid: (json['uuid'] ?? '').toString(),
      name: (json['name'] ?? 'Unknown').toString(),
      displayName: (json['displayName'] ?? json['name'] ?? 'Unknown').toString(),
      online: json['online'] == true,
      health: _numToDouble(json['health'], 20),
      maxHealth: _numToDouble(json['maxHealth'], 20),
      foodLevel: _numToInt(json['foodLevel'], 20),
      level: _numToInt(json['level'], 0),
      gameMode: (json['gameMode'] ?? 'SURVIVAL').toString(),
      ping: _numToInt(json['ping'], 0),
      world: (json['world'] ?? '').toString(),
      x: _numToDouble(json['x'], 0),
      y: _numToDouble(json['y'], 0),
      z: _numToDouble(json['z'], 0),
      ip: (json['ip'] ?? '').toString(),
      op: json['op'] == true,
      banned: json['banned'] == true,
      balance: json['balance'] == null ? null : _numToDouble(json['balance'], 0),
      balanceFormatted: (json['balanceFormatted'] ?? '').toString(),
      primaryGroup: (json['primaryGroup'] ?? '').toString(),
      prefix: (json['prefix'] ?? '').toString(),
      suffix: (json['suffix'] ?? '').toString(),
      firstPlayed: _numToInt(json['firstPlayed'], 0),
      lastSeen: _numToInt(json['lastSeen'], 0),
    );
  }
}

class BannedPlayerInfo {
  final String name;
  final String uuid;
  final String reason;
  final String source;
  final String provider;
  final int createdAt;
  final int expiresAt;

  const BannedPlayerInfo({
    required this.name,
    required this.uuid,
    required this.reason,
    required this.source,
    this.provider = 'Vanilla',
    required this.createdAt,
    required this.expiresAt,
  });

  bool get isPermanent => expiresAt <= 0;

  factory BannedPlayerInfo.fromJson(Map<String, dynamic> json) {
    final prov = (json['provider'] ?? 'Vanilla').toString().trim();
    return BannedPlayerInfo(
      name: (json['name'] ?? 'Unknown').toString(),
      uuid: (json['uuid'] ?? '').toString(),
      reason: (json['reason'] ?? '').toString(),
      source: (json['source'] ?? 'Server').toString(),
      provider: prov.isEmpty ? 'Vanilla' : prov,
      createdAt: _numToInt(json['createdAt'], 0),
      expiresAt: _numToInt(json['expiresAt'], 0),
    );
  }
}

class PlayersOverview {
  final int onlineCount;
  final int maxPlayers;
  final String banProvider;
  final List<PlayerInfo> online;
  final List<BannedPlayerInfo> banned;

  const PlayersOverview({
    required this.onlineCount,
    required this.maxPlayers,
    this.banProvider = 'Vanilla',
    required this.online,
    required this.banned,
  });

  factory PlayersOverview.fromJson(Map<String, dynamic> json) {
    final onlineRaw = json['online'] as List? ?? const [];
    final bannedRaw = json['banned'] as List? ?? const [];
    final bp = (json['banProvider'] ?? 'Vanilla').toString().trim();
    return PlayersOverview(
      onlineCount: _numToInt(json['onlineCount'], onlineRaw.length),
      maxPlayers: _numToInt(json['maxPlayers'], 20),
      banProvider: bp.isEmpty ? 'Vanilla' : bp,
      online: onlineRaw
          .whereType<Map>()
          .map((e) => PlayerInfo.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      banned: bannedRaw
          .whereType<Map>()
          .map((e) => BannedPlayerInfo.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

int _numToInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '') ?? fallback;
}

double _numToDouble(dynamic v, double fallback) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? fallback;
}
