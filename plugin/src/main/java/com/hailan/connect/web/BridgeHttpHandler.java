package com.hailan.connect.web;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.hailan.connect.config.BridgeConfig;
import com.hailan.connect.service.BanService;
import com.hailan.connect.service.ConsoleService;
import com.hailan.connect.service.EconomyService;
import com.hailan.connect.service.LuckPermsService;
import com.hailan.connect.service.PlayerService;
import com.hailan.connect.service.SystemMetricsService;
import org.bukkit.OfflinePlayer;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public final class BridgeHttpHandler {

    private final Gson gson = new GsonBuilder().serializeNulls().create();
    private final String pluginVersion;
    private final BridgeConfig config;
    private final SystemMetricsService metricsService;
    private final ConsoleService consoleService;
    private final PlayerService playerService;
    private final EconomyService economyService;
    private final LuckPermsService luckPermsService;
    private final BanService banService;

    public BridgeHttpHandler(
            String pluginVersion,
            BridgeConfig config,
            SystemMetricsService metricsService,
            ConsoleService consoleService,
            PlayerService playerService,
            EconomyService economyService,
            LuckPermsService luckPermsService
    ) {
        this(pluginVersion, config, metricsService, consoleService, playerService, economyService, luckPermsService, null);
    }

    public BridgeHttpHandler(
            String pluginVersion,
            BridgeConfig config,
            SystemMetricsService metricsService,
            ConsoleService consoleService,
            PlayerService playerService,
            EconomyService economyService,
            LuckPermsService luckPermsService,
            BanService banService
    ) {
        this.pluginVersion = pluginVersion;
        this.config = config;
        this.metricsService = metricsService;
        this.consoleService = consoleService;
        this.playerService = playerService;
        this.economyService = economyService;
        this.luckPermsService = luckPermsService;
        this.banService = banService;
    }

    public Gson getGson() {
        return gson;
    }

    public ApiResponse handle(
            String method,
            String path,
            Map<String, List<String>> query,
            String bodyText,
            BridgeConfig.TokenEntry auth
    ) {
        try {
            // Public health check endpoint
            if ("GET".equals(method) && "/api/ping".equals(path)) {
                Map<String, Object> ping = new LinkedHashMap<>();
                ping.put("name", "HaiLanConnect");
                ping.put("version", pluginVersion);
                ping.put("displayName", config.getDisplayName());
                ping.put("tlsEnabled", config.isTlsEnabled());
                ping.put("timestampMs", System.currentTimeMillis());
                return ApiResponse.success(ping);
            }

            if (auth == null) {
                return ApiResponse.error(401, "未授权访问：请检查认证密钥是否正确");
            }
            BridgeConfig.Role role = auth.role();

            // Authenticated identity & role capabilities (never returns secret token!)
            if ("GET".equals(method) && "/api/v1/auth/me".equals(path)) {
                return ApiResponse.success(auth.toPublicAuthMap());
            }

            // Overview (VPS + JVM + Server TPS/MSPT/Uptime + Integrations + Auth Role)
            if ("GET".equals(method) && "/api/v1/overview".equals(path)) {
                Map<String, Object> overview = new LinkedHashMap<>(
                        metricsService.buildOverview(config, economyService, luckPermsService, banService)
                );
                overview.put("auth", auth.toPublicAuthMap());
                return ApiResponse.success(overview);
            }

            // Players
            if ("GET".equals(method) && "/api/v1/players".equals(path)) {
                return ApiResponse.success(playerService.getPlayersOverview());
            }
            if ("GET".equals(method) && "/api/v1/players/lookup".equals(path)) {
                String q = firstParam(query, "query");
                if (q == null || q.isBlank()) {
                    q = firstParam(query, "player");
                }
                return ApiResponse.success(playerService.lookupPlayer(q));
            }
            if ("POST".equals(method) && "/api/v1/players/action".equals(path)) {
                if (!role.canModeratePlayers()) {
                    return ApiResponse.error(403, "权限不足：当前只读密钥不允许执行玩家管理操作");
                }
                JsonObject json = parseJsonObject(bodyText);
                String target = getString(json, "target", "");
                String action = getString(json, "action", "");
                String normalizedAction = action == null ? "" : action.trim().toLowerCase(Locale.ROOT);
                if (("op".equals(normalizedAction) || "deop".equals(normalizedAction)) && !role.canManageOp()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许修改玩家 OP 权限");
                }
                String reason = getString(json, "reason", "");
                String value = getString(json, "value", "");
                long durationMinutes = getLong(json, "durationMinutes", 0L);
                Map<String, Object> res = playerService.executeAction(
                        target, action, reason, value, durationMinutes, config.isAuditLog()
                );
                return ApiResponse.success(String.valueOf(res.getOrDefault("message", "OK")), res);
            }

            // Server Whitelist
            if ("GET".equals(method) && "/api/v1/whitelist".equals(path)) {
                return ApiResponse.success(playerService.getWhitelistOverview());
            }
            if ("POST".equals(method) && "/api/v1/whitelist/toggle".equals(path)) {
                if (!role.canModeratePlayers()) {
                    return ApiResponse.error(403, "权限不足：当前只读密钥不允许修改白名单开关");
                }
                JsonObject json = parseJsonObject(bodyText);
                Boolean enabled = getNullableBoolean(json, "enabled");
                Boolean enforced = getNullableBoolean(json, "enforced");
                if (enabled == null && enforced == null) {
                    return ApiResponse.error(400, "请至少提供 enabled 或 enforced 参数");
                }
                Map<String, Object> updated = playerService.updateWhitelistSettings(
                        enabled, enforced, config.isAuditLog()
                );
                return ApiResponse.success("白名单设置已更新", updated);
            }
            if ("POST".equals(method) && "/api/v1/whitelist/add".equals(path)) {
                if (!role.canModeratePlayers()) {
                    return ApiResponse.error(403, "权限不足：当前只读密钥不允许编辑白名单");
                }
                JsonObject json = parseJsonObject(bodyText);
                String player = getString(json, "player", "");
                Map<String, Object> updated = playerService.addWhitelistPlayer(player, config.isAuditLog());
                return ApiResponse.success("已将 " + updated.getOrDefault("added", player) + " 加入白名单", updated);
            }
            if ("POST".equals(method) && "/api/v1/whitelist/remove".equals(path)) {
                if (!role.canModeratePlayers()) {
                    return ApiResponse.error(403, "权限不足：当前只读密钥不允许编辑白名单");
                }
                JsonObject json = parseJsonObject(bodyText);
                String player = getString(json, "player", "");
                Map<String, Object> updated = playerService.removeWhitelistPlayer(player, config.isAuditLog());
                return ApiResponse.success("已将 " + updated.getOrDefault("removed", player) + " 移出白名单", updated);
            }

            // Vault Economy (strictly Vault-only)
            if ("GET".equals(method) && "/api/v1/economy/status".equals(path)) {
                return ApiResponse.success(economyService.getStatus());
            }
            if ("GET".equals(method) && "/api/v1/economy/top".equals(path)) {
                int limit = parseInt(firstParam(query, "limit"), 30);
                Map<String, Object> payload = new LinkedHashMap<>();
                payload.put("status", economyService.getStatus());
                payload.put("entries", economyService.getTopBalances(limit, config.getEconomyTopScanLimit()));
                return ApiResponse.success(payload);
            }
            if ("GET".equals(method) && "/api/v1/economy/balance".equals(path)) {
                String playerQuery = firstParam(query, "player");
                OfflinePlayer target = playerService.resolvePlayer(playerQuery);
                return ApiResponse.success(economyService.getPlayerBalance(target));
            }
            if ("POST".equals(method) && "/api/v1/economy/modify".equals(path)) {
                if (!role.canModifyEconomy()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许修改玩家经济余额");
                }
                JsonObject json = parseJsonObject(bodyText);
                String playerQuery = getString(json, "player", "");
                String operation = getString(json, "operation", "");
                double amount = getDouble(json, "amount", -1.0);
                OfflinePlayer target = playerService.resolvePlayer(playerQuery);
                Map<String, Object> res = economyService.modifyBalance(target, operation, amount, config.isAuditLog());
                return ApiResponse.success("经济余额已更新", res);
            }

            // LuckPerms
            if ("GET".equals(method) && "/api/v1/luckperms/groups".equals(path)) {
                Map<String, Object> payload = new LinkedHashMap<>();
                payload.put("available", luckPermsService.isAvailable());
                payload.put("groups", luckPermsService.listGroups());
                return ApiResponse.success(payload);
            }
            if ("POST".equals(method) && "/api/v1/luckperms/groups/create".equals(path)) {
                if (!role.canModifyLuckPerms()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许创建权限组");
                }
                JsonObject json = parseJsonObject(bodyText);
                String name = getString(json, "name", "");
                int weight = (int) getLong(json, "weight", 0L);
                Map<String, Object> created = luckPermsService.createGroup(name, weight, config.isAuditLog());
                return ApiResponse.success("权限组已创建", created);
            }
            if ("POST".equals(method) && "/api/v1/luckperms/groups/delete".equals(path)) {
                if (!role.canModifyLuckPerms()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许删除权限组");
                }
                JsonObject json = parseJsonObject(bodyText);
                String name = getString(json, "name", "");
                luckPermsService.deleteGroup(name, config.isAuditLog());
                return ApiResponse.success("权限组已删除", Map.of("name", name));
            }
            if ("POST".equals(method) && "/api/v1/luckperms/groups/modify".equals(path)) {
                if (!role.canModifyLuckPerms()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许编辑权限组");
                }
                JsonObject json = parseJsonObject(bodyText);
                String group = getString(json, "group", "");
                String action = getString(json, "action", "");
                String node = getString(json, "node", "");
                boolean value = getBoolean(json, "value", true);
                int priority = (int) getLong(json, "priority", 100L);
                long durationSeconds = getLong(json, "durationSeconds", 0L);
                Map<String, Object> updated = luckPermsService.modifyGroup(
                        group, action, node, value, priority, durationSeconds, config.isAuditLog()
                );
                return ApiResponse.success("权限组已更新", updated);
            }
            if ("GET".equals(method) && "/api/v1/luckperms/user".equals(path)) {
                String playerQuery = firstParam(query, "player");
                OfflinePlayer target = playerService.resolvePlayer(playerQuery);
                return ApiResponse.success(luckPermsService.getUserDetails(target.getUniqueId(), target.getName()));
            }
            if ("POST".equals(method) && "/api/v1/luckperms/user/modify".equals(path)) {
                if (!role.canModifyLuckPerms()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许修改玩家权限");
                }
                JsonObject json = parseJsonObject(bodyText);
                String playerQuery = getString(json, "player", "");
                String action = getString(json, "action", "");
                String target = getString(json, "target", "");
                boolean value = getBoolean(json, "value", true);
                int priority = (int) getLong(json, "priority", 100L);
                long durationSeconds = getLong(json, "durationSeconds", 0L);
                OfflinePlayer player = playerService.resolvePlayer(playerQuery);
                Map<String, Object> updated = luckPermsService.modifyUser(
                        player.getUniqueId(),
                        player.getName(),
                        action,
                        target,
                        value,
                        priority,
                        durationSeconds,
                        config.isAuditLog()
                );
                return ApiResponse.success("玩家权限已更新", updated);
            }

            // Console (strictly ADMIN only)
            if ("GET".equals(method) && "/api/v1/console/history".equals(path)) {
                if (!role.canReadConsole()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许查看控制台日志");
                }
                int limit = parseInt(firstParam(query, "limit"), 200);
                return ApiResponse.success(Map.of("entries", consoleService.getHistory(limit)));
            }
            if ("POST".equals(method) && "/api/v1/console/command".equals(path)) {
                if (!role.canExecuteConsole()) {
                    return ApiResponse.error(403, "权限不足：仅管理员密钥允许执行控制台指令");
                }
                JsonObject json = parseJsonObject(bodyText);
                String command = getString(json, "command", "");
                boolean executed = consoleService.dispatchCommand(command, config.isAuditLog());
                Map<String, Object> res = new LinkedHashMap<>();
                res.put("command", command);
                res.put("executed", executed);
                return ApiResponse.success(executed ? "指令已执行" : "指令已发送（未匹配已知命令）", res);
            }

            return ApiResponse.error(404, "未找到接口: " + method + " " + path);
        } catch (IllegalArgumentException e) {
            return ApiResponse.error(400, e.getMessage());
        } catch (IllegalStateException e) {
            return ApiResponse.error(503, e.getMessage());
        } catch (Exception e) {
            Throwable cause = e.getCause() != null ? e.getCause() : e;
            if (cause instanceof IllegalArgumentException) {
                return ApiResponse.error(400, cause.getMessage());
            }
            if (cause instanceof IllegalStateException) {
                return ApiResponse.error(503, cause.getMessage());
            }
            return ApiResponse.error(500, "服务端内部错误: " + cause.getMessage());
        }
    }

    private static JsonObject parseJsonObject(String body) {
        if (body == null || body.isBlank()) {
            return new JsonObject();
        }
        try {
            JsonElement element = JsonParser.parseString(body);
            if (element != null && element.isJsonObject()) {
                return element.getAsJsonObject();
            }
        } catch (Exception e) {
            throw new IllegalArgumentException("JSON 请求体格式错误: " + e.getMessage());
        }
        throw new IllegalArgumentException("请求体必须为 JSON 对象");
    }

    private static String firstParam(Map<String, List<String>> query, String key) {
        if (query == null) {
            return null;
        }
        List<String> values = query.get(key);
        return (values != null && !values.isEmpty()) ? values.get(0) : null;
    }

    private static int parseInt(String value, int fallback) {
        if (value == null || value.isBlank()) {
            return fallback;
        }
        try {
            return Integer.parseInt(value.trim());
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private static String getString(JsonObject obj, String key, String fallback) {
        JsonElement el = obj.get(key);
        if (el == null || el.isJsonNull()) {
            return fallback;
        }
        return el.getAsString();
    }

    private static long getLong(JsonObject obj, String key, long fallback) {
        JsonElement el = obj.get(key);
        if (el == null || el.isJsonNull()) {
            return fallback;
        }
        try {
            return el.getAsLong();
        } catch (Exception e) {
            return fallback;
        }
    }

    private static double getDouble(JsonObject obj, String key, double fallback) {
        JsonElement el = obj.get(key);
        if (el == null || el.isJsonNull()) {
            return fallback;
        }
        try {
            return el.getAsDouble();
        } catch (Exception e) {
            return fallback;
        }
    }

    private static boolean getBoolean(JsonObject obj, String key, boolean fallback) {
        JsonElement el = obj.get(key);
        if (el == null || el.isJsonNull()) {
            return fallback;
        }
        try {
            return el.getAsBoolean();
        } catch (Exception e) {
            return fallback;
        }
    }

    private static Boolean getNullableBoolean(JsonObject obj, String key) {
        JsonElement el = obj.get(key);
        if (el == null || el.isJsonNull()) {
            return null;
        }
        try {
            return el.getAsBoolean();
        } catch (Exception e) {
            return null;
        }
    }
}
