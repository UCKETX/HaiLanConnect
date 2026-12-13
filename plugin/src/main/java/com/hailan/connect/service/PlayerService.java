package com.hailan.connect.service;

import io.papermc.paper.ban.BanListType;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.serializer.plain.PlainTextComponentSerializer;
import org.bukkit.Bukkit;
import org.bukkit.GameMode;
import org.bukkit.Location;
import org.bukkit.NamespacedKey;
import org.bukkit.OfflinePlayer;
import org.bukkit.Registry;
import org.bukkit.World;
import org.bukkit.attribute.Attribute;
import org.bukkit.attribute.AttributeInstance;
import org.bukkit.ban.ProfileBanList;
import org.bukkit.entity.Player;
import org.bukkit.plugin.java.JavaPlugin;

import java.net.InetSocketAddress;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

public final class PlayerService {

    private static final Pattern SAFE_WHITELIST_TOKEN = Pattern.compile("^[A-Za-z0-9_.\\-]{1,36}$");

    private final JavaPlugin plugin;
    private final EconomyService economyService;
    private final LuckPermsService luckPermsService;
    private final BanService banService;

    public PlayerService(
            JavaPlugin plugin,
            EconomyService economyService,
            LuckPermsService luckPermsService,
            BanService banService
    ) {
        this.plugin = plugin;
        this.economyService = economyService;
        this.luckPermsService = luckPermsService;
        this.banService = banService;
    }

