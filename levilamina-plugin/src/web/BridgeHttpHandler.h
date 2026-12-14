#pragma once

#include <optional>
#include <string>
#include <unordered_map>

#include "config/BridgeConfig.h"
#include "web/ApiResponse.h"

namespace hailan {

class SystemMetricsService;
class ConsoleService;
class PlayerService;
class EconomyService;

class BridgeHttpHandler {
public:
    BridgeHttpHandler(
        std::string           pluginVersion,
        BridgeConfig          config,
        SystemMetricsService& metricsService,
        ConsoleService&       consoleService,
        PlayerService&        playerService,
        EconomyService&       economyService
    );

    ApiResponse handle(
        std::string const&                                  method,
        std::string const&                                  path,
        std::unordered_map<std::string, std::string> const& query,
        std::string const&                                  bodyText,
        std::optional<TokenEntry> const&                    auth
    );

private:
    std::string           mPluginVersion;
    BridgeConfig          mConfig;
    SystemMetricsService& mMetricsService;
    ConsoleService&       mConsoleService;
    PlayerService&        mPlayerService;
    EconomyService&       mEconomyService;
};

} // namespace hailan
