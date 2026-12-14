#pragma once

#include <cstdint>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "nlohmann/json.hpp"

#include "config/BridgeConfig.h"

class Player;

namespace hailan {

struct PlayerIdentity {
    std::string uuid;
    std::string xuid;
    std::string name;
    bool        online{false};
};

class EconomyService {
public:
    explicit EconomyService(BridgeConfig const& config);

    void refreshHook();

    bool        isAvailable() const;
    std::string getProviderName() const;
    std::string getCurrencySingular() const { return mCurrencySingular; }
    std::string getCurrencyPlural() const { return mCurrencyPlural; }

    nlohmann::json        getStatus() const;
    std::string           formatBalance(double amount) const;
    std::optional<double> getBalanceOnMainThread(Player* onlinePlayer, PlayerIdentity const& id) const;

    nlohmann::json getPlayerBalance(PlayerIdentity const& target) const;
    nlohmann::json modifyBalance(
        PlayerIdentity const& target,
        std::string const&    operation,
        double                amount,
        bool                  auditLog
    );
    nlohmann::json getTopBalances(int limit, int scanLimit);

private:
    enum class Backend {
        None,
        LLMoney,
        Scoreboard,
    };

    struct LLMoneyApi {
        using GetFn    = long long (*)(std::string);
        using SetFn    = bool (*)(std::string, long long);
        using AddFn    = bool (*)(std::string, long long);
        using ReduceFn = bool (*)(std::string, long long);

        GetFn    get{nullptr};
        SetFn    set{nullptr};
        AddFn    add{nullptr};
        ReduceFn reduce{nullptr};

        bool valid() const noexcept { return get && set && add && reduce; }
    };

    struct TopCache {
        int64_t        cachedAtMs{0};
        int            limit{0};
        int            scanLimit{0};
        nlohmann::json entries;
    };

    static constexpr int64_t kTopCacheTtlMs = 10'000;

    bool tryBindLLMoney();
    bool hasScoreboardObjectiveOnMainThread() const;
    void invalidateTopCache();

    std::string mConfiguredProvider;
    std::string mScoreboardName;
    std::string mCurrencySingular;
    std::string mCurrencyPlural;

    mutable std::mutex mBackendMutex;
    Backend            mActiveBackend{Backend::None};
    LLMoneyApi         mLLMoney;

    mutable std::mutex      mCacheMutex;
    std::optional<TopCache> mTopCache;
};

} // namespace hailan