    public Map<String, Object> getPlayersOverview() throws Exception {
        // Collect Bukkit online players & vanilla ban entries on the Paper main thread
        SyncOverviewSnapshot snapshot = Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            List<Map<String, Object>> onlineList = new ArrayList<>();
            for (Player player : Bukkit.getOnlinePlayers()) {
                onlineList.add(serializeOnlinePlayer(player));
            }
            onlineList.sort(Comparator.comparing(m -> String.valueOf(m.get("name")).toLowerCase(Locale.ROOT)));
            List<Map<String, Object>> vanillaBans = collectVanillaBannedPlayers();
            return new SyncOverviewSnapshot(onlineList, Bukkit.getMaxPlayers(), vanillaBans);
        }).get(10, TimeUnit.SECONDS);

        // Query external ban plugins (LiteBans / LibertyBans / AdvancedBan) strictly OFF the main thread
        List<Map<String, Object>> bannedList = banService.listActiveBans(snapshot.vanillaBans());

        Map<String, Object> map = new LinkedHashMap<>();
        map.put("onlineCount", snapshot.online().size());
        map.put("maxPlayers", snapshot.maxPlayers());
        map.put("banProvider", banService.getProviderName());
        map.put("online", snapshot.online());
        map.put("banned", bannedList);
        return map;
    }

    private record SyncOverviewSnapshot(
            List<Map<String, Object>> online,
            int maxPlayers,
            List<Map<String, Object>> vanillaBans
    ) {
    }

    public OfflinePlayer resolvePlayer(String query) throws Exception {
        if (query == null || query.isBlank()) {
            throw new IllegalArgumentException("玩家名或 UUID 不能为空");
        }
        String trimmed = query.trim();

        return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            try {
                UUID uuid = UUID.fromString(trimmed);
                Player online = Bukkit.getPlayer(uuid);
                if (online != null) {
                    return (OfflinePlayer) online;
                }
                return Bukkit.getOfflinePlayer(uuid);
            } catch (IllegalArgumentException ignored) {
                // Not a UUID, resolve by name
            }

            Player exactOnline = Bukkit.getPlayerExact(trimmed);
            if (exactOnline != null) {
                return (OfflinePlayer) exactOnline;
            }
            OfflinePlayer cached = Bukkit.getOfflinePlayerIfCached(trimmed);
            if (cached != null) {
                return cached;
            }
            for (OfflinePlayer offline : Bukkit.getOfflinePlayers()) {
                if (offline.getName() != null && offline.getName().equalsIgnoreCase(trimmed)) {
                    return offline;
                }
            }
            throw new IllegalArgumentException("未找到该玩家记录（请确认玩家名拼写或输入 UUID）: " + trimmed);
        }).get(10, TimeUnit.SECONDS);
    }

    public Map<String, Object> lookupPlayer(String query) throws Exception {
        OfflinePlayer target = resolvePlayer(query);
        Map<String, Object> base = Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            if (target.isOnline() && target.getPlayer() != null) {
                return serializeOnlinePlayer(target.getPlayer());
            }
            Map<String, Object> map = new LinkedHashMap<>();
            map.put("uuid", target.getUniqueId().toString());
            map.put("name", target.getName() != null ? target.getName() : target.getUniqueId().toString());
            map.put("displayName", target.getName() != null ? target.getName() : target.getUniqueId().toString());
            map.put("online", false);
            map.put("op", target.isOp());
            map.put("banned", target.isBanned());
            map.put("firstPlayed", target.getFirstPlayed());
            map.put("lastSeen", target.getLastSeen());

            Double bal = economyService.getBalanceOrNull(target);
            map.put("balance", bal != null ? round2(bal) : null);
            map.put("balanceFormatted", bal != null ? economyService.formatSafe(bal) : "");
            return map;
        }).get(10, TimeUnit.SECONDS);

        // Check external ban plugin status off the Paper main thread
        boolean vanillaBanned = Boolean.TRUE.equals(base.get("banned"));
        base.put("banned", banService.isPlayerBanned(target.getUniqueId(), vanillaBanned));

        if (luckPermsService.isAvailable()) {
            try {
                Map<String, Object> lpDetails = luckPermsService.getUserDetails(target.getUniqueId(), target.getName());
                base.put("primaryGroup", lpDetails.getOrDefault("primaryGroup", ""));
                base.put("prefix", lpDetails.getOrDefault("prefix", ""));
                base.put("suffix", lpDetails.getOrDefault("suffix", ""));
                base.put("luckPerms", lpDetails);
            } catch (Throwable ignored) {
                // Keep basic lookup info even if LP fetch fails
            }
        }
        return base;
    }

    public Map<String, Object> executeAction(
            String targetQuery,
            String rawAction,
            String reason,
            String value,
            long durationMinutes,
            boolean auditLog
    ) throws Exception {
        if (rawAction == null || rawAction.isBlank()) {
            throw new IllegalArgumentException("action 不能为空");
        }
        String action = rawAction.trim().toLowerCase(Locale.ROOT);

        if ("broadcast".equals(action)) {
            if (value == null || value.isBlank()) {
                throw new IllegalArgumentException("广播内容不能为空");
            }
            return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
                Bukkit.broadcast(Component.text(value));
                if (auditLog) {
                    plugin.getLogger().info("[App Broadcast] " + value);
                }
                Map<String, Object> res = new LinkedHashMap<>();
                res.put("action", "broadcast");
                res.put("message", "已发送全服公告");
                return res;
            }).get(10, TimeUnit.SECONDS);
        }

        if ("unban".equals(action) || "pardon".equals(action)) {
            String message = banService.unbanPlayer(targetQuery, reason, auditLog);
            Map<String, Object> res = new LinkedHashMap<>();
            res.put("action", "unban");
            res.put("target", targetQuery != null ? targetQuery.trim() : "");
            res.put("provider", banService.getProviderName());
            res.put("message", message);
            return res;
        }

        OfflinePlayer target = resolvePlayer(targetQuery);
        String targetName = target.getName() != null ? target.getName() : target.getUniqueId().toString();

        if ("ban".equals(action)) {
            String resultMsg = banService.banPlayer(target, targetName, reason, durationMinutes);
            if (auditLog) {
                plugin.getLogger().info("[App Player] " + resultMsg);
            }
            Map<String, Object> res = new LinkedHashMap<>();
            res.put("action", "ban");
            res.put("target", targetName);
            res.put("provider", banService.getProviderName());
            res.put("message", resultMsg);
            return res;
        }

        if ("kick".equals(action)) {
            Player online = Bukkit.getScheduler().callSyncMethod(plugin, () -> {
                Player p = target.getPlayer();
                requireOnline(p, targetName);
                return p;
            }).get(10, TimeUnit.SECONDS);
            String resultMsg = banService.kickPlayer(online, targetName, reason);
            if (auditLog) {
                plugin.getLogger().info("[App Player] " + resultMsg);
            }
            Map<String, Object> res = new LinkedHashMap<>();
            res.put("action", "kick");
            res.put("target", targetName);
            res.put("provider", banService.getProviderName());
            res.put("message", resultMsg);
            return res;
        }

        return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            Player online = target.getPlayer();
            String resultMsg;

            switch (action) {
                case "gamemode" -> {
                    requireOnline(online, targetName);
                    if (value == null || value.isBlank()) {
                        throw new IllegalArgumentException("请提供游戏模式（SURVIVAL / CREATIVE / ADVENTURE / SPECTATOR）");
                    }
                    GameMode gm = GameMode.valueOf(value.trim().toUpperCase(Locale.ROOT));
                    online.setGameMode(gm);
                    resultMsg = "已将 " + targetName + " 的游戏模式切换为 " + gm.name();
                }
                case "heal" -> {
                    requireOnline(online, targetName);
                    double maxHp = getMaxHealth(online);
                    online.setHealth(maxHp);
                    online.setFoodLevel(20);
                    online.setSaturation(20f);
                    online.setFireTicks(0);
                    resultMsg = "已恢复 " + targetName + " 的生命与饱食度";
                }
                case "feed" -> {
                    requireOnline(online, targetName);
                    online.setFoodLevel(20);
                    online.setSaturation(20f);
                    resultMsg = "已恢复 " + targetName + " 的饱食度";
                }
                case "op" -> {
                    target.setOp(true);
                    resultMsg = "已授予 " + targetName + " 管理员 (OP) 权限";
                }
                case "deop" -> {
                    target.setOp(false);
                    resultMsg = "已取消 " + targetName + " 的管理员 (OP) 权限";
                }
                case "msg" -> {
                    requireOnline(online, targetName);
                    if (value == null || value.isBlank()) {
                        throw new IllegalArgumentException("消息内容不能为空");
                    }
                    online.sendMessage(Component.text("[管理员] " + value));
                    resultMsg = "已向 " + targetName + " 发送私信";
                }
                case "tp" -> {
                    requireOnline(online, targetName);
                    if (value == null || value.isBlank()) {
                        throw new IllegalArgumentException("请提供目标玩家名或坐标（world,x,y,z）");
                    }
                    String trimmedVal = value.trim();
                    if (trimmedVal.contains(",")) {
                        String[] parts = trimmedVal.split(",");
                        if (parts.length != 4) {
                            throw new IllegalArgumentException("坐标格式应为 world,x,y,z");
                        }
                        World w = Bukkit.getWorld(parts[0].trim());
                        if (w == null) {
                            throw new IllegalArgumentException("世界不存在: " + parts[0].trim());
                        }
                        double x = Double.parseDouble(parts[1].trim());
                        double y = Double.parseDouble(parts[2].trim());
                        double z = Double.parseDouble(parts[3].trim());
                        online.teleport(new Location(w, x, y, z));
                        resultMsg = "已将 " + targetName + " 传送至 " + w.getName() + " (" + x + ", " + y + ", " + z + ")";
                    } else {
                        Player dest = Bukkit.getPlayerExact(trimmedVal);
                        if (dest == null) {
                            throw new IllegalArgumentException("传送目标玩家不在线: " + trimmedVal);
                        }
                        online.teleport(dest.getLocation());
                        resultMsg = "已将 " + targetName + " 传送至 " + dest.getName();
                    }
                }
                default -> throw new IllegalArgumentException("不支持的玩家操作: " + action);
            }

            if (auditLog) {
                plugin.getLogger().info("[App Player] " + resultMsg);
            }
            Map<String, Object> res = new LinkedHashMap<>();
            res.put("action", action);
            res.put("target", targetName);
            res.put("message", resultMsg);
            return res;
        }).get(10, TimeUnit.SECONDS);
    }

    private Map<String, Object> serializeOnlinePlayer(Player player) {
        Location loc = player.getLocation();
        InetSocketAddress addr = player.getAddress();
        String ip = (addr != null && addr.getAddress() != null) ? addr.getAddress().getHostAddress() : "";
        String displayName;
        try {
            displayName = PlainTextComponentSerializer.plainText().serialize(player.displayName());
        } catch (Throwable t) {
            displayName = player.getName();
        }

        Double balance = economyService.getBalanceOrNull(player);
        LuckPermsService.PlayerMeta lpMeta = luckPermsService.getPlayerMetaQuietly(player.getUniqueId());

        Map<String, Object> map = new LinkedHashMap<>();
        map.put("uuid", player.getUniqueId().toString());
        map.put("name", player.getName());
        map.put("displayName", displayName);
        map.put("online", true);
        map.put("health", round2(player.getHealth()));
        map.put("maxHealth", round2(getMaxHealth(player)));
        map.put("foodLevel", player.getFoodLevel());
        map.put("level", player.getLevel());
        map.put("gameMode", player.getGameMode().name());
        map.put("ping", player.getPing());
        map.put("world", loc.getWorld() != null ? loc.getWorld().getName() : "");
        map.put("x", round2(loc.getX()));
        map.put("y", round2(loc.getY()));
        map.put("z", round2(loc.getZ()));
        map.put("ip", ip);
        map.put("op", player.isOp());
        map.put("banned", false);
        map.put("balance", balance != null ? round2(balance) : null);
        map.put("balanceFormatted", balance != null ? economyService.formatSafe(balance) : "");
        map.put("primaryGroup", lpMeta.primaryGroup());
        map.put("prefix", lpMeta.prefix());
        map.put("suffix", lpMeta.suffix());
        map.put("firstPlayed", player.getFirstPlayed());
        map.put("lastSeen", System.currentTimeMillis());
        return map;
    }

    private List<Map<String, Object>> collectVanillaBannedPlayers() {
        List<Map<String, Object>> list = new ArrayList<>();
        try {
            ProfileBanList banList = Bukkit.getBanList(BanListType.PROFILE);
            for (var entry : banList.getEntries()) {
                org.bukkit.profile.PlayerProfile profile =
                        (entry.getBanTarget() instanceof org.bukkit.profile.PlayerProfile p) ? p : null;
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("name", profile != null && profile.getName() != null ? profile.getName() : "Unknown");
                item.put("uuid", profile != null && profile.getUniqueId() != null ? profile.getUniqueId().toString() : "");
                item.put("reason", entry.getReason() != null ? entry.getReason() : "");
                item.put("source", entry.getSource());
                item.put("provider", BanService.Provider.VANILLA.displayName());
                item.put("createdAt", entry.getCreated() != null ? entry.getCreated().getTime() : 0L);
                item.put("expiresAt", entry.getExpiration() != null ? entry.getExpiration().getTime() : 0L);
                list.add(item);
            }
        } catch (Throwable ignored) {
            // Fallback to basic banned set if needed
            for (OfflinePlayer p : Bukkit.getBannedPlayers()) {
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("name", p.getName() != null ? p.getName() : p.getUniqueId().toString());
                item.put("uuid", p.getUniqueId().toString());
                item.put("reason", "");
                item.put("source", "Server");
                item.put("provider", BanService.Provider.VANILLA.displayName());
                item.put("createdAt", 0L);
                item.put("expiresAt", 0L);
                list.add(item);
            }
        }
        return list;
    }

    // =========================================================================
    // Server Whitelist Management
    // =========================================================================

    public Map<String, Object> getWhitelistOverview() throws Exception {
        return Bukkit.getScheduler().callSyncMethod(plugin, this::buildWhitelistPayload)
                .get(10, TimeUnit.SECONDS);
    }

    public Map<String, Object> updateWhitelistSettings(
            Boolean enabled,
            Boolean enforced,
            boolean auditLog
    ) throws Exception {
        return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            if (enabled != null) {
                Bukkit.setWhitelist(enabled);
            }
            if (enforced != null) {
                setWhitelistEnforcedSafe(enforced);
            }
            Bukkit.reloadWhitelist();
            if (auditLog) {
                plugin.getLogger().info("[App Whitelist] 更新白名单设置: enabled="
                        + Bukkit.hasWhitelist() + ", enforced=" + isWhitelistEnforcedSafe());
            }
            return buildWhitelistPayload();
        }).get(10, TimeUnit.SECONDS);
    }

    public Map<String, Object> addWhitelistPlayer(String rawPlayer, boolean auditLog) throws Exception {
        String token = sanitizeWhitelistToken(rawPlayer);
        return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            UUID parsedUuid = parseUuidOrNull(token);
            String resolvedName = token;
            if (parsedUuid != null) {
                OfflinePlayer target = Bukkit.getOfflinePlayer(parsedUuid);
                target.setWhitelisted(true);
                Bukkit.reloadWhitelist();
                if (target.getName() != null && !target.getName().isBlank()) {
                    resolvedName = target.getName();
                }
            } else {
                Player online = Bukkit.getPlayerExact(token);
                if (online != null) {
                    online.setWhitelisted(true);
                    Bukkit.reloadWhitelist();
                    resolvedName = online.getName();
                } else {
                    OfflinePlayer cached = Bukkit.getOfflinePlayerIfCached(token);
                    if (cached != null) {
                        cached.setWhitelisted(true);
                        Bukkit.reloadWhitelist();
                        if (cached.getName() != null && !cached.getName().isBlank()) {
                            resolvedName = cached.getName();
                        }
                    } else {
                        // Dispatch vanilla/Paper whitelist command first so online-mode / Velocity profiles resolve real UUIDs
                        boolean dispatched = Bukkit.dispatchCommand(Bukkit.getConsoleSender(), "minecraft:whitelist add " + token);
                        if (!dispatched) {
                            Bukkit.dispatchCommand(Bukkit.getConsoleSender(), "whitelist add " + token);
                        }
                        if (!isNameWhitelisted(token)) {
                            if (!Bukkit.getOnlineMode()) {
                                OfflinePlayer offline = Bukkit.getOfflinePlayer(token);
                                offline.setWhitelisted(true);
                                Bukkit.reloadWhitelist();
                            } else {
                                throw new IllegalArgumentException("添加白名单失败：未找到正版账号 " + token + "（请确认玩家名拼写或改用 UUID）");
                            }
                        }
                    }
                }
            }
            if (auditLog) {
                plugin.getLogger().info("[App Whitelist] 已将玩家加入白名单: " + resolvedName);
            }
            Map<String, Object> payload = buildWhitelistPayload();
            payload.put("added", resolvedName);
            return payload;
        }).get(10, TimeUnit.SECONDS);
    }

    public Map<String, Object> removeWhitelistPlayer(String rawPlayer, boolean auditLog) throws Exception {
        String token = sanitizeWhitelistToken(rawPlayer);
        return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
            UUID parsedUuid = parseUuidOrNull(token);
            OfflinePlayer matched = null;
            for (OfflinePlayer p : Bukkit.getWhitelistedPlayers()) {
                if (parsedUuid != null && parsedUuid.equals(p.getUniqueId())) {
                    matched = p;
                    break;
                }
                if (p.getName() != null && p.getName().equalsIgnoreCase(token)) {
                    matched = p;
                    break;
                }
            }
            if (matched == null) {
                throw new IllegalArgumentException("白名单中未找到该玩家: " + token);
            }
            String displayName = matched.getName() != null ? matched.getName() : matched.getUniqueId().toString();
            matched.setWhitelisted(false);
            Bukkit.reloadWhitelist();
            if (auditLog) {
                plugin.getLogger().info("[App Whitelist] 已将玩家移出白名单: " + displayName);
            }
            Map<String, Object> payload = buildWhitelistPayload();
            payload.put("removed", displayName);
            return payload;
        }).get(10, TimeUnit.SECONDS);
    }

    private Map<String, Object> buildWhitelistPayload() {
        Set<OfflinePlayer> whitelisted = Bukkit.getWhitelistedPlayers();
        List<Map<String, Object>> entries = new ArrayList<>(whitelisted.size());
        for (OfflinePlayer p : whitelisted) {
            Map<String, Object> item = new LinkedHashMap<>();
            String uuidStr = p.getUniqueId().toString();
            String name = (p.getName() != null && !p.getName().isBlank()) ? p.getName() : uuidStr;
            item.put("uuid", uuidStr);
            item.put("name", name);
            item.put("online", p.isOnline());
            item.put("op", p.isOp());
            item.put("lastSeen", p.getLastSeen());
            entries.add(item);
        }
        entries.sort(Comparator
                .comparing((Map<String, Object> m) -> !Boolean.TRUE.equals(m.get("online")))
                .thenComparing(m -> String.valueOf(m.get("name")).toLowerCase(Locale.ROOT)));

        Map<String, Object> res = new LinkedHashMap<>();
        res.put("enabled", Bukkit.hasWhitelist());
        res.put("enforced", isWhitelistEnforcedSafe());
        res.put("count", entries.size());
        res.put("players", entries);
        return res;
    }

    private static boolean isNameWhitelisted(String name) {
        for (OfflinePlayer p : Bukkit.getWhitelistedPlayers()) {
            if (p.getName() != null && p.getName().equalsIgnoreCase(name)) {
                return true;
            }
        }
        return false;
    }

    private static boolean isWhitelistEnforcedSafe() {
        try {
            return Bukkit.isWhitelistEnforced();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static void setWhitelistEnforcedSafe(boolean enforced) {
        try {
            Bukkit.setWhitelistEnforced(enforced);
        } catch (Throwable ignored) {
            // Older forks without enforce-whitelist API ignore gracefully
        }
    }

    static String sanitizeWhitelistToken(String raw) {
        if (raw == null || raw.isBlank()) {
            throw new IllegalArgumentException("玩家名称或 UUID 不能为空");
        }
        String trimmed = raw.trim();
        if (!SAFE_WHITELIST_TOKEN.matcher(trimmed).matches()) {
            throw new IllegalArgumentException("非法的玩家名称或 UUID（禁止包含空格或特殊字符）: " + trimmed);
        }
        return trimmed;
    }

    private static UUID parseUuidOrNull(String value) {
        try {
            return UUID.fromString(value);
        } catch (IllegalArgumentException ignored) {
            return null;
        }
    }

    /**
     * Compatible across Paper 1.21.0 - 1.21.5+ (where GENERIC_MAX_HEALTH was renamed to MAX_HEALTH).
     */
    private static double getMaxHealth(Player player) {
        Attribute attr = Registry.ATTRIBUTE.get(NamespacedKey.minecraft("max_health"));
        if (attr == null) {
            attr = Registry.ATTRIBUTE.get(NamespacedKey.minecraft("generic.max_health"));
        }
        if (attr != null) {
            AttributeInstance instance = player.getAttribute(attr);
            if (instance != null) {
                return instance.getValue();
            }
        }
        return 20.0;
    }

    private static void requireOnline(Player player, String name) {
        if (player == null || !player.isOnline()) {
            throw new IllegalStateException("玩家当前不在线，无法执行此操作: " + name);
        }
    }

    private static double round2(double value) {
        return Math.round(value * 100.0) / 100.0;
    }
}
