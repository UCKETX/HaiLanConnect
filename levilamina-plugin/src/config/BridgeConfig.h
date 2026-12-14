#pragma once

#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <unordered_set>
#include <vector>

#include "nlohmann/json.hpp"

namespace hailan {

enum class Role {
    Viewer,
    Moderator,
    Admin,
};

struct RoleHelper {
    static std::string     wireName(Role role);
    static Role            fromString(std::string_view raw);
    static bool            canReadConsole(Role role);
    static bool            canExecuteConsole(Role role);
    static bool            canModeratePlayers(Role role);
    static bool            canManageOp(Role role);
    static bool            canModifyEconomy(Role role);
    static bool            canModifyLuckPerms(Role role);
    static nlohmann::json  toPermissionsJson(Role role);
};

struct TokenEntry {
    std::string id;
    std::string secret;
    Role        role{Role::Viewer};

    nlohmann::json toPublicAuthJson() const;
};

struct BridgeConfig {
    std::string                     bindHost{"0.0.0.0"};
    int                             port{25580};
    std::string                     displayName{"我的世界 LeviLamina 服务器"};

    bool                            tlsEnabled{true};
    std::string                     tlsMode{"auto"};
    std::string                     tlsCertPath{"certs/fullchain.pem"};
    std::string                     tlsKeyPath{"certs/privkey.pem"};
    std::string                     tlsAutoCertPath{"certs/hailan-cert.pem"};
    std::string                     tlsAutoKeyPath{"certs/hailan-key.pem"};

    std::string                     primaryToken;
    std::vector<TokenEntry>         tokens;
    std::unordered_set<std::string> ipWhitelist;
    bool                            auditLog{true};

    int                             pushIntervalSeconds{2};
    int                             consoleHistorySize{300};

    std::string                     economyProvider{"auto"}; // auto / llmoney / scoreboard / none
    std::string                     economyScoreboard{"money"};
    std::string                     economyCurrencySingular{"金币"};
    std::string                     economyCurrencyPlural{"金币"};
    int                             economyTopScanLimit{300};

    static BridgeConfig load(
        std::filesystem::path const&              configFile,
        std::function<void(std::string const&)> const& warningSink = nullptr
    );

    static std::string generateSecureToken(size_t length = 32);

    std::optional<TokenEntry> authenticate(std::string_view providedToken) const;
    std::vector<std::string>  getAllSecretTokens() const;
    bool                      isLoopbackBind() const;
    bool                      isIpAllowed(std::string_view remoteIp) const;
};

} // namespace hailan
