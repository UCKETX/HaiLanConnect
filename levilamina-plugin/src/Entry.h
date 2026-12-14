#pragma once

#include <atomic>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include "ll/api/event/ListenerBase.h"
#include "ll/api/mod/NativeMod.h"

#include "config/BridgeConfig.h"
#include "service/BanManager.h"
#include "service/ConsoleService.h"
#include "service/EconomyService.h"
#include "service/PlayerService.h"
#include "service/SystemMetricsService.h"
#include "service/WhitelistManager.h"
#include "web/BridgeHttpHandler.h"
#include "web/EmbeddedBridgeServer.h"
#include "web/TlsContextFactory.h"

namespace hailan {

class Entry {
public:
    static Entry& getInstance();

    Entry() : mSelf(*ll::mod::NativeMod::current()) {}

    [[nodiscard]] ll::mod::NativeMod& getSelf() const { return mSelf; }

    bool load();
    bool enable();
    bool disable();

    bool reloadBridge();

    std::string buildStatusReport() const;

private:
    bool startBridge();
    void stopBridge();
    void registerCommands();
    void broadcastPlayerDelta(std::string const& eventType, std::string const& playerName, int onlineCount);

    ll::mod::NativeMod& mSelf;

    mutable std::mutex                    mBridgeMutex;
    BridgeConfig                          mConfig;
    std::optional<TlsBundle>              mTlsBundle;
    std::unique_ptr<BanManager>           mBanManager;
    std::unique_ptr<WhitelistManager>     mWhitelistManager;
    std::unique_ptr<EconomyService>       mEconomyService;
    std::unique_ptr<SystemMetricsService> mMetricsService;
    std::unique_ptr<ConsoleService>       mConsoleService;
    std::unique_ptr<PlayerService>        mPlayerService;
    std::unique_ptr<BridgeHttpHandler>    mHttpHandler;
    std::unique_ptr<EmbeddedBridgeServer> mWebServer;

    std::atomic<bool>       mMetricsThreadStop{false};
    std::mutex              mMetricsCvMutex;
    std::condition_variable mMetricsCv;
    std::thread             mMetricsThread;

    std::atomic<int>       mTickSampleCounter{0};
    std::atomic<int>       mPushIntervalTicks{40};
    bool                   mCommandsRegistered{false};
    ll::event::ListenerPtr mServerStartedListener;
    ll::event::ListenerPtr mServerStoppingListener;
    ll::event::ListenerPtr mTickListener;
    ll::event::ListenerPtr mConnectListener;
    ll::event::ListenerPtr mJoinListener;
    ll::event::ListenerPtr mDisconnectListener;
};

} // namespace hailan
