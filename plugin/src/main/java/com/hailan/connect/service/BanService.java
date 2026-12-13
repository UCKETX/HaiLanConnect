package com.hailan.connect.service;

import com.hailan.connect.config.BridgeConfig;
import io.papermc.paper.ban.BanListType;
import net.kyori.adventure.text.Component;
import org.bukkit.Bukkit;
import org.bukkit.OfflinePlayer;
import org.bukkit.ban.ProfileBanList;
import org.bukkit.entity.Player;
import org.bukkit.plugin.PluginManager;
import org.bukkit.plugin.java.JavaPlugin;

import java.lang.reflect.Method;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

/**
 * Multi-backend ban & kick integration layer supporting:
 * LiteBans (native SQL/API reflection + namespaced commands),
 * LibertyBans, AdvancedBan, CMI, EssentialsX, custom command templates, and Vanilla Paper.
 *
 * All external database queries run strictly OFF the Paper main server thread.
 */
public final class BanService {

    private static final int MAX_ACTIVE_BANS = 200;
    private static final long EXTERNAL_DB_SETTLE_MS = 150L;
    private static final Pattern SAFE_TARGET_PATTERN = Pattern.compile("^[A-Za-z0-9_.\\-:*]{1,64}$");
    private static final Pattern CONTROL_CHARS = Pattern.compile("[\\r\\n\\t\\u0000]");

    public enum Provider {
        LITEBANS("LiteBans"),
        LIBERTYBANS("LibertyBans"),
        ADVANCEDBAN("AdvancedBan"),
        CMI("CMI"),
        ESSENTIALS("Essentials"),
        CUSTOM("Custom"),
        VANILLA("Vanilla");

        private final String displayName;

        Provider(String displayName) {
            this.displayName = displayName;
        }

        public String displayName() {
            return displayName;
        }

        public boolean isExternalAsyncDb() {
            return this == LITEBANS || this == LIBERTYBANS || this == ADVANCEDBAN;
        }
    }

    @FunctionalInterface
    interface CommandDispatcher {
        boolean dispatch(String command) throws Exception;
    }

    private final JavaPlugin plugin;
    private final BridgeConfig config;
    private final CommandDispatcher commandDispatcher;
    private final boolean useBukkitRuntime;
    private volatile Provider activeProvider = Provider.VANILLA;

    public BanService(JavaPlugin plugin, BridgeConfig config) {
        this.plugin = plugin;
        this.config = config;
        this.useBukkitRuntime = true;
        this.commandDispatcher = cmd -> Bukkit.getScheduler().callSyncMethod(
                plugin,
                () -> Bukkit.dispatchCommand(Bukkit.getConsoleSender(), cmd)
        ).get(10, TimeUnit.SECONDS);
        refreshHook();
    }

    /**
     * Package-private constructor for pure unit tests without a running Bukkit server.
     */
    BanService(BridgeConfig config, Provider fixedProvider, CommandDispatcher dispatcher) {
        this.plugin = null;
        this.config = config;
        this.useBukkitRuntime = false;
        this.activeProvider = fixedProvider != null ? fixedProvider : Provider.VANILLA;
        this.commandDispatcher = dispatcher;
    }

    public void refreshHook() {
        if (!useBukkitRuntime) {
            return;
        }
        String configured = config != null ? config.getBanProvider() : "auto";
        PluginManager pm = Bukkit.getPluginManager();

        this.activeProvider = switch (configured) {
            case "litebans" -> pm.isPluginEnabled("LiteBans") ? Provider.LITEBANS : Provider.VANILLA;
            case "libertybans" -> pm.isPluginEnabled("LibertyBans") ? Provider.LIBERTYBANS : Provider.VANILLA;
            case "advancedban" -> pm.isPluginEnabled("AdvancedBan") ? Provider.ADVANCEDBAN : Provider.VANILLA;
            case "cmi" -> pm.isPluginEnabled("CMI") ? Provider.CMI : Provider.VANILLA;
            case "essentials", "essentialsx" -> pm.isPluginEnabled("Essentials") ? Provider.ESSENTIALS : Provider.VANILLA;
            case "custom" -> Provider.CUSTOM;
            case "vanilla" -> Provider.VANILLA;
            default -> detectAuto(pm);
        };
    }

