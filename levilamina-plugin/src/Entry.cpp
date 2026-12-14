#include "Entry.h"

#include <chrono>
#include <sstream>

#include "ll/api/command/CommandHandle.h"
#include "ll/api/command/CommandRegistrar.h"
#include "ll/api/event/EventBus.h"
#include "ll/api/event/player/PlayerConnectEvent.h"
#include "ll/api/event/player/PlayerDisconnectEvent.h"
#include "ll/api/event/player/PlayerJoinEvent.h"
#include "ll/api/event/server/ServerStartedEvent.h"
#include "ll/api/event/server/ServerStoppingEvent.h"
#include "ll/api/event/world/ServerLevelTickEvent.h"
#include "ll/api/mod/RegisterHelper.h"
#include "ll/api/service/Bedrock.h"
#include "mc/server/ServerPlayer.h"
#include "mc/server/commands/CommandOrigin.h"
#include "mc/server/commands/CommandOutput.h"
#include "mc/server/commands/CommandPermissionLevel.h"
#include "mc/world/actor/player/Player.h"
#include "mc/world/level/Level.h"

#include "Common.h"

#ifndef HAILAN_PLUGIN_VERSION
#define HAILAN_PLUGIN_VERSION "1.0.0"
#endif

namespace hailan {

namespace {

int countOnlinePlayers() {
    auto level = ll::service::getLevel();
    if (!level) return 0;
    int count = 0;
    level->forEachPlayer([&](Player&) -> bool {
        ++count;
        return true;
    });
    return count;
}

} // namespace

Entry& Entry::getInstance() {
    static Entry instance;
    return instance;
}

bool Entry::load() {
    getSelf().getLogger().info("HaiLanConnect v{} 正在加载", HAILAN_PLUGIN_VERSION);
    return true;
}

bool Entry::enable() {
    serverStoppingFlag().store(false, std::memory_order_release);
    SystemMetricsService::installTickHook();

    if (!startBridge()) {
        getSelf().getLogger().error("桥接服务启动失败，请检查配置文件后执行 /hailan reload");
    }

    auto& bus = ll::event::EventBus::getInstance();

    mServerStartedListener = bus.emplaceListener<ll::event::ServerStartedEvent>([this](ll::event::ServerStartedEvent&) {
        registerCommands();
        std::lock_guard lock(mBridgeMutex);
        if (mEconomyService) {
            mEconomyService->refreshHook();
            getSelf().getLogger().info(
                "经济后端状态: {}",
                mEconomyService->isAvailable() ? mEconomyService->getProviderName() : "未启用"
            );
        }
        if (mMetricsService) {
            mMetricsService->sampleMainThread();
        }
    });

    mServerStoppingListener =
        bus.emplaceListener<ll::event::ServerStoppingEvent>([this](ll::event::ServerStoppingEvent&) {
            serverStoppingFlag().store(true, std::memory_order_release);
            stopBridge();
        });

    mTickListener = bus.emplaceListener<ll::event::ServerLevelTickEvent>([this](ll::event::ServerLevelTickEvent&) {
        int intervalTicks = mPushIntervalTicks.load(std::memory_order_relaxed);
        if (mTickSampleCounter.fetch_add(1, std::memory_order_relaxed) % intervalTicks == 0) {
            std::lock_guard lock(mBridgeMutex);
            if (mMetricsService) {
                mMetricsService->sampleMainThread();
            }
        }
    });

    mConnectListener = bus.emplaceListener<ll::event::PlayerConnectEvent>(
        [this](ll::event::PlayerConnectEvent& ev) {
            Player&                 pl = ev.self();
            std::string const       uuid = pl.getUuid().asString();
            std::string const       xuid = pl.getXuid();
            std::string const       name = pl.getRealName();
            std::optional<BanEntry> activeBan;
            bool                    whitelistDenied = false;
            {
                std::lock_guard lock(mBridgeMutex);
                if (mBanManager) {
                    activeBan = mBanManager->findActiveBan(uuid, xuid, name);
                }
                if (!activeBan.has_value() && mWhitelistManager
                    && !mWhitelistManager->isAllowed(uuid, xuid, name, pl.isOperator())) {
                    whitelistDenied = true;
                }
            }
            if (activeBan.has_value()) {
                std::string msg = "你已被封禁: " + (activeBan->reason.empty() ? "违反服务器规则" : activeBan->reason);
                pl.disconnect(msg);
                ev.cancel();
            } else if (whitelistDenied) {
                pl.disconnect("服务器已开启白名单，你不在白名单中");
                ev.cancel();
            }
        },
        ll::event::EventPriority::Highest
    );

    mJoinListener = bus.emplaceListener<ll::event::PlayerJoinEvent>(
        [this](ll::event::PlayerJoinEvent& ev) {
            Player&                 pl   = ev.self();
            std::string const       uuid = pl.getUuid().asString();
            std::string const       xuid = pl.getXuid();
            std::string const       name = pl.getRealName();
            std::optional<BanEntry> activeBan;
            bool                    whitelistDenied = false;
            {
                std::lock_guard lock(mBridgeMutex);
                if (mBanManager) {
                    activeBan = mBanManager->findActiveBan(uuid, xuid, name);
                }
                if (!activeBan.has_value() && mWhitelistManager
                    && !mWhitelistManager->isAllowed(uuid, xuid, name, pl.isOperator())) {
                    whitelistDenied = true;
                }
            }
            if (activeBan.has_value()) {
                std::string msg = "你已被封禁: " + (activeBan->reason.empty() ? "违反服务器规则" : activeBan->reason);
                pl.disconnect(msg);
                ev.cancel();
                return;
            }
            if (whitelistDenied) {
                pl.disconnect("服务器已开启白名单，你不在白名单中");
                ev.cancel();
                return;
            }
            broadcastPlayerDelta("join", name, countOnlinePlayers());
        },
        ll::event::EventPriority::Lowest
    );

    mDisconnectListener = bus.emplaceListener<ll::event::PlayerDisconnectEvent>(
        [this](ll::event::PlayerDisconnectEvent& ev) {
            int remaining = std::max(0, countOnlinePlayers() - 1);
            broadcastPlayerDelta("quit", ev.self().getRealName(), remaining);
        },
        ll::event::EventPriority::Lowest
    );

    // 若插件在开服完成后被动态启用，直接注册命令并刷新状态
    if (ll::service::getCommandRegistry()) {
        registerCommands();
    }
    if (ll::service::getLevel()) {
        std::lock_guard lock(mBridgeMutex);
        if (mMetricsService) {
            mMetricsService->sampleMainThread();
        }
    }

    return true;
}

bool Entry::disable() {
    serverStoppingFlag().store(true, std::memory_order_release);

    auto& bus = ll::event::EventBus::getInstance();
    if (mServerStartedListener) {
        bus.removeListener(mServerStartedListener);
        mServerStartedListener.reset();
    }
    if (mServerStoppingListener) {
        bus.removeListener(mServerStoppingListener);
        mServerStoppingListener.reset();
    }
    if (mTickListener) {
        bus.removeListener(mTickListener);
        mTickListener.reset();
    }
    if (mConnectListener) {
        bus.removeListener(mConnectListener);
        mConnectListener.reset();
    }
    if (mJoinListener) {
        bus.removeListener(mJoinListener);
        mJoinListener.reset();
    }
    if (mDisconnectListener) {
        bus.removeListener(mDisconnectListener);
        mDisconnectListener.reset();
    }

    stopBridge();
    SystemMetricsService::uninstallTickHook();
    return true;
}

bool Entry::reloadBridge() {
    stopBridge();
    return startBridge();
}

bool Entry::startBridge() {
    auto& logger = getSelf().getLogger();

    BridgeConfig loadedCfg;
    try {
        auto configPath = getSelf().getConfigDir() / "config.jsonc";
        loadedCfg       = BridgeConfig::load(configPath, [&logger](std::string const& msg) { logger.warn(msg); });
    } catch (std::exception const& e) {
        logger.error("加载配置失败: {}", e.what());
        return false;
    }

    auto dataDir = getSelf().getDataDir();
    std::error_code dirEc;
    std::filesystem::create_directories(dataDir, dirEc);

    std::optional<TlsBundle> tlsBundle;
    if (loadedCfg.tlsEnabled) {
        try {
            tlsBundle = TlsContextFactory::loadOrCreate(dataDir, loadedCfg);
        } catch (std::exception const& e) {
            logger.error("初始化内置 TLS 失败，桥接服务中止启动: {}", e.what());
            return false;
        }
    } else if (!loadedCfg.isLoopbackBind()) {
        logger.warn(
            "当前在 {}:{} 以明文 HTTP/WS 监听，公网直连建议开启 tls.enabled 或绑定 127.0.0.1 前置反代",
            loadedCfg.bindHost,
            loadedCfg.port
        );
    }

    auto banManager       = std::make_unique<BanManager>(dataDir / "bans.json");
    auto whitelistManager = std::make_unique<WhitelistManager>(dataDir / "whitelist-state.json");
    auto economyService   = std::make_unique<EconomyService>(loadedCfg);
    auto metricsService   = std::make_unique<SystemMetricsService>(dataDir / "heatmap-cache.json");
    auto consoleService   = std::make_unique<ConsoleService>(
        loadedCfg.consoleHistorySize,
        loadedCfg.getAllSecretTokens()
    );
    auto playerService = std::make_unique<PlayerService>(*economyService, *banManager, *whitelistManager);
    auto httpHandler   = std::make_unique<BridgeHttpHandler>(
        HAILAN_PLUGIN_VERSION,
        loadedCfg,
        *metricsService,
        *consoleService,
        *playerService,
        *economyService
    );
    auto webServer = std::make_unique<EmbeddedBridgeServer>(
        HAILAN_PLUGIN_VERSION,
        loadedCfg,
        tlsBundle,
        *httpHandler,
        *metricsService,
        *consoleService,
        *economyService
    );

    auto* serverPtr = webServer.get();
    consoleService->setLiveListener([serverPtr](ConsoleEntry const& entry) {
        if (serverPtr) {
            serverPtr->broadcastEvent("console_log", entry.toJson());
        }
    });
    consoleService->start();

    try {
        webServer->start();
    } catch (std::exception const& e) {
        consoleService->stop();
        logger.error("无法启动服务（端口 {}）: {}", loadedCfg.port, e.what());
        return false;
    }

    if (ll::service::getLevel()) {
        metricsService->sampleMainThread();
    }

    {
        std::lock_guard lock(mBridgeMutex);
        mConfig         = std::move(loadedCfg);
        mPushIntervalTicks.store(std::max(20, mConfig.pushIntervalSeconds * 20), std::memory_order_relaxed);
        mTlsBundle        = std::move(tlsBundle);
        mBanManager       = std::move(banManager);
        mWhitelistManager = std::move(whitelistManager);
        mEconomyService   = std::move(economyService);
        mMetricsService = std::move(metricsService);
        mConsoleService = std::move(consoleService);
        mPlayerService  = std::move(playerService);
        mHttpHandler    = std::move(httpHandler);
        mWebServer      = std::move(webServer);
    }

    std::string proto = mTlsBundle.has_value() ? ("HTTPS/WSS (TLS " + mTlsBundle->mode + ")") : "HTTP/WS (明文)";
    logger.info(
        "{} 服务已启动于 {}:{}（已加载 {} 个认证密钥）",
        proto,
        mConfig.bindHost,
        mConfig.port,
        mConfig.tokens.size()
    );
    if (mTlsBundle.has_value()) {
        logger.info("TLS 证书 SHA-256 指纹（首次连接 App 时核对）: {}", mTlsBundle->sha256Fingerprint);
    }

    // 启动后台指标采样与 WebSocket 周期推送线程
    mMetricsThreadStop.store(false, std::memory_order_release);
    int intervalSec = std::max(1, mConfig.pushIntervalSeconds);
    mMetricsThread  = std::thread([this, intervalSec]() {
        std::unique_lock cvLock(mMetricsCvMutex);
        while (!mMetricsThreadStop.load(std::memory_order_acquire)) {
            if (mMetricsCv.wait_for(cvLock, std::chrono::seconds(intervalSec), [this]() {
                    return mMetricsThreadStop.load(std::memory_order_acquire);
                })) {
                break;
            }
            cvLock.unlock();
            try {
                std::lock_guard lock(mBridgeMutex);
                if (mMetricsService && mEconomyService) {
                    mMetricsService->sampleAsyncSystemMetrics();
                    if (mWebServer && mWebServer->getConnectedClientCount() > 0) {
                        auto overview = mMetricsService->buildOverview(mConfig, *mEconomyService);
                        mWebServer->broadcastEvent("metrics", overview);
                    }
                }
            } catch (...) {}
            cvLock.lock();
        }
    });

    return true;
}

void Entry::stopBridge() {
    mMetricsThreadStop.store(true, std::memory_order_release);
    mMetricsCv.notify_all();
    if (mMetricsThread.joinable()) {
        mMetricsThread.join();
    }

    std::unique_ptr<EmbeddedBridgeServer> oldServer;
    std::unique_ptr<ConsoleService>       oldConsole;
    std::unique_ptr<SystemMetricsService> oldMetrics;
    std::unique_ptr<BridgeHttpHandler>    oldHandler;
    std::unique_ptr<PlayerService>        oldPlayer;
    std::unique_ptr<EconomyService>       oldEconomy;
    std::unique_ptr<BanManager>           oldBan;
    std::unique_ptr<WhitelistManager>     oldWhitelist;

    {
        std::lock_guard lock(mBridgeMutex);
        oldConsole   = std::move(mConsoleService);
        oldServer    = std::move(mWebServer);
        oldHandler   = std::move(mHttpHandler);
        oldPlayer    = std::move(mPlayerService);
        oldMetrics   = std::move(mMetricsService);
        oldEconomy   = std::move(mEconomyService);
        oldBan       = std::move(mBanManager);
        oldWhitelist = std::move(mWhitelistManager);
        mTlsBundle.reset();
    }

    // 先停止日志订阅再关闭网络服务，避免停机瞬间回调访问失效指针
    if (oldConsole) oldConsole->stop();
    if (oldServer) oldServer->stop();
    if (oldMetrics) oldMetrics->saveHeatmapCache();
}

void Entry::broadcastPlayerDelta(std::string const& eventType, std::string const& playerName, int onlineCount) {
    std::lock_guard lock(mBridgeMutex);
    if (!mWebServer || mWebServer->getConnectedClientCount() == 0) return;
    mWebServer->broadcastEvent(
        "players_changed",
        {
            {"event",       eventType   },
            {"player",      playerName  },
            {"onlineCount", onlineCount },
            {"timestampMs", nowEpochMs()},
        }
    );
}

std::string Entry::buildStatusReport() const {
    std::lock_guard   lock(mBridgeMutex);
    std::ostringstream oss;
    oss << "==== HaiLanConnect 状态 ====\n"
        << "监听地址: " << mConfig.bindHost << ":" << mConfig.port << "\n"
        << "传输加密: "
        << (mTlsBundle.has_value() ? ("TLS 已启用 (" + mTlsBundle->mode + ")") : "未启用 (明文 HTTP/WS)") << "\n";
    if (mTlsBundle.has_value()) {
        oss << "证书 SHA-256: " << mTlsBundle->sha256Fingerprint << "\n";
    }
    oss << "已配置密钥数: " << mConfig.tokens.size() << "\n"
        << "已连接 App 数: " << (mWebServer ? mWebServer->getConnectedClientCount() : 0) << "\n"
        << "经济后端: "
        << ((mEconomyService && mEconomyService->isAvailable()) ? mEconomyService->getProviderName() : "未连接")
        << "\n"
        << "权限组 (LuckPerms): 未支持（使用原生 OP/DeOP）";
    return oss.str();
}

void Entry::registerCommands() {
    if (mCommandsRegistered) return;
    mCommandsRegistered = true;

    auto& cmd = ll::command::CommandRegistrar::getServerInstance()
                    .getOrCreateCommand(
                        "hailan",
                        "HaiLanConnect 远程桥接管理命令",
                        CommandPermissionLevel::GameDirectors
                    )
                    .alias("hlc")
                    .alias("hailanconnect")
                    .alias("lianjie");

    cmd.overload().execute([this](CommandOrigin const&, CommandOutput& output) {
        output.success(buildStatusReport());
    });

    cmd.overload().text("status").execute([this](CommandOrigin const&, CommandOutput& output) {
        output.success(buildStatusReport());
    });

    cmd.overload().text("reload").execute([this](CommandOrigin const&, CommandOutput& output) {
        if (reloadBridge()) {
            output.success("[HaiLanConnect] 配置、密钥列表与桥接服务已重新加载（已吊销密钥的会话已断开）。");
        } else {
            output.error("[HaiLanConnect] 重新加载失败，请查看服务端控制台错误日志。");
        }
    });

    auto refuseTokenOutput = [this](CommandOrigin const&, CommandOutput& output) {
        auto cfgPath = getSelf().getConfigDir() / "config.jsonc";
        output.error(
            "[HaiLanConnect] 出于安全策略，认证密钥不会输出到控制台或聊天栏，请直接打开 {} 查看或修改 security.token。",
            cfgPath.string()
        );
    };
    cmd.overload().text("token").execute(refuseTokenOutput);
    cmd.overload().text("uri").execute(refuseTokenOutput);
}

} // namespace hailan

LL_REGISTER_MOD(hailan::Entry, hailan::Entry::getInstance());
