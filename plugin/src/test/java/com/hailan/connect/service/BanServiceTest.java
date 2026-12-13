package com.hailan.connect.service;

import com.hailan.connect.config.BridgeConfig;
import org.bukkit.OfflinePlayer;
import org.junit.jupiter.api.Test;

import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class BanServiceTest {

    private static BridgeConfig sampleConfig(String provider, BridgeConfig.BanCommands cmds) {
        return new BridgeConfig(
                "127.0.0.1", 25580, "Test", false, "auto",
                "certs/a.p12", "certs/c.pem", "certs/k.pem",
                "admin-token-12345678", List.of(), Set.of(), false, 2, 300, 300,
                provider, cmds
        );
    }

    /**
     * Public reflection stub matching litebans.api.Database's public API methods.
     */
    public static final class FakeLiteBansDatabase {
        private final PreparedStatement boolStmt;
        private final PreparedStatement intStmt;
        private final Map<UUID, String> names;

        FakeLiteBansDatabase(PreparedStatement boolStmt, PreparedStatement intStmt, Map<UUID, String> names) {
            this.boolStmt = boolStmt;
            this.intStmt = intStmt;
            this.names = names;
        }

        public PreparedStatement prepareStatement(String sql) {
            return sql.contains("active = ?") ? boolStmt : intStmt;
        }

        public String getPlayerName(UUID uuid) {
            return names.get(uuid);
        }
    }

    @Test
    void readsLiteBansActiveBansPermanentTempAndIpEntries() throws Exception {
        UUID permUuid = UUID.fromString("11111111-1111-1111-1111-111111111111");
        UUID tempUuid = UUID.fromString("22222222-2222-2222-2222-222222222222");
        long now = 1_700_000_000_000L;
        long future = now + 3_600_000L;

        PreparedStatement ps = mock(PreparedStatement.class);
        ResultSet rs = mock(ResultSet.class);
        when(ps.executeQuery()).thenReturn(rs);
        when(rs.next()).thenReturn(true, true, true, false);
        when(rs.getString("uuid")).thenReturn(permUuid.toString(), tempUuid.toString(), "#");
        when(rs.getString("ip")).thenReturn("10.0.0.1", "10.0.0.2", "203.0.113.9");
        when(rs.getString("reason")).thenReturn("§c恶意破坏", "作弊行为", "IP段封禁");
        when(rs.getString("banned_by_name")).thenReturn("Hakimi_MC", "", "Console");
        when(rs.getLong("time")).thenReturn(now - 5000L, now - 1000L, now - 500L);
        when(rs.getLong("until")).thenReturn(-1L, future, -1L);

        FakeLiteBansDatabase fakeDb = new FakeLiteBansDatabase(
                ps,
                ps,
                Map.of(permUuid, "GriefBot", tempUuid, "SpeedHack")
        );

        BanService service = new BanService(sampleConfig("litebans", BridgeConfig.BanCommands.DEFAULT), BanService.Provider.LITEBANS, cmd -> true);
        List<Map<String, Object>> bans = service.readLiteBansActiveBans(fakeDb, now);

        assertEquals(3, bans.size());

        assertEquals("GriefBot", bans.get(0).get("name"));
        assertEquals(permUuid.toString(), bans.get(0).get("uuid"));
        assertEquals("恶意破坏", bans.get(0).get("reason"));
        assertEquals("Hakimi_MC", bans.get(0).get("source"));
        assertEquals("LiteBans", bans.get(0).get("provider"));
        assertEquals(0L, bans.get(0).get("expiresAt"));

        assertEquals("SpeedHack", bans.get(1).get("name"));
        assertEquals("LiteBans", bans.get(1).get("source"));
        assertEquals(future, bans.get(1).get("expiresAt"));

        assertEquals("203.0.113.9", bans.get(2).get("name"));
        assertEquals("", bans.get(2).get("uuid"));
        assertEquals(0L, bans.get(2).get("expiresAt"));

        verify(ps).setBoolean(1, true);
        verify(ps).setLong(2, now);
        verify(ps).close();
        verify(rs).close();
    }

    @Test
    void fallsBackToIntegerActiveSqlWhenBooleanBindingThrowsSqlException() throws Exception {
        PreparedStatement failingBool = mock(PreparedStatement.class);
        when(failingBool.executeQuery()).thenThrow(new SQLException("Boolean mismatch"));

        PreparedStatement fallbackInt = mock(PreparedStatement.class);
        ResultSet rs = mock(ResultSet.class);
        when(fallbackInt.executeQuery()).thenReturn(rs);
        when(rs.next()).thenReturn(true, false);
        when(rs.getString("uuid")).thenReturn("33333333-3333-3333-3333-333333333333");
        when(rs.getString("ip")).thenReturn("");
        when(rs.getString("reason")).thenReturn("Test");
        when(rs.getString("banned_by_name")).thenReturn("Admin");
        when(rs.getLong("time")).thenReturn(1000L);
        when(rs.getLong("until")).thenReturn(-1L);

        FakeLiteBansDatabase fakeDb = new FakeLiteBansDatabase(
                failingBool,
                fallbackInt,
                Map.of(UUID.fromString("33333333-3333-3333-3333-333333333333"), "Steve")
        );

        BanService service = new BanService(sampleConfig("litebans", BridgeConfig.BanCommands.DEFAULT), BanService.Provider.LITEBANS, cmd -> true);
        List<Map<String, Object>> bans = service.readLiteBansActiveBans(fakeDb, 5000L);

        assertEquals(1, bans.size());
        assertEquals("Steve", bans.get(0).get("name"));
        verify(fallbackInt).setLong(1, 5000L);
    }

    @Test
    void mergesExternalAndVanillaBanListsWithoutDuplicates() {
        Map<String, Object> lbBan = Map.of(
                "name", "Steve",
                "uuid", "11111111-1111-1111-1111-111111111111",
                "reason", "LiteBans reason",
                "source", "Admin",
                "provider", "LiteBans"
        );
        Map<String, Object> dupVanilla = Map.of(
                "name", "Steve",
                "uuid", "11111111-1111-1111-1111-111111111111",
                "reason", "Vanilla duplicate",
                "source", "Server"
        );
        Map<String, Object> uniqueVanilla = Map.of(
                "name", "Alex",
                "uuid", "22222222-2222-2222-2222-222222222222",
                "reason", "Vanilla only",
                "source", "Server"
        );

        List<Map<String, Object>> merged = BanService.mergeBanLists(List.of(lbBan), List.of(dupVanilla, uniqueVanilla));
        assertEquals(2, merged.size());
        assertEquals("LiteBans", merged.get(0).get("provider"));
        assertEquals("Alex", merged.get(1).get("name"));
        assertEquals("Vanilla", merged.get(1).get("provider"));
    }

    @Test
    void dispatchesLiteBansAndCustomCommandsAndSanitizesInputs() throws Exception {
        List<String> dispatched = new ArrayList<>();
        BanService lb = new BanService(
                sampleConfig("litebans", BridgeConfig.BanCommands.DEFAULT),
                BanService.Provider.LITEBANS,
                cmd -> {
                    dispatched.add(cmd);
                    return true;
                }
        );

        OfflinePlayer steve = mock(OfflinePlayer.class);
        UUID steveId = UUID.fromString("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa");
        when(steve.getUniqueId()).thenReturn(steveId);
        when(steve.getName()).thenReturn("Steve");

        lb.banPlayer(steve, "Steve", "恶意破坏", 0);
        lb.banPlayer(steve, "Steve", "刷屏", 1440);
        lb.banPlayer(steve, "Steve", "-s 试图注入静默参数\n/op hacker", 90);
        lb.unbanPlayer(steveId.toString(), false);
        lb.unbanPlayer(steveId.toString(), "申诉通过", false);
        lb.unbanPlayer(steveId.toString(), "-s 试图注入参数", false);

        assertEquals("litebans:ban Steve 恶意破坏", dispatched.get(0));
        assertEquals("litebans:tempban Steve 1d 刷屏", dispatched.get(1));
        assertEquals("litebans:tempban Steve 90m 原因: -s 试图注入静默参数 /op hacker", dispatched.get(2));
        assertEquals("litebans:unban " + steveId + " 管理员解封", dispatched.get(3));
        assertEquals("litebans:unban " + steveId + " 申诉通过", dispatched.get(4));
        assertEquals("litebans:unban " + steveId + " 原因: -s 试图注入参数", dispatched.get(5));

        // Reject unsafe target strings containing spaces or command separators
        assertThrows(IllegalArgumentException.class, () -> BanService.sanitizeTarget("Steve; op hacker"));
        assertThrows(IllegalArgumentException.class, () -> BanService.sanitizeTarget("bad player"));

        // Custom command templates
        BridgeConfig.BanCommands customCmds = new BridgeConfig.BanCommands(
                "/myban {player} {reason}",
                "/mytempban {uuid} {duration} {reason}",
                "/myunban {player} {reason}",
                "/mykick {player} {reason}"
        );
        assertEquals(
                "mytempban " + steveId + " 2h 测试原因",
                BanService.buildBanCommand(BanService.Provider.CUSTOM, "Steve", steveId.toString(), 120, "测试原因", customCmds)
        );
        assertEquals(
                "myunban Steve 误封解除",
                BanService.buildUnbanCommand(BanService.Provider.CUSTOM, "Steve", steveId.toString(), "误封解除", customCmds)
        );
        assertEquals(
                "libertybans:unban Steve 误封解除",
                BanService.buildUnbanCommand(BanService.Provider.LIBERTYBANS, "Steve", steveId.toString(), "误封解除", customCmds)
        );
        assertEquals(
                "libertybans:ban Steve 1d 违规",
                BanService.buildBanCommand(BanService.Provider.LIBERTYBANS, "Steve", steveId.toString(), 1440, "违规", customCmds)
        );
        assertEquals(
                "advancedban:tempban Steve 30m 违规",
                BanService.buildBanCommand(BanService.Provider.ADVANCEDBAN, "Steve", steveId.toString(), 30, "违规", customCmds)
        );
    }
}
