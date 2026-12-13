package com.hailan.connect.config;

import org.bukkit.configuration.file.FileConfiguration;
import org.bukkit.plugin.java.JavaPlugin;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.Consumer;

public final class BridgeConfig {

    private static final String TOKEN_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    private static final SecureRandom RANDOM = new SecureRandom();

    public enum Role {
        VIEWER("viewer"),
        MODERATOR("moderator"),
        ADMIN("admin");

        private final String wireName;

        Role(String wireName) {
            this.wireName = wireName;
        }

        public String wireName() {
            return wireName;
        }

        public boolean canReadConsole() {
            return this == ADMIN;
        }

        public boolean canExecuteConsole() {
            return this == ADMIN;
        }

        public boolean canModeratePlayers() {
            return this == MODERATOR || this == ADMIN;
        }

        public boolean canManageOp() {
            return this == ADMIN;
        }

        public boolean canModifyEconomy() {
            return this == ADMIN;
        }

        public boolean canModifyLuckPerms() {
            return this == ADMIN;
        }

        public Map<String, Object> toPermissionsMap() {
            Map<String, Object> map = new LinkedHashMap<>();
            map.put("canReadConsole", canReadConsole());
            map.put("canExecuteConsole", canExecuteConsole());
            map.put("canModeratePlayers", canModeratePlayers());
            map.put("canManageOp", canManageOp());
            map.put("canModifyEconomy", canModifyEconomy());
            map.put("canModifyLuckPerms", canModifyLuckPerms());
            return map;
        }

        /**
         * Fail-closed role parser: unknown values degrade to VIEWER.
         */
        public static Role fromString(String raw) {
            if (raw == null || raw.isBlank()) {
                return VIEWER;
            }
            return switch (raw.trim().toLowerCase(Locale.ROOT)) {
                case "admin", "owner", "operator" -> ADMIN;
                case "moderator", "mod", "staff" -> MODERATOR;
                default -> VIEWER;
            };
        }
    }

    public record TokenEntry(String id, String secret, Role role) {
        public Map<String, Object> toPublicAuthMap() {
            Map<String, Object> map = new LinkedHashMap<>();
            map.put("tokenId", id);
            map.put("role", role.wireName());
            map.put("permissions", role.toPermissionsMap());
            return map;
        }
    }

    public record BanCommands(
            String ban,
            String tempban,
            String unban,
            String kick
    ) {
        public static final BanCommands DEFAULT = new BanCommands(
                "ban {player} {reason}",
                "tempban {player} {duration} {reason}",
                "unban {player} {reason}",
                "kick {player} {reason}"
        );
    }

    private final String bindHost;
    private final int port;
    private final String displayName;
    private final boolean tlsEnabled;
    private final String tlsMode;
    private final String tlsKeystorePath;
    private final String tlsCertPath;
    private final String tlsKeyPath;
    private final String token;
    private final List<TokenEntry> tokens;
    private final Set<String> ipWhitelist;
    private final boolean auditLog;
    private final int pushIntervalSeconds;
    private final int consoleHistorySize;
    private final int economyTopScanLimit;
    private final String banProvider;
    private final BanCommands banCommands;

    public BridgeConfig(
            String bindHost,
            int port,
            String displayName,
            boolean tlsEnabled,
            String tlsMode,
            String tlsKeystorePath,
            String tlsCertPath,
            String tlsKeyPath,
            String token,
            List<TokenEntry> tokens,
            Set<String> ipWhitelist,
            boolean auditLog,
            int pushIntervalSeconds,
            int consoleHistorySize,
            int economyTopScanLimit
    ) {
        this(
                bindHost,
                port,
                displayName,
                tlsEnabled,
                tlsMode,
                tlsKeystorePath,
                tlsCertPath,
                tlsKeyPath,
                token,
                tokens,
                ipWhitelist,
                auditLog,
                pushIntervalSeconds,
                consoleHistorySize,
                economyTopScanLimit,
                "auto",
                BanCommands.DEFAULT
        );
    }

