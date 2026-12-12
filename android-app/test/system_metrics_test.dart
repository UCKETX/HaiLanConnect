import 'package:flutter_test/flutter_test.dart';
import 'package:hailan_connect/models/system_metrics.dart';

void main() {
  group('AuthRole & OverviewData parsing', () {
    test('AuthRole parses fail-closed and maps permissions accurately', () {
      expect(AuthRole.fromWire('admin'), AuthRole.admin);
      expect(AuthRole.fromWire('MODERATOR'), AuthRole.moderator);
      expect(AuthRole.fromWire('viewer'), AuthRole.viewer);
      expect(AuthRole.fromWire('unexpected-role'), AuthRole.viewer);
      expect(AuthRole.fromWire(null), AuthRole.viewer);

      expect(AuthRole.viewer.canModeratePlayers, isFalse);
      expect(AuthRole.viewer.canReadConsole, isFalse);

      expect(AuthRole.moderator.canModeratePlayers, isTrue);
      expect(AuthRole.moderator.canManageOp, isFalse);
      expect(AuthRole.moderator.canModifyEconomy, isFalse);
      expect(AuthRole.moderator.canModifyLuckPerms, isFalse);
      expect(AuthRole.moderator.canReadConsole, isFalse);

      expect(AuthRole.admin.canExecuteConsole, isTrue);
      expect(AuthRole.admin.canManageOp, isTrue);
      expect(AuthRole.admin.canModifyEconomy, isTrue);
      expect(AuthRole.admin.canModifyLuckPerms, isTrue);
    });

    test('OverviewData parses server, vps, jvm, heatmap, and auth payloads', () {
      final overview = OverviewData.fromJson({
        'timestampMs': 1700000000000,
        'auth': {'tokenId': 'mod-phone', 'role': 'moderator'},
        'server': {
          'name': '海蓝生存服',
          'bukkitVersion': 'Paper 1.21.4',
          'onlinePlayers': 12,
          'maxPlayers': 100,
          'tps1m': 19.95,
          'mspt': 14.2,
          'uptimeMs': 3661000,
        },
        'vps': {
          'cpuCores': 8,
          'systemCpuPercent': 42.5,
          'memoryUsagePercent': 61.0,
          'totalMemoryBytes': 16 * 1024 * 1024 * 1024,
          'usedMemoryBytes': 8 * 1024 * 1024 * 1024,
        },
        'jvm': {
          'javaVersion': '21.0.5',
          'heapUsagePercent': 55.2,
          'threadCount': 88,
        },
        'integrations': {
          'vaultAvailable': true,
          'economyProvider': 'EssentialsX',
          'luckPermsAvailable': true,
          'banProvider': 'LiteBans',
        },
        'heatmap': {
          'weeklyRows': 7,
          'weeklyCols': 12,
          'recent': [
            {'ts': 1700000000000, 'cpu': 40.0, 'ram': 60.0, 'tps': 20.0, 'players': 12, 'intensity': 0.55},
          ],
          'weekly': [
            {'day': 0, 'slot': 10, 'intensity': 0.85, 'peakPlayers': 22, 'avgCpu': 51.2, 'samples': 90},
          ],
        },
      });

      expect(overview.auth?.tokenId, 'mod-phone');
      expect(overview.auth?.role, AuthRole.moderator);
      expect(overview.server.name, '海蓝生存服');
      expect(overview.vps.cpuCores, 8);
      expect(overview.integrations.vaultAvailable, isTrue);
      expect(overview.integrations.banProvider, 'LiteBans');
      expect(overview.heatmap?.recent.length, 1);
      expect(overview.heatmap?.weekly.first.peakPlayers, 22);
    });

    test('formatBytes and formatDurationZh format human-readable strings', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1024), '1 KB');
      expect(formatBytes(1024 * 1024 * 1024), '1.00 GB');

      expect(formatDurationZh(-1), '不支持');
      expect(formatDurationZh(45 * 1000), '45秒');
      expect(formatDurationZh(3665 * 1000), '1小时 1分 5秒');
      expect(formatDurationZh((2 * 86400 + 3 * 3600 + 15 * 60) * 1000), '2天 3小时 15分');
    });
  });
}