    private static Provider detectAuto(PluginManager pm) {
        if (pm.isPluginEnabled("LiteBans")) {
            return Provider.LITEBANS;
        }
        if (pm.isPluginEnabled("LibertyBans")) {
            return Provider.LIBERTYBANS;
        }
        if (pm.isPluginEnabled("AdvancedBan")) {
            return Provider.ADVANCEDBAN;
        }
        if (pm.isPluginEnabled("CMI")) {
            return Provider.CMI;
        }
        if (pm.isPluginEnabled("Essentials")) {
            return Provider.ESSENTIALS;
        }
        return Provider.VANILLA;
    }

    public Provider getActiveProvider() {
        return activeProvider;
    }

    public String getProviderName() {
        return activeProvider.displayName();
    }

    public boolean isExternalBanPluginActive() {
        return activeProvider != Provider.VANILLA;
    }

    /**
     * Must be invoked OFF the Paper main server thread!
     * Merges active external ban plugin entries (LiteBans / LibertyBans / AdvancedBan)
     * with any non-duplicate vanilla Paper ProfileBanList entries.
     */
    public List<Map<String, Object>> listActiveBans(List<Map<String, Object>> vanillaBans) {
        List<Map<String, Object>> external = switch (activeProvider) {
            case LITEBANS -> queryLiteBansActiveBans();
            case LIBERTYBANS -> queryLibertyBansActiveBans();
            case ADVANCEDBAN -> queryAdvancedBanActiveBans();
            default -> List.of();
        };
        return mergeBanLists(external, vanillaBans);
    }

    /**
     * Must be invoked OFF the Paper main server thread!
     */
    public boolean isPlayerBanned(UUID uuid, boolean vanillaBanned) {
        if (vanillaBanned) {
            return true;
        }
        if (uuid == null) {
            return false;
        }
        return switch (activeProvider) {
            case LITEBANS -> isLiteBansBanned(uuid);
            case LIBERTYBANS -> isLibertyBansBanned(uuid);
            case ADVANCEDBAN -> isAdvancedBanBanned(uuid);
            default -> false;
        };
    }

    /**
     * Issues a permanent or temporary ban through the active ban provider (off-main-thread entrypoint).
     */
    public String banPlayer(
            OfflinePlayer target,
            String targetName,
            String rawReason,
            long durationMinutes
    ) throws Exception {
        String reason = sanitizeReason(rawReason, "违反服务器规则");
        Provider provider = this.activeProvider;

        if (provider == Provider.VANILLA) {
            return Bukkit.getScheduler().callSyncMethod(plugin, () -> {
                Date expires = durationMinutes > 0
                        ? new Date(System.currentTimeMillis() + durationMinutes * 60_000L)
                        : null;
                target.ban(reason, expires, "HaiLanConnect");
                Player online = target.getPlayer();
                if (online != null && online.isOnline()) {
                    online.kick(Component.text("你已被封禁: " + reason));
                }
                return "已封禁玩家 " + targetName + (expires == null ? "（永久）" : "（" + durationMinutes + " 分钟）");
            }).get(10, TimeUnit.SECONDS);
        }

        String targetToken = resolveCommandTarget(target, targetName);
        String uuidStr = target != null && target.getUniqueId() != null ? target.getUniqueId().toString() : targetToken;
        String cmd = buildBanCommand(provider, targetToken, uuidStr, durationMinutes, reason, config.getBanCommands());
        boolean ok = commandDispatcher.dispatch(cmd);
        if (!ok) {
            throw new IllegalStateException("封禁指令执行失败（请确认 " + provider.displayName() + " 已启用）: /" + cmd);
        }
        awaitExternalDbSettle(provider);
        return "已通过 " + provider.displayName() + " 封禁玩家 " + targetName
                + (durationMinutes <= 0 ? "（永久）" : "（" + formatDurationToken(durationMinutes) + "）");
    }

    /**
     * Issues an unban through the active ban provider AND clears any lingering vanilla ban entry.
     */
    public String unbanPlayer(String rawTargetQuery, boolean auditLog) throws Exception {
        return unbanPlayer(rawTargetQuery, "", auditLog);
    }

