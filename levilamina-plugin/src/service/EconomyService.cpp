#include "service/EconomyService.h"

#include <algorithm>
#include <cmath>
#include <iomanip>
#include <sstream>
#include <unordered_set>

#include <windows.h>

#include "ll/api/service/Bedrock.h"
#include "ll/api/service/PlayerInfo.h"
#include "mc/world/actor/player/Player.h"
#include "mc/world/level/Level.h"
#include "mc/world/scores/IdentityDefinition.h"
#include "mc/world/scores/Objective.h"
#include "mc/world/scores/PlayerScoreSetFunction.h"
#include "mc/world/scores/ScoreInfo.h"
#include "mc/world/scores/Scoreboard.h"
#include "mc/world/scores/ScoreboardId.h"
#include "mc/world/scores/ScoreboardOperationResult.h"

#include "Common.h"
#include "Entry.h"

namespace hailan {

namespace {

std::optional<int> readScoreboardValue(Scoreboard& sb, Objective& obj, Player* onlinePlayer, std::string const& name) {
    if (onlinePlayer) {
        ScoreboardId const& sid = sb.getScoreboardId(*onlinePlayer);
        if (sid.mRawID != ScoreboardId::INVALID().mRawID) {
            ScoreInfo info = obj.getPlayerScore(sid);
            if (info.mValid) return info.mValue;
        }
    }
    if (!name.empty()) {
        ScoreboardId const& fakeSid = sb.getScoreboardId(name);
        if (fakeSid.mRawID != ScoreboardId::INVALID().mRawID) {
            ScoreInfo info = obj.getPlayerScore(fakeSid);
            if (info.mValid) return info.mValue;
        }
    }
    return std::nullopt;
}

ScoreboardId resolveOrCreateScoreboardId(Scoreboard& sb, Player* onlinePlayer, std::string const& name) {
    if (onlinePlayer) {
        ScoreboardId const& sid = sb.getScoreboardId(*onlinePlayer);
        if (sid.mRawID != ScoreboardId::INVALID().mRawID) {
            return sid;
        }
        return sb.createScoreboardId(*onlinePlayer);
    }
    ScoreboardId const& sid = sb.getScoreboardId(name);
    if (sid.mRawID != ScoreboardId::INVALID().mRawID) {
        return sid;
    }
    return sb.createScoreboardId(name);
}

} // namespace

EconomyService::EconomyService(BridgeConfig const& config)
: mConfiguredProvider(config.economyProvider),
  mScoreboardName(config.economyScoreboard),
  mCurrencySingular(config.economyCurrencySingular),
  mCurrencyPlural(config.economyCurrencyPlural) {
    refreshHook();
}

bool EconomyService::tryBindLLMoney() {
    HMODULE mod = GetModuleHandleW(L"LegacyMoney.dll");
    if (!mod) mod = GetModuleHandleW(L"LLMoney.dll");
    if (!mod) return false;

    LLMoneyApi api;
    api.get    = reinterpret_cast<LLMoneyApi::GetFn>(GetProcAddress(mod, "LLMoney_Get"));
    api.set    = reinterpret_cast<LLMoneyApi::SetFn>(GetProcAddress(mod, "LLMoney_Set"));
    api.add    = reinterpret_cast<LLMoneyApi::AddFn>(GetProcAddress(mod, "LLMoney_Add"));
    api.reduce = reinterpret_cast<LLMoneyApi::ReduceFn>(GetProcAddress(mod, "LLMoney_Reduce"));
    if (!api.valid()) return false;

    mLLMoney = api;
    return true;
}

bool EconomyService::hasScoreboardObjectiveOnMainThread() const {
    if (mScoreboardName.empty()) return false;
    auto level = ll::service::getLevel();
    if (!level) return false;
    return level->getScoreboard().getObjective(mScoreboardName) != nullptr;
}

void EconomyService::refreshHook() {
    std::lock_guard lock(mBackendMutex);
    mActiveBackend = Backend::None;
    mLLMoney       = {};

    if (mConfiguredProvider == "none") {
        return;
    }

    if (mConfiguredProvider == "llmoney") {
        if (tryBindLLMoney()) {
            mActiveBackend = Backend::LLMoney;
        }
        return;
    }

    if (mConfiguredProvider == "scoreboard") {
        if (!mScoreboardName.empty()) {
            mActiveBackend = Backend::Scoreboard;
        }
        return;
    }

    // auto 模式：优先检测 LLMoney，否则回退到配置的计分板
    if (tryBindLLMoney()) {
        mActiveBackend = Backend::LLMoney;
    } else if (!mScoreboardName.empty()) {
        mActiveBackend = Backend::Scoreboard;
    }
}

bool EconomyService::isAvailable() const {
    std::lock_guard lock(mBackendMutex);
    if (mActiveBackend == Backend::LLMoney) {
        return mLLMoney.valid();
    }
    if (mActiveBackend == Backend::Scoreboard) {
        return !mScoreboardName.empty();
    }
    return false;
}

std::string EconomyService::getProviderName() const {
    std::lock_guard lock(mBackendMutex);
    if (mActiveBackend == Backend::LLMoney) {
        return "LegacyMoney (LLMoney)";
    }
    if (mActiveBackend == Backend::Scoreboard) {
        return "Scoreboard (" + mScoreboardName + ")";
    }
    return "";
}

nlohmann::json EconomyService::getStatus() const {
    bool avail = isAvailable();
    return {
        {"available",        avail                          },
        {"provider",         avail ? getProviderName() : "" },
        {"currencySingular", avail ? mCurrencySingular : "" },
        {"currencyPlural",   avail ? mCurrencyPlural : ""   },
    };
}

std::string EconomyService::formatBalance(double amount) const {
    std::ostringstream oss;
    if (std::abs(amount - std::round(amount)) < 1e-4) {
        oss << static_cast<long long>(std::llround(amount));
    } else {
        oss << std::fixed << std::setprecision(2) << amount;
    }
    if (!mCurrencyPlural.empty()) {
        oss << " " << mCurrencyPlural;
    }
    return oss.str();
}

std::optional<double> EconomyService::getBalanceOnMainThread(
    Player*               onlinePlayer,
    PlayerIdentity const& id
) const {
    Backend    backend;
    LLMoneyApi api;
    {
        std::lock_guard lock(mBackendMutex);
        backend = mActiveBackend;
        api     = mLLMoney;
    }

    if (backend == Backend::LLMoney && api.valid()) {
        if (id.xuid.empty()) return std::nullopt;
        try {
            return static_cast<double>(api.get(id.xuid));
        } catch (...) {
            return std::nullopt;
        }
    }

    if (backend == Backend::Scoreboard && !mScoreboardName.empty()) {
        auto level = ll::service::getLevel();
        if (!level) return std::nullopt;
        auto& sb  = level->getScoreboard();
        auto* obj = sb.getObjective(mScoreboardName);
        if (!obj) return std::nullopt;
        auto val = readScoreboardValue(sb, *obj, onlinePlayer, id.name);
        return static_cast<double>(val.value_or(0));
    }

    return std::nullopt;
}

nlohmann::json EconomyService::getPlayerBalance(PlayerIdentity const& target) const {
    if (!isAvailable()) {
        throw ServiceUnavailableError("未检测到可用的经济后端（请安装 LegacyMoney 或在配置中启用计分板经济）");
    }

    return callOnMainThread([this, target]() -> nlohmann::json {
        auto    level        = ll::service::getLevel();
        Player* onlinePlayer = nullptr;
        if (level) {
            if (!target.xuid.empty()) onlinePlayer = level->getPlayerByXuid(target.xuid);
            if (!onlinePlayer && !target.name.empty()) onlinePlayer = level->getPlayer(target.name);
        }
        auto   balOpt  = getBalanceOnMainThread(onlinePlayer, target);
        double balance = balOpt.value_or(0.0);

        return {
            {"uuid",      target.uuid                },
            {"name",      target.name                },
            {"online",    onlinePlayer != nullptr    },
            {"balance",   round2(balance)            },
            {"formatted", formatBalance(balance)     },
            {"provider",  getProviderName()          },
        };
    });
}

nlohmann::json EconomyService::modifyBalance(
    PlayerIdentity const& target,
    std::string const&    operation,
    double                amount,
    bool                  auditLog
) {
    if (!isAvailable()) {
        throw ServiceUnavailableError("未检测到可用的经济后端");
    }

    std::string op = toLowerCopy(trimCopy(operation));
    if (op.empty()) {
        throw BadRequestError("operation 不能为空（支持 add / remove / set）");
    }
    if (!std::isfinite(amount) || amount < 0.0) {
        throw BadRequestError("金额必须为非负有效数字");
    }

    long long intAmount = static_cast<long long>(std::llround(amount));

    auto res = callOnMainThread([this, target, op, intAmount, auditLog]() -> nlohmann::json {
        Backend    backend;
        LLMoneyApi api;
        {
            std::lock_guard lock(mBackendMutex);
            backend = mActiveBackend;
            api     = mLLMoney;
        }

        double oldBalance = 0.0;
        double newBalance = 0.0;

        if (backend == Backend::LLMoney && api.valid()) {
            if (target.xuid.empty()) {
                throw BadRequestError("该玩家缺少 XUID，无法操作 LegacyMoney 账户");
            }
            oldBalance = static_cast<double>(api.get(target.xuid));
            bool ok    = false;
            if (op == "add" || op == "give" || op == "deposit") {
                ok = api.add(target.xuid, intAmount);
            } else if (op == "remove" || op == "take" || op == "withdraw") {
                long long toReduce = std::min<long long>(intAmount, std::max<long long>(0, static_cast<long long>(oldBalance)));
                ok                 = api.reduce(target.xuid, toReduce);
            } else if (op == "set") {
                ok = api.set(target.xuid, intAmount);
            } else {
                throw BadRequestError("不支持的经济操作: " + op + "（支持 add / remove / set）");
            }
            if (!ok) {
                throw ServiceUnavailableError("LegacyMoney 余额更新失败");
            }
            newBalance = static_cast<double>(api.get(target.xuid));
        } else if (backend == Backend::Scoreboard) {
            auto level = ll::service::getLevel();
            if (!level) throw ServiceUnavailableError("服务器世界尚未加载");
            auto& sb  = level->getScoreboard();
            auto* obj = sb.getObjective(mScoreboardName);
            if (!obj) {
                throw ServiceUnavailableError("未找到名为 \"" + mScoreboardName + "\" 的计分板，请先在服内创建该计分项");
            }

            Player* onlinePlayer = nullptr;
            if (!target.xuid.empty()) onlinePlayer = level->getPlayerByXuid(target.xuid);
            if (!onlinePlayer && !target.name.empty()) onlinePlayer = level->getPlayer(target.name);

            oldBalance = static_cast<double>(readScoreboardValue(sb, *obj, onlinePlayer, target.name).value_or(0));

            ScoreboardId              sid = resolveOrCreateScoreboardId(sb, onlinePlayer, target.name);
            ScoreboardOperationResult opRes{ScoreboardOperationResult::Success};

            int newVal = static_cast<int>(oldBalance);
            if (op == "add" || op == "give" || op == "deposit") {
                newVal = sb.modifyPlayerScore(opRes, sid, *obj, static_cast<int>(intAmount), PlayerScoreSetFunction::Add);
            } else if (op == "remove" || op == "take" || op == "withdraw") {
                int toSub = static_cast<int>(std::min<long long>(intAmount, std::max<long long>(0, static_cast<long long>(oldBalance))));
                newVal    = sb.modifyPlayerScore(opRes, sid, *obj, toSub, PlayerScoreSetFunction::Subtract);
            } else if (op == "set") {
                newVal = sb.modifyPlayerScore(opRes, sid, *obj, static_cast<int>(intAmount), PlayerScoreSetFunction::Set);
            } else {
                throw BadRequestError("不支持的经济操作: " + op + "（支持 add / remove / set）");
            }

            if (opRes != ScoreboardOperationResult::Success) {
                throw ServiceUnavailableError("计分板余额更新失败");
            }
            newBalance = static_cast<double>(newVal);
        } else {
            throw ServiceUnavailableError("未检测到可用的经济后端");
        }

        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info(
                "[Economy] {} {} -> {} ({} -> {})",
                op,
                intAmount,
                target.name,
                formatBalance(oldBalance),
                formatBalance(newBalance)
            );
        }

        return {
            {"uuid",       target.uuid             },
            {"name",       target.name             },
            {"operation",  op                      },
            {"oldBalance", round2(oldBalance)      },
            {"newBalance", round2(newBalance)      },
            {"formatted",  formatBalance(newBalance)},
        };
    });

