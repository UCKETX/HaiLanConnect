#pragma once

#include <cstdint>
#include <optional>
#include <string>

#include "nlohmann/json.hpp"

#include "service/BanManager.h"
#include "service/EconomyService.h"
#include "service/WhitelistManager.h"

class Player;

namespace hailan {

class PlayerService {
public:
    PlayerService(EconomyService& economyService, BanManager& banManager, WhitelistManager& whitelistManager);

    nlohmann::json getPlayersOverview();
    PlayerIdentity resolvePlayer(std::string const& query);
    nlohmann::json lookupPlayer(std::string const& query);
    nlohmann::json executeAction(
        std::string const& targetQuery,
        std::string const& rawAction,
        std::string const& reason,
        std::string const& value,
        int64_t            durationMinutes,
        bool               auditLog
    );

    nlohmann::json getWhitelistOverview();
    nlohmann::json updateWhitelistSettings(
        std::optional<bool> enabled,
        std::optional<bool> enforced,
        bool                auditLog
    );
    nlohmann::json addWhitelistPlayer(std::string const& rawPlayer, bool auditLog);
    nlohmann::json removeWhitelistPlayer(std::string const& rawPlayer, bool auditLog);

private:
    nlohmann::json serializeOnlinePlayer(Player& player) const;
    nlohmann::json buildWhitelistPayloadOnMainThread() const;
    static bool    isOfflinePlayerOp(std::string_view xuid);
    static bool    runServerCommand(std::string const& cmd);

    EconomyService&   mEconomyService;
    BanManager&       mBanManager;
    WhitelistManager& mWhitelistManager;
};

} // namespace hailan