    public BridgeConfig(
            String bindHost,
            int port,
            String displayName,
            boolean tlsEnabled,
            String tlsMode,
            String tlsKeystorePath,
            String tlsCertPath,
            String tlsKeyPath,
            String token,
            List<TokenEntry> tokens,
            Set<String> ipWhitelist,
            boolean auditLog,
            int pushIntervalSeconds,
            int consoleHistorySize,
            int economyTopScanLimit,
            String banProvider,
            BanCommands banCommands
    ) {
        this.bindHost = bindHost;
        this.port = port;
        this.displayName = displayName;
        this.tlsEnabled = tlsEnabled;
        this.tlsMode = tlsMode;
        this.tlsKeystorePath = tlsKeystorePath;
        this.tlsCertPath = tlsCertPath;
        this.tlsKeyPath = tlsKeyPath;
        this.token = token;
        this.tokens = List.copyOf(tokens);
        this.ipWhitelist = Collections.unmodifiableSet(new HashSet<>(ipWhitelist));
        this.auditLog = auditLog;
        this.pushIntervalSeconds = pushIntervalSeconds;
        this.consoleHistorySize = consoleHistorySize;
        this.economyTopScanLimit = economyTopScanLimit;
        this.banProvider = (banProvider == null || banProvider.isBlank()) ? "auto" : banProvider.trim().toLowerCase(Locale.ROOT);
        this.banCommands = banCommands != null ? banCommands : BanCommands.DEFAULT;
    }

    public static BridgeConfig load(JavaPlugin plugin) {
        plugin.saveDefaultConfig();
        plugin.reloadConfig();
        FileConfiguration cfg = plugin.getConfig();
        return fromConfiguration(
                cfg,
                plugin::saveConfig,
                msg -> plugin.getLogger().warning(msg)
        );
    }

    public static BridgeConfig fromConfiguration(
            FileConfiguration cfg,
            Runnable saveConfigAction,
            Consumer<String> warningSink
    ) {
        boolean dirty = false;

        // Clean up legacy misplaced top-level "token" key if present in older user configs
        if (cfg.isSet("token")) {
            cfg.set("token", null);
            dirty = true;
            if (warningSink != null) {
                warningSink.accept("已清理旧版本遗留的顶层无效字段 token，认证密钥统一位于 security.token。");
            }
        }

        String token = cfg.getString("security.token", "CHANGE_ME");
        if (token == null || token.isBlank() || "CHANGE_ME".equalsIgnoreCase(token.trim())) {
            token = generateSecureToken(32);
            cfg.set("security.token", token);
            dirty = true;
            if (warningSink != null) {
                warningSink.accept("已自动生成 32 位安全认证密钥并写入 plugins/HaiLanConnect/config.yml（出于安全策略，密钥不会输出到控制台，请直接打开配置文件查看或修改）。");
            }
        }
        String primaryToken = token.trim();

        if (dirty && saveConfigAction != null) {
            saveConfigAction.run();
        }

        String bindHost = cfg.getString("server.bind-host", "0.0.0.0");
        if (bindHost == null || bindHost.isBlank()) {
            bindHost = "0.0.0.0";
        }
        int port = Math.max(1, Math.min(65535, cfg.getInt("server.port", 25580)));
        String displayName = cfg.getString("server.display-name", "Paper Server");

        boolean tlsEnabled = cfg.getBoolean("tls.enabled", true);
        String tlsModeRaw = cfg.getString("tls.mode", "auto");
        String tlsMode = "custom".equalsIgnoreCase(tlsModeRaw != null ? tlsModeRaw.trim() : "")
                ? "custom"
                : "auto";
        String tlsKeystorePath = cfg.getString("tls.keystore-path", "certs/hailan-tls.p12");
        String tlsCertPath = cfg.getString("tls.cert-path", "certs/fullchain.pem");
        String tlsKeyPath = cfg.getString("tls.key-path", "certs/privkey.pem");

        List<TokenEntry> entries = new ArrayList<>();
        entries.add(new TokenEntry("default-admin", primaryToken, Role.ADMIN));

        List<Map<?, ?>> rawTokens = cfg.getMapList("security.tokens");
        int idx = 1;
        for (Map<?, ?> item : rawTokens) {
            if (item == null) {
                continue;
            }
            Object rawSecret = item.get("token");
            if (rawSecret == null) {
                continue;
            }
            String secret = rawSecret.toString().trim();
            if (secret.isEmpty() || "CHANGE_ME".equalsIgnoreCase(secret)) {
                continue;
            }
            if (secret.length() < 8) {
                if (warningSink != null) {
                    warningSink.accept("security.tokens 中第 " + idx + " 条密钥长度小于 8 位，已忽略（建议至少 16 位随机密钥）。");
                }
                idx++;
                continue;
            }
            Object rawId = item.get("id");
            String id = (rawId != null && !rawId.toString().isBlank())
                    ? rawId.toString().trim()
                    : "device-" + idx;
            Object rawRole = item.get("role");
            Role role = Role.fromString(rawRole != null ? rawRole.toString() : "viewer");
            entries.add(new TokenEntry(id, secret, role));
            idx++;
        }

        List<String> whitelistRaw = cfg.getStringList("security.ip-whitelist");
        Set<String> whitelist = new HashSet<>();
        for (String ip : whitelistRaw) {
            if (ip != null && !ip.isBlank()) {
                whitelist.add(ip.trim());
            }
        }

        boolean auditLog = cfg.getBoolean("security.audit-log", true);
        int pushInterval = Math.max(1, Math.min(60, cfg.getInt("metrics.push-interval-seconds", 2)));
        int historySize = Math.max(50, Math.min(2000, cfg.getInt("metrics.console-history-size", 300)));
        int topScanLimit = Math.max(20, Math.min(5000, cfg.getInt("economy.top-scan-limit", 300)));

        String banProvider = cfg.getString("bans.provider", "auto");
        BanCommands banCommands = new BanCommands(
                cfg.getString("bans.commands.ban", BanCommands.DEFAULT.ban()),
                cfg.getString("bans.commands.tempban", BanCommands.DEFAULT.tempban()),
                cfg.getString("bans.commands.unban", BanCommands.DEFAULT.unban()),
                cfg.getString("bans.commands.kick", BanCommands.DEFAULT.kick())
        );

        return new BridgeConfig(
                bindHost.trim(),
                port,
                displayName,
                tlsEnabled,
                tlsMode,
                tlsKeystorePath,
                tlsCertPath,
                tlsKeyPath,
                primaryToken,
                entries,
                whitelist,
                auditLog,
                pushInterval,
                historySize,
                topScanLimit,
                banProvider,
                banCommands
        );
    }