    /**
     * Issues an unban with an explicit reason (required by LiteBans when
     * {@code require_unban_unmute_reason: true}) AND clears any lingering vanilla ban entry.
     */
    public String unbanPlayer(String rawTargetQuery, String rawReason, boolean auditLog) throws Exception {
        String trimmed = sanitizeTarget(rawTargetQuery);
        String reason = sanitizeReason(rawReason, "管理员解封");
        Provider provider = this.activeProvider;

        boolean vanillaPardoned = false;
        String resolvedName = null;
        if (useBukkitRuntime) {
            VanillaUnbanResult vanillaRes = Bukkit.getScheduler().callSyncMethod(plugin, () -> pardonVanilla(trimmed))
                    .get(10, TimeUnit.SECONDS);
            vanillaPardoned = vanillaRes.pardoned();
            resolvedName = vanillaRes.resolvedName();
        }

        if (provider == Provider.VANILLA) {
            if (!vanillaPardoned) {
                throw new IllegalArgumentException("封禁列表中未找到该玩家: " + trimmed);
            }
            if (auditLog && plugin != null) {
                plugin.getLogger().info("[App Player] 解封玩家: " + trimmed + " (" + reason + ")");
            }
            return "已解除封禁: " + trimmed;
        }

        // LiteBans & LibertyBans accept UUID, username, or IP directly; other plugins prefer cached username if available
        String cmdTarget = (provider == Provider.LITEBANS || provider == Provider.LIBERTYBANS)
                ? trimmed
                : (resolvedName != null && SAFE_TARGET_PATTERN.matcher(resolvedName).matches() ? resolvedName : trimmed);
        String cmd = buildUnbanCommand(provider, cmdTarget, trimmed, reason, config.getBanCommands());
        boolean ok = commandDispatcher.dispatch(cmd);
        if (!ok && !vanillaPardoned) {
            throw new IllegalStateException("解封指令执行失败（请确认 " + provider.displayName() + " 已启用）: /" + cmd);
        }
        awaitExternalDbSettle(provider);
        if (auditLog && plugin != null) {
            plugin.getLogger().info("[App Player] 通过 " + provider.displayName() + " 解封玩家: " + trimmed + " (" + reason + ")");
        }
        return "已通过 " + provider.displayName() + " 解除封禁: " + (resolvedName != null ? resolvedName : trimmed);
    }

    /**
     * Kicks an online player; uses the active ban plugin's kick command when available so
     * kicks are recorded in punishment history (with vanilla kick fallback).
     */
    public String kickPlayer(Player online, String targetName, String rawReason) throws Exception {
        String reason = sanitizeReason(rawReason, "已被管理员移出服务器");
        Provider provider = this.activeProvider;

        if (provider == Provider.VANILLA) {
            Bukkit.getScheduler().callSyncMethod(plugin, () -> {
                online.kick(Component.text(reason));
                return true;
            }).get(10, TimeUnit.SECONDS);
            return "已踢出玩家 " + targetName;
        }

        String targetToken = resolveCommandTarget(online, targetName);
        String uuidStr = online != null && online.getUniqueId() != null ? online.getUniqueId().toString() : targetToken;
        String cmd = buildKickCommand(provider, targetToken, uuidStr, reason, config.getBanCommands());
        boolean dispatched = commandDispatcher.dispatch(cmd);
        if (useBukkitRuntime) {
            // Ensure player is actually disconnected even if the external plugin ignored or exempted kick
            Bukkit.getScheduler().callSyncMethod(plugin, () -> {
                if (online != null && online.isOnline() && !dispatched) {
                    online.kick(Component.text(reason));
                }
                return true;
            }).get(10, TimeUnit.SECONDS);
        }
        return "已通过 " + provider.displayName() + " 踢出玩家 " + targetName;
    }

    // =========================================================================
    // LiteBans Reflection Bridge (litebans.api.Database)
    // =========================================================================

    private List<Map<String, Object>> queryLiteBansActiveBans() {
        try {
            Object db = getLiteBansDatabase();
            if (db == null) {
                return List.of();
            }
            return readLiteBansActiveBans(db, System.currentTimeMillis());
        } catch (Throwable t) {
            logWarn("读取 LiteBans 封禁列表失败，已降级为原版列表: " + t.getMessage());
            return List.of();
        }
    }

