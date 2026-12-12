package com.hailan.connect;

import com.hailan.connect.config.BridgeConfig;
import com.hailan.connect.service.BanService;
import com.hailan.connect.service.ConsoleService;
import com.hailan.connect.service.EconomyService;
import com.hailan.connect.service.LuckPermsService;
import com.hailan.connect.service.PlayerService;
import com.hailan.connect.service.SystemMetricsService;
import com.hailan.connect.web.BridgeHttpHandler;
import com.hailan.connect.web.EmbeddedBridgeServer;
import com.hailan.connect.web.TlsContextFactory;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.NamedTextColor;
import org.bukkit.Bukkit;
import org.bukkit.command.Command;
import org.bukkit.command.CommandSender;
import org.bukkit.command.PluginCommand;
import org.bukkit.event.EventHandler;
import org.bukkit.event.EventPriority;
import org.bukkit.event.Listener;
import org.bukkit.event.player.PlayerJoinEvent;
import org.bukkit.event.player.PlayerQuitEvent;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitTask;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public final class HaiLanConnectPlugin extends JavaPlugin implements Listener {

    private BridgeConfig bridgeConfig;
    private TlsContextFactory.TlsBundle tlsBundle;
    private SystemMetricsService metricsService;
    private ConsoleService consoleService;
    private EconomyService economyService;
    private LuckPermsService luckPermsService;
    private BanService banService;
    private PlayerService playerService;
    private EmbeddedBridgeServer webServer;

    private BukkitTask mainThreadSamplerTask;
    private BukkitTask metricsPushTask;

    @Override
    public void onEnable() {
        getServer().getPluginManager().registerEvents(this, this);
        PluginCommand cmd = getCommand("hailan");
        if (cmd != null) {
            cmd.setExecutor(this);
            cmd.setTabCompleter(this);
        }

        startBridge();
    }

    @Override
    public void onDisable() {
        stopBridge();
    }

    private void startBridge() {
        this.bridgeConfig = BridgeConfig.load(this);
        this.metricsService = new SystemMetricsService(
                getDataFolder().toPath().resolve("heatmap-cache.json")
        );
        this.economyService = new EconomyService(this);
        this.luckPermsService = new LuckPermsService(this);
        this.banService = new BanService(this, bridgeConfig);
        this.playerService = new PlayerService(this, economyService, luckPermsService, banService);
        this.consoleService = new ConsoleService(
                this,
                bridgeConfig.getConsoleHistorySize(),
                bridgeConfig.getAllSecretTokens()
        );

        this.tlsBundle = null;
        if (bridgeConfig.isTlsEnabled()) {
            try {
                this.tlsBundle = TlsContextFactory.loadOrCreate(
                        getDataFolder().toPath(),
                        bridgeConfig,
                        getLogger()
                );
            } catch (Exception e) {
                getLogger().severe("初始化内置 TLS 失败，桥接服务已中止启动（请检查 tls 配置或证书路径）: " + e.getMessage());
                return;
            }
        } else if (!bridgeConfig.isLoopbackBind()) {
            getLogger().warning("安全警告：当前在 " + bridgeConfig.getBindHost() + ":" + bridgeConfig.getPort()
                    + " 上以明文 HTTP/WS 监听！公网直连存在窃听风险，强烈建议在 config.yml 中开启 tls.enabled: true，"
                    + "或将 bind-host 设为 127.0.0.1 并前置 Nginx/Caddy TLS 反代。");
        }

        BridgeHttpHandler httpHandler = new BridgeHttpHandler(
                getPluginMeta().getVersion(),
                bridgeConfig,
                metricsService,
                consoleService,
                playerService,
                economyService,
                luckPermsService,
                banService
        );

        this.webServer = new EmbeddedBridgeServer(
                getPluginMeta().getVersion(),
                bridgeConfig,
                tlsBundle,
                httpHandler,
                metricsService,
                consoleService,
                economyService,
                luckPermsService,
                banService
        );

        this.consoleService.setLiveListener(entry -> {
            if (webServer != null) {
                webServer.broadcastEvent("console_log", entry.toMap());
            }
        });
        this.consoleService.start();

        try {
            this.webServer.start();
            String proto = tlsBundle != null ? "HTTPS/WSS (TLS " + tlsBundle.mode() + ")" : "HTTP/WS (明文)";
            getLogger().info("HaiLanConnect " + proto + " 服务已启动于 "
                    + bridgeConfig.getBindHost() + ":" + bridgeConfig.getPort()
                    + "（已加载 " + bridgeConfig.getTokens().size() + " 个认证密钥）");
            if (tlsBundle != null) {
                // Public certificate SHA-256 fingerprint for TOFU verification (NOT a secret)
                getLogger().info("TLS 证书 SHA-256 指纹（首次连接 App 时核对）: " + tlsBundle.sha256Fingerprint());
            }
        } catch (Exception e) {
            getLogger().severe("无法启动 HaiLanConnect 服务（端口 " + bridgeConfig.getPort() + "）: " + e.getMessage());
            return;
        }

        // Initial main-thread sample & periodic sampling every 2 seconds
        metricsService.sampleMainThread();
        long intervalTicks = Math.max(20L, bridgeConfig.getPushIntervalSeconds() * 20L);
        this.mainThreadSamplerTask = Bukkit.getScheduler().runTaskTimer(
                this,
                metricsService::sampleMainThread,
                20L,
                intervalTicks
        );

        // Async periodic sampler & push to connected WebSocket clients
        this.metricsPushTask = Bukkit.getScheduler().runTaskTimerAsynchronously(
                this,
                () -> {
                    metricsService.sampleAsyncSystemMetrics();
                    if (webServer != null && webServer.getConnectedClientCount() > 0) {
                        Map<String, Object> overview = metricsService.buildOverview(
                                bridgeConfig, economyService, luckPermsService, banService
                        );
                        webServer.broadcastEvent("metrics", overview);
                    }
                },
                30L,
                intervalTicks
        );

        // Refresh Vault, LuckPerms & Ban plugin hooks 1 tick after full server startup in case softdepends register late
        Bukkit.getScheduler().runTaskLater(this, () -> {
            economyService.refreshHook();
            luckPermsService.refreshHook();
            banService.refreshHook();
            getLogger().info("联动状态 -> Vault 经济: "
                    + (economyService.isAvailable() ? economyService.getProviderName() : "未检测到")
                    + " | LuckPerms: "
                    + (luckPermsService.isAvailable() ? "已连接" : "未检测到")
                    + " | 封禁后端: "
                    + banService.getProviderName());
        }, 1L);
    }

    private void stopBridge() {
        if (mainThreadSamplerTask != null) {
            mainThreadSamplerTask.cancel();
            mainThreadSamplerTask = null;
        }
        if (metricsPushTask != null) {
            metricsPushTask.cancel();
            metricsPushTask = null;
        }
        if (metricsService != null) {
            metricsService.saveHeatmapCache();
            metricsService = null;
        }
        if (consoleService != null) {
            consoleService.stop();
            consoleService = null;
        }
        if (webServer != null) {
            webServer.stop();
            webServer = null;
        }
        this.tlsBundle = null;
    }

    @EventHandler(priority = EventPriority.MONITOR)
    public void onPlayerJoin(PlayerJoinEvent event) {
        broadcastPlayerDelta("join", event.getPlayer().getName(), Bukkit.getOnlinePlayers().size());
    }

    @EventHandler(priority = EventPriority.MONITOR)
    public void onPlayerQuit(PlayerQuitEvent event) {
        int remaining = Math.max(0, Bukkit.getOnlinePlayers().size() - 1);
        broadcastPlayerDelta("quit", event.getPlayer().getName(), remaining);
    }

    private void broadcastPlayerDelta(String eventType, String playerName, int onlineCount) {
        EmbeddedBridgeServer server = this.webServer;
        if (server == null || server.getConnectedClientCount() == 0) {
            return;
        }
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("event", eventType);
        payload.put("player", playerName);
        payload.put("onlineCount", onlineCount);
        payload.put("timestampMs", System.currentTimeMillis());
        server.broadcastEvent("players_changed", payload);
    }

    @Override
    public boolean onCommand(CommandSender sender, Command command, String label, String[] args) {
        if (!sender.hasPermission("hailanconnect.admin")) {
            sender.sendMessage(Component.text("你没有权限执行此指令。", NamedTextColor.RED));
            return true;
        }

        String sub = args.length > 0 ? args[0].toLowerCase(Locale.ROOT) : "status";
        switch (sub) {
            case "status" -> {
                sender.sendMessage(Component.text("==== HaiLanConnect 状态 ====", NamedTextColor.AQUA));
                sender.sendMessage(Component.text("监听地址: " + bridgeConfig.getBindHost() + ":" + bridgeConfig.getPort(), NamedTextColor.GRAY));
                sender.sendMessage(Component.text(
                        "传输加密: " + (tlsBundle != null ? "TLS 已启用 (" + tlsBundle.mode() + ")" : "未启用 (明文 HTTP/WS)"),
                        tlsBundle != null ? NamedTextColor.GREEN : NamedTextColor.YELLOW
                ));
                if (tlsBundle != null) {
                    sender.sendMessage(Component.text("证书 SHA-256: " + tlsBundle.sha256Fingerprint(), NamedTextColor.GRAY));
                }
                sender.sendMessage(Component.text("已配置密钥数: " + bridgeConfig.getTokens().size() + "（含多角色吊销支持）", NamedTextColor.GRAY));
                sender.sendMessage(Component.text("已连接 App 数: " + (webServer != null ? webServer.getConnectedClientCount() : 0), NamedTextColor.GRAY));
                sender.sendMessage(Component.text("Vault 经济: " + (economyService.isAvailable() ? economyService.getProviderName() : "未连接"), NamedTextColor.GRAY));
                sender.sendMessage(Component.text("LuckPerms: " + (luckPermsService.isAvailable() ? "已连接" : "未连接"), NamedTextColor.GRAY));
                sender.sendMessage(Component.text("封禁后端: " + (banService != null ? banService.getProviderName() : "Vanilla"), NamedTextColor.GRAY));
            }
            case "reload" -> {
                stopBridge();
                startBridge();
                sender.sendMessage(Component.text("[HaiLanConnect] 配置、密钥列表与桥接服务已重新加载（已吊销密钥的会话已断开）。", NamedTextColor.GREEN));
            }
            case "token", "uri" -> {
                sender.sendMessage(Component.text(
                        "[HaiLanConnect] 出于安全策略，认证密钥绝不会输出到控制台或聊天栏，请直接打开服务端 plugins/HaiLanConnect/config.yml 查看或修改 security.token / security.tokens。",
                        NamedTextColor.RED
                ));
            }
            default -> sender.sendMessage(Component.text("用法: /hailan <status|reload>", NamedTextColor.YELLOW));
        }
        return true;
    }

    @Override
    public List<String> onTabComplete(CommandSender sender, Command command, String alias, String[] args) {
        if (args.length == 1) {
            String prefix = args[0].toLowerCase(Locale.ROOT);
            return List.of("status", "reload").stream()
                    .filter(s -> s.startsWith(prefix))
                    .toList();
        }
        return List.of();
    }
}
