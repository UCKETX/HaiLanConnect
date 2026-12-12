package com.hailan.connect.config;

import org.bukkit.configuration.file.YamlConfiguration;
import org.junit.jupiter.api.Test;

import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

import static org.junit.jupiter.api.Assertions.*;

class BridgeConfigTest {

    @Test
    void bundledConfigYmlHasProperHierarchyAndNoStrayTopLevelToken() {
        InputStream stream = getClass().getClassLoader().getResourceAsStream("config.yml");
        assertNotNull(stream, "Bundled config.yml must exist on classpath");
        YamlConfiguration cfg = YamlConfiguration.loadConfiguration(
                new InputStreamReader(stream, StandardCharsets.UTF_8)
        );

        assertFalse(cfg.isSet("token"), "Top-level 'token' key must NOT exist in config.yml");
        assertEquals("CHANGE_ME", cfg.getString("security.token"));
        assertTrue(cfg.getBoolean("tls.enabled"), "Built-in TLS must be enabled by default");
        assertEquals("auto", cfg.getString("tls.mode"));
        assertEquals("auto", cfg.getString("bans.provider"));
        assertEquals(25580, cfg.getInt("server.port"));
    }

    @Test
    void autoGeneratesStrongTokenWithoutLoggingSecretAndCleansLegacyTopLevelToken() throws Exception {
        YamlConfiguration cfg = new YamlConfiguration();
        cfg.loadFromString("""
                token: "STRAY_LEGACY_VALUE"
                server:
                  bind-host: "0.0.0.0"
                  port: 25580
                security:
                  token: "CHANGE_ME"
                """);

        AtomicBoolean saved = new AtomicBoolean(false);
        List<String> warnings = new ArrayList<>();

        BridgeConfig loaded = BridgeConfig.fromConfiguration(cfg, () -> saved.set(true), warnings::add);

        assertTrue(saved.get(), "Config must be saved after generating token & cleaning stray key");
        assertFalse(cfg.isSet("token"), "Stray top-level token must be removed");
        assertEquals(32, loaded.getToken().length());
        assertNotEquals("CHANGE_ME", loaded.getToken());
        assertEquals(loaded.getToken(), cfg.getString("security.token"));

        for (String w : warnings) {
            assertFalse(w.contains(loaded.getToken()), "Warning log must NEVER contain generated secret token");
        }
    }

    @Test
    void parsesMultiRoleTokensFailClosedAndAuthenticatesInConstantTime() throws Exception {
        YamlConfiguration cfg = new YamlConfiguration();
        cfg.loadFromString("""
                server:
                  bind-host: "127.0.0.1"
                  port: 25580
                tls:
                  enabled: false
                security:
                  token: "admin-primary-token-1234567890"
                  tokens:
                    - id: "mod-device"
                      role: "moderator"
                      token: "mod-secret-token-abcdef12345"
                    - id: "tv-dashboard"
                      role: "viewer"
                      token: "viewer-token-9876543210"
                    - id: "unknown-role-falls-back"
                      role: "super-hacker"
                      token: "unknown-role-token-12345"
                    - id: "too-short-ignored"
                      role: "admin"
                      token: "short"
                """);

        List<String> warnings = new ArrayList<>();
        BridgeConfig loaded = BridgeConfig.fromConfiguration(cfg, () -> {}, warnings::add);

        assertTrue(loaded.isLoopbackBind());
        assertFalse(loaded.isTlsEnabled());
        assertEquals(4, loaded.getTokens().size());

        BridgeConfig.TokenEntry admin = loaded.authenticate("admin-primary-token-1234567890");
        assertNotNull(admin);
        assertEquals(BridgeConfig.Role.ADMIN, admin.role());
        assertTrue(admin.role().canExecuteConsole());
        assertTrue(admin.role().canManageOp());

        BridgeConfig.TokenEntry mod = loaded.authenticate("mod-secret-token-abcdef12345");
        assertNotNull(mod);
        assertEquals("mod-device", mod.id());
        assertEquals(BridgeConfig.Role.MODERATOR, mod.role());
        assertTrue(mod.role().canModeratePlayers());
        assertFalse(mod.role().canManageOp());
        assertFalse(mod.role().canReadConsole());
        assertFalse(mod.role().canModifyEconomy());

        BridgeConfig.TokenEntry viewer = loaded.authenticate("viewer-token-9876543210");
        assertNotNull(viewer);
        assertEquals(BridgeConfig.Role.VIEWER, viewer.role());
        assertFalse(viewer.role().canModeratePlayers());

        BridgeConfig.TokenEntry unknown = loaded.authenticate("unknown-role-token-12345");
        assertNotNull(unknown);
        assertEquals(BridgeConfig.Role.VIEWER, unknown.role(), "Unknown role strings must fail-closed to VIEWER");

        assertNull(loaded.authenticate("short"));
        assertNull(loaded.authenticate("wrong-token"));
        assertNull(loaded.authenticate(null));
    }
}