    private boolean isLiteBansBanned(UUID uuid) {
        try {
            Object db = getLiteBansDatabase();
            if (db == null) {
                return false;
            }
            Method m = db.getClass().getMethod("isPlayerBanned", UUID.class, String.class);
            Object res = m.invoke(db, uuid, null);
            return Boolean.TRUE.equals(res);
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static Object getLiteBansDatabase() throws Exception {
        Class<?> dbClass = Class.forName("litebans.api.Database");
        Method getMethod = dbClass.getMethod("get");
        return getMethod.invoke(null);
    }

    /**
     * Package-private for unit testing with mock/H2 Database stubs.
     */
    List<Map<String, Object>> readLiteBansActiveBans(Object db, long nowMs) throws Exception {
        Method prepareStmt = db.getClass().getMethod("prepareStatement", String.class);
        Method getPlayerName = null;
        try {
            getPlayerName = db.getClass().getMethod("getPlayerName", UUID.class);
        } catch (NoSuchMethodException ignored) {
        }

        String sqlBool = "SELECT uuid, ip, reason, banned_by_name, time, until FROM {bans} "
                + "WHERE active = ? AND (until <= 0 OR until > ?) ORDER BY time DESC LIMIT " + MAX_ACTIVE_BANS;

        try (PreparedStatement ps = (PreparedStatement) prepareStmt.invoke(db, sqlBool)) {
            ps.setBoolean(1, true);
            ps.setLong(2, nowMs);
            return readLiteBansResultSet(ps, db, getPlayerName);
        } catch (SQLException boolSqlEx) {
            // Fallback for SQL dialects storing active as integer/bit without boolean binding
            String sqlInt = "SELECT uuid, ip, reason, banned_by_name, time, until FROM {bans} "
                    + "WHERE active = 1 AND (until <= 0 OR until > ?) ORDER BY time DESC LIMIT " + MAX_ACTIVE_BANS;
            try (PreparedStatement ps = (PreparedStatement) prepareStmt.invoke(db, sqlInt)) {
                ps.setLong(1, nowMs);
                return readLiteBansResultSet(ps, db, getPlayerName);
            }
        }
    }

    private List<Map<String, Object>> readLiteBansResultSet(
            PreparedStatement ps,
            Object db,
            Method getPlayerName
    ) throws Exception {
        List<Map<String, Object>> list = new ArrayList<>();
        try (ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                String rawUuid = safe(rs.getString("uuid")).trim();
                String ip = safe(rs.getString("ip")).trim();
                String reason = ConsoleService.stripFormatting(safe(rs.getString("reason")));
                String source = safe(rs.getString("banned_by_name")).trim();
                if (source.isEmpty()) {
                    source = "LiteBans";
                }
                long createdAt = rs.getLong("time");
                long until = rs.getLong("until");
                long expiresAt = until > 0L ? until : 0L;

                String uuidOut = "";
                String nameOut = "";
                if (!rawUuid.isEmpty() && !"#".equals(rawUuid)) {
                    try {
                        UUID parsed = UUID.fromString(rawUuid);
                        uuidOut = parsed.toString();
                        if (getPlayerName != null) {
                            Object lookedUp = getPlayerName.invoke(db, parsed);
                            if (lookedUp != null && !lookedUp.toString().isBlank()) {
                                nameOut = lookedUp.toString().trim();
                            }
                        }
                        if (nameOut.isEmpty() && useBukkitRuntime) {
                            String offlineName = Bukkit.getOfflinePlayer(parsed).getName();
                            if (offlineName != null && !offlineName.isBlank()) {
                                nameOut = offlineName;
                            }
                        }
                    } catch (IllegalArgumentException ignored) {
                        // Non-UUID identifier (e.g. IP or wildcard)
                    }
                }
                if (nameOut.isEmpty()) {
                    if (!ip.isEmpty() && !"#".equals(ip)) {
                        nameOut = ip;
                    } else if (!uuidOut.isEmpty()) {
                        nameOut = uuidOut;
                    } else {
                        nameOut = "Unknown";
                    }
                }

                Map<String, Object> item = new LinkedHashMap<>();
                item.put("name", nameOut);
                item.put("uuid", uuidOut);
                item.put("reason", reason);
                item.put("source", source);
                item.put("provider", Provider.LITEBANS.displayName());
                item.put("createdAt", createdAt);
                item.put("expiresAt", expiresAt);
                list.add(item);
            }
        }
        return list;
    }

    // =========================================================================
    // LibertyBans Reflection Bridge
    // =========================================================================

    private List<Map<String, Object>> queryLibertyBansActiveBans() {
        try {
            Object api = getLibertyBansApi();
            if (api == null) {
                return List.of();
            }
            Object selector = api.getClass().getMethod("getSelector").invoke(api);
            Object builder = selector.getClass().getMethod("selectionBuilder").invoke(selector);

            Class<?> typeEnum = Class.forName("space.arim.libertybans.api.PunishmentType");
            @SuppressWarnings("unchecked")
            Object banType = Enum.valueOf((Class<Enum>) typeEnum, "BAN");
            builder.getClass().getMethod("type", typeEnum).invoke(builder, banType);
            try {
                builder.getClass().getMethod("activeOnly", boolean.class).invoke(builder, true);
            } catch (NoSuchMethodException ignored) {
                // Older/newer builder default
            }
            Object selection = builder.getClass().getMethod("build").invoke(builder);
            Object stage = selection.getClass().getMethod("getAllSpecificPunishments").invoke(selection);
            if (!(stage instanceof CompletionStage<?> cs)) {
                return List.of();
            }
            Object rawList = cs.toCompletableFuture().get(5, TimeUnit.SECONDS);
            if (!(rawList instanceof Collection<?> punishments)) {
                return List.of();
            }

            List<Map<String, Object>> list = new ArrayList<>();
            long nowMs = System.currentTimeMillis();
            for (Object p : punishments) {
                if (list.size() >= MAX_ACTIVE_BANS) {
                    break;
                }
                Instant end = invokeInstant(p, "getEndDate");
                long expiresAt = (end != null && end.toEpochMilli() > 0 && end.getEpochSecond() < 253402300799L)
                        ? end.toEpochMilli()
                        : 0L;
                if (expiresAt > 0 && expiresAt <= nowMs) {
                    continue;
                }
                Instant start = invokeInstant(p, "getStartDate");
                long createdAt = start != null ? start.toEpochMilli() : 0L;
                String reason = ConsoleService.stripFormatting(safe(invokeString(p, "getReason")));
                String uuidStr = "";
                String name = "Unknown";
                try {
                    Object victim = p.getClass().getMethod("getVictim").invoke(p);
                    if (victim != null) {
                        try {
                            Object u = victim.getClass().getMethod("getUUID").invoke(victim);
                            if (u instanceof UUID uuid) {
                                uuidStr = uuid.toString();
                                if (useBukkitRuntime) {
                                    String cached = Bukkit.getOfflinePlayer(uuid).getName();
                                    name = (cached != null && !cached.isBlank()) ? cached : uuidStr;
                                } else {
                                    name = uuidStr;
                                }
                            }
                        } catch (NoSuchMethodException ignored) {
                            name = safe(victim.toString());
                        }
                    }
                } catch (Throwable ignored) {
                }

                Map<String, Object> item = new LinkedHashMap<>();
                item.put("name", name);
                item.put("uuid", uuidStr);
                item.put("reason", reason);
                item.put("source", "LibertyBans");
                item.put("provider", Provider.LIBERTYBANS.displayName());
                item.put("createdAt", createdAt);
                item.put("expiresAt", expiresAt);
                list.add(item);
            }
            return list;
        } catch (Throwable t) {
            logWarn("读取 LibertyBans 封禁列表失败，已降级为原版列表: " + t.getMessage());
            return List.of();
        }
    }

    private boolean isLibertyBansBanned(UUID uuid) {
        try {
            Object api = getLibertyBansApi();
            if (api == null) {
                return false;
            }
            Object selector = api.getClass().getMethod("getSelector").invoke(api);
            Class<?> typeEnum = Class.forName("space.arim.libertybans.api.PunishmentType");
            @SuppressWarnings("unchecked")
            Object banType = Enum.valueOf((Class<Enum>) typeEnum, "BAN");
            Object stage = selector.getClass()
                    .getMethod("getCachedPlayerPunishments", UUID.class, typeEnum)
                    .invoke(selector, uuid, banType);
            if (stage instanceof CompletionStage<?> cs) {
                Object res = cs.toCompletableFuture().get(3, TimeUnit.SECONDS);
                return res instanceof Collection<?> col && !col.isEmpty();
            }
        } catch (Throwable ignored) {
        }
        return false;
    }

    private static Object getLibertyBansApi() throws Exception {
        Class<?> omnibusProvider = Class.forName("space.arim.omnibus.OmnibusProvider");
        Object omnibus = omnibusProvider.getMethod("getOmnibus").invoke(null);
        Object registry = omnibus.getClass().getMethod("getRegistry").invoke(omnibus);
        Class<?> lbClass = Class.forName("space.arim.libertybans.api.LibertyBans");
        Object opt = registry.getClass().getMethod("getProvider", Class.class).invoke(registry, lbClass);
        return (opt instanceof Optional<?> o) ? o.orElse(null) : null;
    }

    // =========================================================================
    // AdvancedBan Reflection Bridge
    // =========================================================================

    private List<Map<String, Object>> queryAdvancedBanActiveBans() {
        try {
            Class<?> pmClass = Class.forName("me.leoko.advancedban.manager.PunishmentManager");
            Object pm = pmClass.getMethod("get").invoke(null);
            Object rawList = pmClass.getMethod("getLoadedPunishments", boolean.class).invoke(pm, false);
            if (!(rawList instanceof Collection<?> punishments)) {
                return List.of();
            }
            List<Map<String, Object>> list = new ArrayList<>();
            long nowMs = System.currentTimeMillis();
            for (Object p : punishments) {
                if (list.size() >= MAX_ACTIVE_BANS) {
                    break;
                }
                Object typeObj = p.getClass().getMethod("getType").invoke(p);
                String typeName = typeObj != null ? typeObj.toString().toUpperCase(Locale.ROOT) : "";
                if (!typeName.contains("BAN")) {
                    continue;
                }
                Object expired = p.getClass().getMethod("isExpired").invoke(p);
                if (Boolean.TRUE.equals(expired)) {
                    continue;
                }
                long end = invokeLong(p, "getEnd");
                long expiresAt = end > 0 ? end : 0L;
                if (expiresAt > 0 && expiresAt <= nowMs) {
                    continue;
                }
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("name", nonBlank(invokeString(p, "getName"), "Unknown"));
                item.put("uuid", formatUndashedUuid(invokeString(p, "getUuid")));
                item.put("reason", ConsoleService.stripFormatting(safe(invokeString(p, "getReason"))));
                item.put("source", nonBlank(invokeString(p, "getOperator"), "AdvancedBan"));
                item.put("provider", Provider.ADVANCEDBAN.displayName());
                item.put("createdAt", invokeLong(p, "getStart"));
                item.put("expiresAt", expiresAt);
                list.add(item);
            }
            return list;
        } catch (Throwable t) {
            logWarn("读取 AdvancedBan 封禁列表失败，已降级为原版列表: " + t.getMessage());
            return List.of();
        }
    }

    private boolean isAdvancedBanBanned(UUID uuid) {
        try {
            Class<?> pmClass = Class.forName("me.leoko.advancedban.manager.PunishmentManager");
            Object pm = pmClass.getMethod("get").invoke(null);
            Method isBanned = pmClass.getMethod("isBanned", String.class);
            String noDash = uuid.toString().replace("-", "");
            return Boolean.TRUE.equals(isBanned.invoke(pm, noDash))
                    || Boolean.TRUE.equals(isBanned.invoke(pm, uuid.toString()));
        } catch (Throwable ignored) {
            return false;
        }
    }

    // =========================================================================
    // Vanilla Helpers, Command Formatting & Deduplication
    // =========================================================================

    private record VanillaUnbanResult(boolean pardoned, String resolvedName) {
    }

    private VanillaUnbanResult pardonVanilla(String trimmed) {
        ProfileBanList banList = Bukkit.getBanList(BanListType.PROFILE);
        boolean pardoned = false;
        String resolvedName = null;

        for (var entry : banList.getEntries()) {
            if (!(entry.getBanTarget() instanceof org.bukkit.profile.PlayerProfile profile)) {
                continue;
            }
            boolean nameMatch = profile.getName() != null && profile.getName().equalsIgnoreCase(trimmed);
            boolean uuidMatch = profile.getUniqueId() != null && profile.getUniqueId().toString().equalsIgnoreCase(trimmed);
            if (nameMatch || uuidMatch) {
                resolvedName = profile.getName();
                banList.pardon(profile);
                pardoned = true;
                break;
            }
        }
        if (resolvedName == null) {
            try {
                UUID u = UUID.fromString(trimmed);
                OfflinePlayer byUuid = Bukkit.getOfflinePlayer(u);
                if (byUuid.getName() != null && !byUuid.getName().isBlank()) {
                    resolvedName = byUuid.getName();
                }
                if (!pardoned && byUuid.isBanned()) {
                    banList.pardon(byUuid.getPlayerProfile());
                    pardoned = true;
                }
            } catch (IllegalArgumentException ignored) {
                OfflinePlayer cached = Bukkit.getOfflinePlayerIfCached(trimmed);
                if (cached != null) {
                    resolvedName = cached.getName();
                    if (!pardoned && cached.isBanned()) {
                        banList.pardon(cached.getPlayerProfile());
                        pardoned = true;
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        return new VanillaUnbanResult(pardoned, resolvedName);
    }

    static List<Map<String, Object>> mergeBanLists(
            List<Map<String, Object>> externalBans,
            List<Map<String, Object>> vanillaBans
    ) {
        List<Map<String, Object>> merged = new ArrayList<>();
        Set<String> seenKeys = new LinkedHashSet<>();

        if (externalBans != null) {
            for (Map<String, Object> item : externalBans) {
                merged.add(item);
                recordDedupeKeys(seenKeys, item);
            }
        }
        if (vanillaBans != null) {
            for (Map<String, Object> item : vanillaBans) {
                String uuidKey = safe(String.valueOf(item.getOrDefault("uuid", ""))).trim().toLowerCase(Locale.ROOT);
                String nameKey = safe(String.valueOf(item.getOrDefault("name", ""))).trim().toLowerCase(Locale.ROOT);
                if ((!uuidKey.isEmpty() && seenKeys.contains("u:" + uuidKey))
                        || (!nameKey.isEmpty() && seenKeys.contains("n:" + nameKey))) {
                    continue;
                }
                Map<String, Object> copy = new LinkedHashMap<>(item);
                copy.putIfAbsent("provider", Provider.VANILLA.displayName());
                merged.add(copy);
                recordDedupeKeys(seenKeys, copy);
            }
        }
        return merged;
    }

    private static void recordDedupeKeys(Set<String> seen, Map<String, Object> item) {
        String uuid = safe(String.valueOf(item.getOrDefault("uuid", ""))).trim().toLowerCase(Locale.ROOT);
        String name = safe(String.valueOf(item.getOrDefault("name", ""))).trim().toLowerCase(Locale.ROOT);
        if (!uuid.isEmpty()) {
            seen.add("u:" + uuid);
        }
        if (!name.isEmpty()) {
            seen.add("n:" + name);
        }
    }

    static String buildBanCommand(
            Provider provider,
            String targetToken,
            String uuid,
            long durationMinutes,
            String sanitizedReason,
            BridgeConfig.BanCommands customTemplates
    ) {
        String safeTarget = sanitizeTarget(targetToken);
        String duration = formatDurationToken(durationMinutes);
        boolean temp = durationMinutes > 0;

        return switch (provider) {
            case LITEBANS -> temp
                    ? "litebans:tempban " + safeTarget + " " + duration + " " + sanitizedReason
                    : "litebans:ban " + safeTarget + " " + sanitizedReason;
            case LIBERTYBANS -> temp
                    ? "libertybans:ban " + safeTarget + " " + duration + " " + sanitizedReason
                    : "libertybans:ban " + safeTarget + " " + sanitizedReason;
            case ADVANCEDBAN -> temp
                    ? "advancedban:tempban " + safeTarget + " " + duration + " " + sanitizedReason
                    : "advancedban:ban " + safeTarget + " " + sanitizedReason;
            case CMI -> temp
                    ? "cmi:tempban " + safeTarget + " " + duration + " " + sanitizedReason
                    : "cmi:ban " + safeTarget + " " + sanitizedReason;
            case ESSENTIALS -> temp
                    ? "essentials:tempban " + safeTarget + " " + duration + " " + sanitizedReason
                    : "essentials:ban " + safeTarget + " " + sanitizedReason;
            case CUSTOM -> applyTemplate(
                    temp ? customTemplates.tempban() : customTemplates.ban(),
                    safeTarget,
                    uuid,
                    duration,
                    sanitizedReason
            );
            case VANILLA -> "ban " + safeTarget + " " + sanitizedReason;
        };
    }

    static String buildUnbanCommand(
            Provider provider,
            String targetToken,
            String uuid,
            BridgeConfig.BanCommands customTemplates
    ) {
        return buildUnbanCommand(provider, targetToken, uuid, "管理员解封", customTemplates);
    }

    static String buildUnbanCommand(
            Provider provider,
            String targetToken,
            String uuid,
            String sanitizedReason,
            BridgeConfig.BanCommands customTemplates
    ) {
        String safeTarget = sanitizeTarget(targetToken);
        String reason = sanitizeReason(sanitizedReason, "管理员解封");
        return switch (provider) {
            case LITEBANS -> "litebans:unban " + safeTarget + " " + reason;
            case LIBERTYBANS -> "libertybans:unban " + safeTarget + " " + reason;
            case ADVANCEDBAN -> "advancedban:unban " + safeTarget;
            case CMI -> "cmi:unban " + safeTarget;
            case ESSENTIALS -> "essentials:unban " + safeTarget;
            case CUSTOM -> applyTemplate(customTemplates.unban(), safeTarget, uuid, "", reason);
            case VANILLA -> "pardon " + safeTarget;
        };
    }

    static String buildKickCommand(
            Provider provider,
            String targetToken,
            String uuid,
            String sanitizedReason,
            BridgeConfig.BanCommands customTemplates
    ) {
        String safeTarget = sanitizeTarget(targetToken);
        return switch (provider) {
            case LITEBANS -> "litebans:kick " + safeTarget + " " + sanitizedReason;
            case LIBERTYBANS -> "libertybans:kick " + safeTarget + " " + sanitizedReason;
            case ADVANCEDBAN -> "advancedban:kick " + safeTarget + " " + sanitizedReason;
            case CMI -> "cmi:kick " + safeTarget + " " + sanitizedReason;
            case ESSENTIALS -> "essentials:kick " + safeTarget + " " + sanitizedReason;
            case CUSTOM -> applyTemplate(customTemplates.kick(), safeTarget, uuid, "", sanitizedReason);
            case VANILLA -> "kick " + safeTarget + " " + sanitizedReason;
        };
    }

    static String applyTemplate(String template, String player, String uuid, String duration, String reason) {
        String tpl = (template == null || template.isBlank()) ? "ban {player} {reason}" : template.trim();
        if (tpl.startsWith("/")) {
            tpl = tpl.substring(1).trim();
        }
        return tpl.replace("{player}", player)
                .replace("{uuid}", uuid != null ? uuid : player)
                .replace("{duration}", duration != null ? duration : "")
                .replace("{reason}", reason != null ? reason : "")
                .replaceAll("\\s{2,}", " ")
                .trim();
    }

    static String formatDurationToken(long durationMinutes) {
        if (durationMinutes <= 0) {
            return "";
        }
        if (durationMinutes % 1440L == 0) {
            return (durationMinutes / 1440L) + "d";
        }
        if (durationMinutes % 60L == 0) {
            return (durationMinutes / 60L) + "h";
        }
        return durationMinutes + "m";
    }

    static String sanitizeTarget(String raw) {
        if (raw == null || raw.isBlank()) {
            throw new IllegalArgumentException("目标玩家不能为空");
        }
        String trimmed = raw.trim();
        if (!SAFE_TARGET_PATTERN.matcher(trimmed).matches()) {
            throw new IllegalArgumentException("非法的目标玩家标识（禁止包含空格或特殊控制字符）: " + trimmed);
        }
        return trimmed;
    }

    static String sanitizeReason(String raw, String fallback) {
        if (raw == null) {
            return fallback;
        }
        String cleaned = CONTROL_CHARS.matcher(raw).replaceAll(" ").replaceAll("\\s{2,}", " ").trim();
        if (cleaned.isEmpty()) {
            return fallback;
        }
        if (cleaned.length() > 200) {
            cleaned = cleaned.substring(0, 200).trim();
        }
        // Prevent accidental CLI flag injection (e.g. LiteBans `-s`, `-g`, `-p` flags)
        if (cleaned.startsWith("-")) {
            cleaned = "原因: " + cleaned;
        }
        return cleaned;
    }

    private static String resolveCommandTarget(OfflinePlayer target, String targetName) {
        if (targetName != null && SAFE_TARGET_PATTERN.matcher(targetName.trim()).matches()) {
            return targetName.trim();
        }
        if (target != null && target.getUniqueId() != null) {
            return target.getUniqueId().toString();
        }
        throw new IllegalArgumentException("无法解析安全的玩家目标标识");
    }

    private void awaitExternalDbSettle(Provider provider) {
        if (!useBukkitRuntime || !provider.isExternalAsyncDb()) {
            return;
        }
        try {
            Thread.sleep(EXTERNAL_DB_SETTLE_MS);
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
        }
    }

    private void logWarn(String message) {
        if (plugin != null) {
            plugin.getLogger().warning(message);
        }
    }

    private static String invokeString(Object target, String methodName) {
        try {
            Object val = target.getClass().getMethod(methodName).invoke(target);
            return val != null ? val.toString() : "";
        } catch (Throwable ignored) {
            return "";
        }
    }

    private static long invokeLong(Object target, String methodName) {
        try {
            Object val = target.getClass().getMethod(methodName).invoke(target);
            return val instanceof Number n ? n.longValue() : 0L;
        } catch (Throwable ignored) {
            return 0L;
        }
    }

    private static Instant invokeInstant(Object target, String methodName) {
        try {
            Object val = target.getClass().getMethod(methodName).invoke(target);
            return val instanceof Instant inst ? inst : null;
        } catch (Throwable ignored) {
            return null;
        }
    }

    private static String formatUndashedUuid(String raw) {
        if (raw == null || raw.isBlank()) {
            return "";
        }
        String clean = raw.trim();
        if (clean.length() == 32 && !clean.contains("-")) {
            return clean.substring(0, 8) + "-" + clean.substring(8, 12) + "-"
                    + clean.substring(12, 16) + "-" + clean.substring(16, 20) + "-" + clean.substring(20);
        }
        return clean;
    }

    private static String safe(String s) {
        return s == null ? "" : s;
    }

    private static String nonBlank(String s, String fallback) {
        return (s != null && !s.isBlank()) ? s.trim() : fallback;
    }
}
