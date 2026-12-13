package com.hailan.connect.service;

import com.hailan.connect.config.BridgeConfig;
import com.hailan.connect.web.ApiResponse;
import com.hailan.connect.web.BridgeHttpHandler;
import org.junit.jupiter.api.Test;

import java.util.List;
import java.util.Map;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class WhitelistAndHandlerTest {

    @Test
    void sanitizesWhitelistTokensAndRejectsInjection() {
        assertEquals("Steve_CN", PlayerService.sanitizeWhitelistToken("  Steve_CN  "));
        assertEquals(".BedrockPlayer", PlayerService.sanitizeWhitelistToken(".BedrockPlayer"));
        assertEquals(
                "7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5001",
                PlayerService.sanitizeWhitelistToken("7f2e91a0-4c1b-4b68-9f11-8a2c3d4e5001")
        );

        assertThrows(IllegalArgumentException.class, () -> PlayerService.sanitizeWhitelistToken(""));
        assertThrows(IllegalArgumentException.class, () -> PlayerService.sanitizeWhitelistToken("Steve; op hacker"));
        assertThrows(IllegalArgumentException.class, () -> PlayerService.sanitizeWhitelistToken("bad name"));
    }

    @Test
    void enforcesRbacOnWhitelistEndpoints() throws Exception {
        BridgeConfig cfg = new BridgeConfig(
                "127.0.0.1", 25580, "TestNode", false, "auto",
                "certs/a.p12", "certs/c.pem", "certs/k.pem",
                "admin-secret-12345678", List.of(), Set.of(), false, 2, 300, 300
        );
        SystemMetricsService metrics = mock(SystemMetricsService.class);
        ConsoleService console = mock(ConsoleService.class);
        PlayerService playerService = mock(PlayerService.class);
        EconomyService economy = mock(EconomyService.class);
        LuckPermsService lp = mock(LuckPermsService.class);

        when(playerService.getWhitelistOverview()).thenReturn(Map.of(
                "enabled", true,
                "enforced", false,
                "count", 1,
                "players", List.of(Map.of("uuid", "u1", "name", "Steve", "online", true))
        ));
        when(playerService.addWhitelistPlayer("Alex", false)).thenReturn(Map.of(
                "enabled", true,
                "enforced", false,
                "count", 2,
                "added", "Alex",
                "players", List.of()
        ));

        BridgeHttpHandler handler = new BridgeHttpHandler(
                "1.0.1", cfg, metrics, console, playerService, economy, lp
        );

        BridgeConfig.TokenEntry viewer = new BridgeConfig.TokenEntry("v1", "viewer-token", BridgeConfig.Role.VIEWER);
        BridgeConfig.TokenEntry mod = new BridgeConfig.TokenEntry("m1", "mod-token", BridgeConfig.Role.MODERATOR);

        // Viewer can read whitelist, but cannot toggle/add/remove
        assertEquals(200, handler.handle("GET", "/api/v1/whitelist", Map.of(), "", viewer).getCode());
        assertEquals(403, handler.handle("POST", "/api/v1/whitelist/toggle", Map.of(), "{\"enabled\":true}", viewer).getCode());
        assertEquals(403, handler.handle("POST", "/api/v1/whitelist/add", Map.of(), "{\"player\":\"Alex\"}", viewer).getCode());
        assertEquals(403, handler.handle("POST", "/api/v1/whitelist/remove", Map.of(), "{\"player\":\"Alex\"}", viewer).getCode());

        // Moderator can add/toggle whitelist
        ApiResponse addResp = handler.handle("POST", "/api/v1/whitelist/add", Map.of(), "{\"player\":\"Alex\"}", mod);
        assertEquals(200, addResp.getCode());
        verify(playerService).addWhitelistPlayer("Alex", false);

        // Missing toggle params returns 400
        assertEquals(400, handler.handle("POST", "/api/v1/whitelist/toggle", Map.of(), "{}", mod).getCode());
    }
}
