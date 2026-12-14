#pragma once

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "nlohmann/json.hpp"

#include "config/BridgeConfig.h"
#include "web/BridgeHttpHandler.h"
#include "web/TlsContextFactory.h"

namespace hailan {

class SystemMetricsService;
class ConsoleService;
class EconomyService;

class EmbeddedBridgeServer {
public:
    class IWsSession;

    EmbeddedBridgeServer(
        std::string               pluginVersion,
        BridgeConfig              config,
        std::optional<TlsBundle>  tlsBundle,
        BridgeHttpHandler&        httpHandler,
        SystemMetricsService&     metricsService,
        ConsoleService&           consoleService,
        EconomyService&           economyService
    );
    ~EmbeddedBridgeServer();

    void start();
    void stop();

    int  getConnectedClientCount() const;
    bool isTlsActive() const noexcept { return mTlsBundle.has_value(); }

    void broadcastEvent(std::string const& type, nlohmann::json const& data);

    // 供内部 HTTP/WS 会话调用的辅助方法
    bool isRateLimited(std::string const& remoteIp);
    void recordAuthFailure(std::string const& remoteIp);
    void clearAuthFailure(std::string const& remoteIp);

    void registerWsSession(std::shared_ptr<IWsSession> const& session);
    void unregisterWsSession(std::shared_ptr<IWsSession> const& session);
    void handleIncomingWsText(std::shared_ptr<IWsSession> const& session, std::string payload);
    void sendHelloAsync(std::shared_ptr<IWsSession> const& session);

    BridgeConfig const&      config() const noexcept { return mConfig; }
    BridgeHttpHandler&       httpHandler() noexcept { return mHttpHandler; }
    std::string const&       pluginVersion() const noexcept { return mPluginVersion; }
    static std::string       encodeWsEnvelope(std::string const& type, nlohmann::json const& data);

private:
    struct Impl;
    struct AuthFailureTracker {
        int64_t windowStartMs{0};
        int     failures{0};
        int64_t blockedUntilMs{0};
    };

    static constexpr int     kMaxAuthFailures           = 10;
    static constexpr int64_t kAuthWindowMs              = 60'000;
    static constexpr int64_t kAuthBlockMs               = 60'000;
    static constexpr size_t  kAuthTrackerPruneThreshold = 2048;
    static constexpr size_t  kAuthTrackerHardCap        = 4096;
    static constexpr int64_t kAuthPruneIntervalMs       = 5'000;

    std::string              mPluginVersion;
    BridgeConfig             mConfig;
    std::optional<TlsBundle> mTlsBundle;
    BridgeHttpHandler&       mHttpHandler;
    SystemMetricsService&    mMetricsService;
    ConsoleService&          mConsoleService;
    EconomyService&          mEconomyService;

    mutable std::mutex                                    mWsMutex;
    std::unordered_set<std::shared_ptr<IWsSession>>       mWsSessions;

    std::mutex                                            mAuthMutex;
    std::unordered_map<std::string, AuthFailureTracker>   mAuthFailures;
    int64_t                                               mLastAuthPruneMs{0};

    std::atomic<bool>     mRunning{false};
    std::unique_ptr<Impl> mImpl;
};

} // namespace hailan