    public static String generateSecureToken(int length) {
        StringBuilder sb = new StringBuilder(length);
        for (int i = 0; i < length; i++) {
            sb.append(TOKEN_CHARS.charAt(RANDOM.nextInt(TOKEN_CHARS.length())));
        }
        return sb.toString();
    }

    /**
     * Constant-time authentication across all configured tokens (prevents timing side-channels).
     */
    public TokenEntry authenticate(String providedToken) {
        if (providedToken == null || providedToken.isEmpty()) {
            return null;
        }
        byte[] providedBytes = providedToken.getBytes(StandardCharsets.UTF_8);
        TokenEntry matched = null;
        for (TokenEntry entry : tokens) {
            byte[] expectedBytes = entry.secret().getBytes(StandardCharsets.UTF_8);
            if (MessageDigest.isEqual(expectedBytes, providedBytes) && matched == null) {
                matched = entry;
            }
        }
        return matched;
    }

    public List<String> getAllSecretTokens() {
        List<String> secrets = new ArrayList<>(tokens.size());
        for (TokenEntry entry : tokens) {
            if (entry.secret() != null && entry.secret().length() >= 4) {
                secrets.add(entry.secret());
            }
        }
        // Longest secrets first so redaction never leaves fragments behind
        secrets.sort(Comparator.comparingInt(String::length).reversed());
        return Collections.unmodifiableList(secrets);
    }

    public String getBindHost() {
        return bindHost;
    }

    public boolean isLoopbackBind() {
        String h = bindHost == null ? "" : bindHost.trim().toLowerCase(Locale.ROOT);
        return "127.0.0.1".equals(h) || "localhost".equals(h) || "::1".equals(h) || "[::1]".equals(h);
    }

    public int getPort() {
        return port;
    }

    public String getDisplayName() {
        return displayName;
    }

    public boolean isTlsEnabled() {
        return tlsEnabled;
    }

    public String getTlsMode() {
        return tlsMode;
    }

    public String getTlsKeystorePath() {
        return tlsKeystorePath;
    }

    public String getTlsCertPath() {
        return tlsCertPath;
    }

    public String getTlsKeyPath() {
        return tlsKeyPath;
    }

    public String getToken() {
        return token;
    }

    public List<TokenEntry> getTokens() {
        return tokens;
    }

    public Set<String> getIpWhitelist() {
        return ipWhitelist;
    }

    public boolean isIpAllowed(String remoteIp) {
        if (ipWhitelist.isEmpty()) {
            return true;
        }
        return remoteIp != null && ipWhitelist.contains(remoteIp);
    }

    public boolean isAuditLog() {
        return auditLog;
    }

    public int getPushIntervalSeconds() {
        return pushIntervalSeconds;
    }

    public int getConsoleHistorySize() {
        return consoleHistorySize;
    }

    public int getEconomyTopScanLimit() {
        return economyTopScanLimit;
    }

    public String getBanProvider() {
        return banProvider;
    }

    public BanCommands getBanCommands() {
        return banCommands;
    }
}