    invalidateTopCache();
    return res;
}

nlohmann::json EconomyService::getTopBalances(int limit, int scanLimit) {
    if (!isAvailable()) {
        throw ServiceUnavailableError("未检测到可用的经济后端（请安装 LegacyMoney 或在配置中启用计分板经济）");
    }

    int clampedLimit = std::clamp(limit, 1, 100);
    int clampedScan  = std::clamp(scanLimit, clampedLimit, 5000);
    int64_t now      = nowEpochMs();

    {
        std::lock_guard lock(mCacheMutex);
        if (mTopCache.has_value()
            && (now - mTopCache->cachedAtMs) < kTopCacheTtlMs
            && mTopCache->scanLimit == clampedScan
            && mTopCache->limit >= clampedLimit) {
            if (static_cast<int>(mTopCache->entries.size()) <= clampedLimit) {
                return mTopCache->entries;
            }
            nlohmann::json sliced = nlohmann::json::array();
            for (int i = 0; i < clampedLimit; ++i) {
                sliced.push_back(mTopCache->entries[static_cast<size_t>(i)]);
            }
            return sliced;
        }
    }

    auto computed = callOnMainThread(
        [this, clampedLimit, clampedScan]() -> nlohmann::json {
            auto level = ll::service::getLevel();
            if (!level) return nlohmann::json::array();

            struct Candidate {
                PlayerIdentity id;
                Player*        onlinePtr{nullptr};
                double         balance{0.0};
            };

            std::vector<Candidate>          candidates;
            std::unordered_set<std::string> seenKeys;

            // 先纳入全部在线玩家
            level->forEachPlayer([&](Player& pl) -> bool {
                std::string uuid = pl.getUuid().asString();
                std::string xuid = pl.getXuid();
                std::string name = pl.getRealName();
                std::string key  = !xuid.empty() ? xuid : (!uuid.empty() ? uuid : toLowerCopy(name));
                if (seenKeys.insert(key).second) {
                    candidates.push_back(Candidate{PlayerIdentity{uuid, xuid, name, true}, &pl, 0.0});
                }
                return true;
            });

            // 补充 LeviLamina PlayerInfo 历史玩家
            for (auto const& info : ll::service::PlayerInfo::getInstance().entries()) {
                if (static_cast<int>(candidates.size()) >= clampedScan) break;
                std::string uuid = info.uuid.asString();
                std::string key  = !info.xuid.empty() ? info.xuid : (!uuid.empty() ? uuid : toLowerCopy(info.name));
                if (seenKeys.insert(key).second) {
                    candidates.push_back(Candidate{PlayerIdentity{uuid, info.xuid, info.name, false}, nullptr, 0.0});
                }
            }

            for (auto& c : candidates) {
                auto bal  = getBalanceOnMainThread(c.onlinePtr, c.id);
                c.balance = bal.value_or(0.0);
            }

            std::sort(candidates.begin(), candidates.end(), [](Candidate const& a, Candidate const& b) {
                return a.balance > b.balance;
            });

            nlohmann::json top  = nlohmann::json::array();
            int            rank = 1;
            for (auto const& c : candidates) {
                if (rank > clampedLimit) break;
                top.push_back({
                    {"rank",      rank++                  },
                    {"uuid",      c.id.uuid               },
                    {"name",      c.id.name               },
                    {"online",    c.id.online             },
                    {"balance",   round2(c.balance)       },
                    {"formatted", formatBalance(c.balance)},
                });
            }
            return top;
        },
        std::chrono::seconds(15)
    );

    {
        std::lock_guard lock(mCacheMutex);
        mTopCache = TopCache{nowEpochMs(), clampedLimit, clampedScan, computed};
    }
    return computed;
}

void EconomyService::invalidateTopCache() {
    std::lock_guard lock(mCacheMutex);
    mTopCache.reset();
}

} // namespace hailan
