#include "service/PlayerService.h"

#include <algorithm>
#include <cmath>
#include <fstream>
#include <sstream>
#include <vector>

#include "ll/api/service/Bedrock.h"
#include "ll/api/service/PlayerInfo.h"
#include "mc/deps/core/utility/MCRESULT.h"
#include "mc/platform/UUID.h"
#include "mc/server/PropertiesSettings.h"
#include "mc/server/commands/CommandContext.h"
#include "mc/server/commands/CommandPermissionLevel.h"
#include "mc/server/commands/CurrentCmdVersion.h"
#include "mc/server/commands/MinecraftCommands.h"
#include "mc/server/commands/ServerCommandOrigin.h"
#include "mc/world/Minecraft.h"
#include "mc/world/actor/player/Player.h"
#include "mc/world/attribute/AttributeInstance.h"
#include "mc/world/attribute/AttributeInstanceConstRef.h"
#include "mc/world/attribute/BaseAttributeMap.h"
#include "mc/world/attribute/MutableAttributeWithContext.h"
#include "mc/world/attribute/SharedAttributes.h"
#include "mc/world/level/GameType.h"
#include "mc/world/level/Level.h"
#include "mc/world/level/dimension/DimensionType.h"

#include "Common.h"
#include "Entry.h"

namespace hailan {

namespace {

std::string gameTypeToString(GameType gt) {
    switch (gt) {
    case GameType::Creative:
        return "CREATIVE";
    case GameType::Adventure:
        return "ADVENTURE";
    case GameType::Spectator:
        return "SPECTATOR";
    case GameType::Survival:
    default:
        return "SURVIVAL";
    }
}

GameType parseGameType(std::string_view raw) {
    std::string norm = toLowerCopy(trimCopy(raw));
    if (norm == "survival" || norm == "s" || norm == "0") return GameType::Survival;
    if (norm == "creative" || norm == "c" || norm == "1") return GameType::Creative;
    if (norm == "adventure" || norm == "a" || norm == "2") return GameType::Adventure;
    if (norm == "spectator" || norm == "sp" || norm == "6") return GameType::Spectator;
    throw BadRequestError("无效的游戏模式（支持 SURVIVAL / CREATIVE / ADVENTURE / SPECTATOR）");
}

std::string dimensionIdToName(int dimId) {
    switch (dimId) {
    case 0:
        return "overworld";
    case 1:
        return "nether";
    case 2:
        return "the_end";
    default:
        return "dimension_" + std::to_string(dimId);
    }
}

int parseDimensionId(std::string_view raw) {
    std::string norm = toLowerCopy(trimCopy(raw));
    if (norm == "0" || norm == "overworld" || norm == "world" || norm == "main") return 0;
    if (norm == "1" || norm == "nether" || norm == "world_nether" || norm == "the_nether") return 1;
    if (norm == "2" || norm == "the_end" || norm == "end" || norm == "world_the_end") return 2;
    try {
        return std::stoi(norm);
    } catch (...) {
        throw BadRequestError("世界/维度不存在: " + std::string(raw));
    }
}

std::string stripPortFromIp(std::string const& ipAndPort) {
    if (ipAndPort.empty()) return "";
    // IPv6 形如 [::1]:19132
    if (ipAndPort.front() == '[') {
        size_t rb = ipAndPort.find(']');
        if (rb != std::string::npos) {
            return ipAndPort.substr(1, rb - 1);
        }
    }
    size_t colon = ipAndPort.rfind(':');
    if (colon != std::string::npos) {
        return ipAndPort.substr(0, colon);
    }
    return ipAndPort;
}

float readAttrValue(Player const& player, Attribute const& attr, float fallback) {
    auto ref = player.getAttribute(attr);
    if (ref.mPtr) {
        return ref.mPtr->mCurrentValue;
    }
    return fallback;
}

void setAttrValue(Player& player, Attribute const& attr, float value) {
    auto* attrs = player.getAttributes().get();
    if (!attrs) return;
    (void)attrs->setCurrentValue(attr, value);
    auto mut = player.getMutableAttribute(attr);
    if (mut.mInstance->mPtr) {
        attrs->setDirty(*mut.mInstance->mPtr);
    }
}

Player* findOnlinePlayer(Level& level, PlayerIdentity const& id) {
    if (!id.xuid.empty()) {
        if (auto* pl = level.getPlayerByXuid(id.xuid)) return pl;
    }
    if (!id.uuid.empty()) {
        auto parsed = mce::UUID::tryFromString(id.uuid);
        if (parsed.has_value()) {
            if (auto* pl = level.getPlayer(parsed.value())) return pl;
        }
    }
    if (!id.name.empty()) {
        if (auto* pl = level.getPlayer(id.name)) return pl;
    }
    return nullptr;
}

} // namespace

PlayerService::PlayerService(
    EconomyService&   economyService,
    BanManager&       banManager,
    WhitelistManager& whitelistManager
)
: mEconomyService(economyService),
  mBanManager(banManager),
  mWhitelistManager(whitelistManager) {}

bool PlayerService::isOfflinePlayerOp(std::string_view xuid) {
    if (xuid.empty()) return false;
    try {
        std::ifstream ifs("permissions.json", std::ios::binary);
        if (!ifs.is_open()) return false;
        nlohmann::json arr = nlohmann::json::parse(ifs);
        if (!arr.is_array()) return false;
        for (auto const& item : arr) {
            if (!item.is_object()) continue;
            if (item.value("xuid", "") == xuid && item.value("permission", "") == "operator") {
                return true;
            }
        }
    } catch (...) {}
    return false;
}

bool PlayerService::runServerCommand(std::string const& cmd) {
    auto mc    = ll::service::getMinecraft();
    auto level = ll::service::getLevel();
    if (!mc || !level || !mc->mCommands) return false;
    CommandContext context(
        cmd,
        std::make_unique<ServerCommandOrigin>(
            "Server",
            level->asServer(),
            CommandPermissionLevel::Owner,
            DimensionType{0}
        ),
        static_cast<int>(CurrentCmdVersion::Latest)
    );
    return mc->mCommands->executeCommand(context, false).mSuccess;
}

nlohmann::json PlayerService::serializeOnlinePlayer(Player& player) const {
    std::string uuid        = player.getUuid().asString();
    std::string xuid        = player.getXuid();
    std::string realName    = player.getRealName();
    std::string displayName = player.getNameTag();
    if (displayName.empty()) displayName = realName;

    Vec3 const& pos   = player.getPosition();
    int         dimId = static_cast<int>(player.getDimensionId());

    int pingMs = 0;
    if (auto netStatus = player.getNetworkStatus()) {
        pingMs = static_cast<int>(netStatus->mAveragePing.count());
    }

    int foodLevel = static_cast<int>(std::lround(readAttrValue(player, Player::HUNGER(), 20.0f)));
    int xpLevel   = static_cast<int>(std::floor(readAttrValue(player, Player::LEVEL(), 0.0f)));

    PlayerIdentity id{uuid, xuid, realName, true};
    auto           balOpt = mEconomyService.getBalanceOnMainThread(&player, id);

    nlohmann::json balanceJson      = balOpt.has_value() ? nlohmann::json(round2(*balOpt)) : nlohmann::json(nullptr);
    std::string    balanceFormatted = balOpt.has_value() ? mEconomyService.formatBalance(*balOpt) : "";

    return {
        {"uuid",             uuid                                   },
        {"name",             realName                               },
        {"displayName",      displayName                            },
        {"online",           true                                   },
        {"health",           round2(static_cast<double>(player.getHealth()))   },
        {"maxHealth",        round2(static_cast<double>(player.getMaxHealth()))},
        {"foodLevel",        foodLevel                              },
        {"level",            xpLevel                                },
        {"gameMode",         gameTypeToString(player.getPlayerGameType())},
        {"ping",             pingMs                                 },
        {"world",            dimensionIdToName(dimId)               },
        {"x",                round2(static_cast<double>(pos.x))     },
        {"y",                round2(static_cast<double>(pos.y))     },
        {"z",                round2(static_cast<double>(pos.z))     },
        {"ip",               stripPortFromIp(player.getIPAndPort()) },
        {"op",               player.isOperator()                    },
        {"banned",           false                                  },
        {"balance",          balanceJson                            },
        {"balanceFormatted", balanceFormatted                       },
        {"primaryGroup",     ""                                     },
        {"prefix",           ""                                     },
        {"suffix",           ""                                     },
        {"firstPlayed",      0LL                                    },
        {"lastSeen",         nowEpochMs()                           },
    };
}

nlohmann::json PlayerService::getPlayersOverview() {
    auto bannedEntries = mBanManager.listActiveBans();
    nlohmann::json bannedArr = nlohmann::json::array();
    for (auto const& b : bannedEntries) {
        bannedArr.push_back(b.toJson());
    }

    return callOnMainThread([this, bannedArr = std::move(bannedArr)]() -> nlohmann::json {
        std::vector<nlohmann::json> onlineVec;
        int                         maxPlayers = 20;
        if (auto props = ll::service::getPropertiesSettings()) {
            maxPlayers = static_cast<int>(props->mMaxPlayers);
        }

        if (auto level = ll::service::getLevel()) {
            level->forEachPlayer([&](Player& pl) -> bool {
                onlineVec.push_back(serializeOnlinePlayer(pl));
                return true;
            });
        }

        std::sort(onlineVec.begin(), onlineVec.end(), [](nlohmann::json const& a, nlohmann::json const& b) {
            return toLowerCopy(a.value("name", "")) < toLowerCopy(b.value("name", ""));
        });

        nlohmann::json onlineArr = nlohmann::json::array();
        for (auto& item : onlineVec) {
            onlineArr.push_back(std::move(item));
        }

        return {
            {"onlineCount", static_cast<int>(onlineArr.size())},
            {"maxPlayers",  maxPlayers                        },
            {"banProvider", "HaiLanConnect"                   },
            {"online",      onlineArr                         },
            {"banned",      bannedArr                         },
        };
    });
}

PlayerIdentity PlayerService::resolvePlayer(std::string const& query) {
    std::string trimmed = trimCopy(query);
    if (trimmed.empty()) {
        throw BadRequestError("玩家名或 UUID 不能为空");
    }

    return callOnMainThread([trimmed]() -> PlayerIdentity {
        if (auto level = ll::service::getLevel()) {
            // 按 UUID 查找在线玩家
            if (auto parsedUuid = mce::UUID::tryFromString(trimmed); parsedUuid.has_value()) {
                if (auto* pl = level->getPlayer(parsedUuid.value())) {
                    return PlayerIdentity{pl->getUuid().asString(), pl->getXuid(), pl->getRealName(), true};
                }
            }
            // 按 XUID 查找在线玩家
            if (auto* pl = level->getPlayerByXuid(trimmed)) {
                return PlayerIdentity{pl->getUuid().asString(), pl->getXuid(), pl->getRealName(), true};
            }
            // 按名称（不区分大小写）查找在线玩家
            Player* matchedOnline = nullptr;
            level->forEachPlayer([&](Player& pl) -> bool {
                if (iequals(pl.getRealName(), trimmed)) {
                    matchedOnline = &pl;
                    return false;
                }
                return true;
            });
            if (matchedOnline) {
                return PlayerIdentity{
                    matchedOnline->getUuid().asString(),
                    matchedOnline->getXuid(),
                    matchedOnline->getRealName(),
                    true,
                };
            }
        }

        // 在 LeviLamina 历史玩家缓存中查找离线玩家
        auto& pi = ll::service::PlayerInfo::getInstance();
        if (auto parsedUuid = mce::UUID::tryFromString(trimmed); parsedUuid.has_value()) {
            if (auto entry = pi.fromUuid(parsedUuid.value())) {
                return PlayerIdentity{entry->uuid.asString(), entry->xuid, entry->name, false};
            }
        }
        if (auto entry = pi.fromXuid(trimmed)) {
            return PlayerIdentity{entry->uuid.asString(), entry->xuid, entry->name, false};
        }
        if (auto entry = pi.fromName(trimmed)) {
            return PlayerIdentity{entry->uuid.asString(), entry->xuid, entry->name, false};
        }
        for (auto const& entry : pi.entries()) {
            if (iequals(entry.name, trimmed)) {
                return PlayerIdentity{entry.uuid.asString(), entry.xuid, entry.name, false};
            }
        }

        throw BadRequestError("未找到该玩家记录（请确认玩家名拼写或输入 UUID/XUID）: " + trimmed);
    });
}

nlohmann::json PlayerService::lookupPlayer(std::string const& query) {
    PlayerIdentity target = resolvePlayer(query);
    bool           banned = mBanManager.isBanned(target.uuid, target.xuid, target.name);

    return callOnMainThread([this, target, banned]() -> nlohmann::json {
        if (auto level = ll::service::getLevel()) {
            if (auto* online = findOnlinePlayer(*level, target)) {
                return serializeOnlinePlayer(*online);
            }
        }

        auto           balOpt           = mEconomyService.getBalanceOnMainThread(nullptr, target);
        nlohmann::json balanceJson      = balOpt.has_value() ? nlohmann::json(round2(*balOpt)) : nlohmann::json(nullptr);
        std::string    balanceFormatted = balOpt.has_value() ? mEconomyService.formatBalance(*balOpt) : "";

        return {
            {"uuid",             target.uuid                 },
            {"name",             target.name                 },
            {"displayName",      target.name                 },
            {"online",           false                       },
            {"op",               isOfflinePlayerOp(target.xuid)},
            {"banned",           banned                      },
            {"balance",          balanceJson                 },
            {"balanceFormatted", balanceFormatted            },
            {"primaryGroup",     ""                          },
            {"prefix",           ""                          },
            {"suffix",           ""                          },
            {"firstPlayed",      0LL                         },
            {"lastSeen",         0LL                         },
        };
    });
}

nlohmann::json PlayerService::executeAction(
    std::string const& targetQuery,
    std::string const& rawAction,
    std::string const& reason,
    std::string const& value,
    int64_t            durationMinutes,
    bool               auditLog
) {
    std::string action = toLowerCopy(trimCopy(rawAction));
    if (action.empty()) {
        throw BadRequestError("action 不能为空");
    }

    if (action == "broadcast") {
        std::string msg = trimCopy(value);
        if (msg.empty()) {
            throw BadRequestError("广播内容不能为空");
        }
        return callOnMainThread([msg, auditLog]() -> nlohmann::json {
            if (auto level = ll::service::getLevel()) {
                level->forEachPlayer([&](Player& pl) -> bool {
                    pl.sendMessage(msg);
                    return true;
                });
            }
            if (auditLog) {
                Entry::getInstance().getSelf().getLogger().info("[Broadcast] {}", msg);
            }
            return {
                {"action",  "broadcast"     },
                {"message", "已发送全服公告"},
            };
        });
    }

    if (action == "unban" || action == "pardon") {
        std::string trimmed = trimCopy(targetQuery);
        if (trimmed.empty()) {
            throw BadRequestError("目标玩家不能为空");
        }
        if (!mBanManager.removeBan(trimmed)) {
            throw BadRequestError("封禁列表中未找到该玩家: " + trimmed);
        }
        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info("[Player] 解封玩家: {}", trimmed);
        }
        return {
            {"action",   "unban"                 },
            {"target",   trimmed                 },
            {"provider", "HaiLanConnect"         },
            {"message",  "已解除封禁: " + trimmed},
        };
    }

    PlayerIdentity target = resolvePlayer(targetQuery);

    return callOnMainThread([this, target, action, reason, value, durationMinutes, auditLog]() -> nlohmann::json {
        auto level = ll::service::getLevel();
        if (!level) {
            throw ServiceUnavailableError("服务器世界尚未加载");
        }
        Player*     online = findOnlinePlayer(*level, target);
        std::string resultMsg;

        auto requireOnline = [&]() {
            if (!online) {
                throw ServiceUnavailableError("玩家当前不在线，无法执行此操作: " + target.name);
            }
        };

        if (action == "kick") {
            requireOnline();
            std::string kickReason = trimCopy(reason).empty() ? "已被管理员移出服务器" : reason;
            online->disconnect(kickReason);
            resultMsg = "已踢出玩家 " + target.name;
        } else if (action == "ban") {
            std::string banReason = trimCopy(reason).empty() ? "违反服务器规则" : reason;
            int64_t     now       = nowEpochMs();
            int64_t     expiresAt = durationMinutes > 0 ? (now + durationMinutes * 60'000LL) : 0LL;

            mBanManager.addBan(BanEntry{
                target.name,
                target.uuid,
                target.xuid,
                banReason,
                "HaiLanConnect",
                now,
                expiresAt,
            });
            if (online) {
                online->disconnect("你已被封禁: " + banReason);
            }
            resultMsg = "已封禁玩家 " + target.name
                      + (expiresAt == 0 ? "（永久）" : ("（" + std::to_string(durationMinutes) + " 分钟）"));
        } else if (action == "gamemode") {
            requireOnline();
            if (trimCopy(value).empty()) {
                throw BadRequestError("请提供游戏模式（SURVIVAL / CREATIVE / ADVENTURE / SPECTATOR）");
            }
            GameType gt = parseGameType(value);
            online->setPlayerGameType(gt);
            resultMsg = "已将 " + target.name + " 的游戏模式切换为 " + gameTypeToString(gt);
        } else if (action == "heal") {
            requireOnline();
            float maxHp = static_cast<float>(online->getMaxHealth());
            setAttrValue(*online, SharedAttributes::HEALTH(), maxHp > 0.0f ? maxHp : 20.0f);
            setAttrValue(*online, Player::HUNGER(), 20.0f);
            setAttrValue(*online, Player::SATURATION(), 20.0f);
            online->stopFire();
            resultMsg = "已恢复 " + target.name + " 的生命与饱食度";
        } else if (action == "feed") {
            requireOnline();
            setAttrValue(*online, Player::HUNGER(), 20.0f);
            setAttrValue(*online, Player::SATURATION(), 20.0f);
            resultMsg = "已恢复 " + target.name + " 的饱食度";
        } else if (action == "op") {
            std::string cmd = "op \"" + escapeCommandQuotes(target.name) + "\"";
            if (!runServerCommand(cmd) && online) {
                online->setCommandPermissions(CommandPermissionLevel::GameDirectors);
            }
            resultMsg = "已授予 " + target.name + " 管理员 (OP) 权限";
        } else if (action == "deop") {
            std::string cmd = "deop \"" + escapeCommandQuotes(target.name) + "\"";
            if (!runServerCommand(cmd) && online) {
                online->setCommandPermissions(CommandPermissionLevel::Any);
            }
            resultMsg = "已取消 " + target.name + " 的管理员 (OP) 权限";
        } else if (action == "msg") {
            requireOnline();
            if (trimCopy(value).empty()) {
                throw BadRequestError("消息内容不能为空");
            }
            online->sendMessage("[管理员] " + value);
            resultMsg = "已向 " + target.name + " 发送私信";
        } else if (action == "tp") {
            requireOnline();
            std::string trimmedVal = trimCopy(value);
            if (trimmedVal.empty()) {
                throw BadRequestError("请提供目标玩家名或坐标（world,x,y,z）");
            }
            if (trimmedVal.find(',') != std::string::npos) {
                std::vector<std::string> parts;
                std::stringstream        ss(trimmedVal);
                std::string              seg;
                while (std::getline(ss, seg, ',')) {
                    parts.push_back(trimCopy(seg));
                }
                if (parts.size() != 4) {
                    throw BadRequestError("坐标格式应为 world,x,y,z");
                }
                int   dimId = parseDimensionId(parts[0]);
                float x     = 0.0f;
                float y     = 0.0f;
                float z     = 0.0f;
                try {
                    x = std::stof(parts[1]);
                    y = std::stof(parts[2]);
                    z = std::stof(parts[3]);
                } catch (...) {
                    throw BadRequestError("坐标数值格式错误");
                }
                online->teleport(Vec3{x, y, z}, DimensionType{dimId});
                resultMsg = "已将 " + target.name + " 传送至 " + dimensionIdToName(dimId)
                          + " (" + parts[1] + ", " + parts[2] + ", " + parts[3] + ")";
            } else {
                Player* dest = level->getPlayer(trimmedVal);
                if (!dest) {
                    throw BadRequestError("传送目标玩家不在线: " + trimmedVal);
                }
                online->teleport(dest->getPosition(), dest->getDimensionId());
                resultMsg = "已将 " + target.name + " 传送至 " + dest->getRealName();
            }
        } else {
            throw BadRequestError("不支持的玩家操作: " + action);
        }

        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info("[Player] {}", resultMsg);
        }
        nlohmann::json out = {
            {"action",  action     },
            {"target",  target.name},
            {"message", resultMsg  },
        };
        if (action == "ban") {
            out["provider"] = "HaiLanConnect";
        }
        return out;
    });
}

nlohmann::json PlayerService::buildWhitelistPayloadOnMainThread() const {
    auto entries = mWhitelistManager.listEntries();
    auto level   = ll::service::getLevel();
    auto& pi     = ll::service::PlayerInfo::getInstance();

    std::vector<nlohmann::json> playersVec;
    playersVec.reserve(entries.size());

    for (auto const& rec : entries) {
        std::string uuid = rec.uuid;
        std::string xuid = rec.xuid;
        std::string name = rec.name;

        Player* online = nullptr;
        if (level) {
            if (!xuid.empty()) online = level->getPlayerByXuid(xuid);
            if (!online && !uuid.empty()) {
                if (auto parsed = mce::UUID::tryFromString(uuid); parsed.has_value()) {
                    online = level->getPlayer(parsed.value());
                }
            }
            if (!online && !name.empty()) online = level->getPlayer(name);
        }

        if (online) {
            uuid = online->getUuid().asString();
            xuid = online->getXuid();
            name = online->getRealName();
        } else {
            if (uuid.empty() && !xuid.empty()) {
                if (auto info = pi.fromXuid(xuid)) {
                    uuid = info->uuid.asString();
                    if (name.empty()) name = info->name;
                }
            } else if (uuid.empty() && !name.empty()) {
                if (auto info = pi.fromName(name)) {
                    uuid = info->uuid.asString();
                    if (xuid.empty()) xuid = info->xuid;
                }
            }
        }

        bool isOp = online ? online->isOperator() : isOfflinePlayerOp(xuid);
        playersVec.push_back({
            {"uuid",     uuid                                       },
            {"name",     !name.empty() ? name : (!uuid.empty() ? uuid : xuid)},
            {"online",   online != nullptr                          },
            {"op",       isOp                                       },
            {"lastSeen", online ? nowEpochMs() : 0LL                },
        });
    }

    std::sort(playersVec.begin(), playersVec.end(), [](nlohmann::json const& a, nlohmann::json const& b) {
        bool aOn = a.value("online", false);
        bool bOn = b.value("online", false);
        if (aOn != bOn) return aOn > bOn;
        return toLowerCopy(a.value("name", "")) < toLowerCopy(b.value("name", ""));
    });

    nlohmann::json playersArr = nlohmann::json::array();
    for (auto& item : playersVec) {
        playersArr.push_back(std::move(item));
    }

    return {
        {"enabled",  mWhitelistManager.isEnabled()         },
        {"enforced", mWhitelistManager.isEnforced()        },
        {"count",    static_cast<int>(playersArr.size())   },
        {"players",  playersArr                            },
    };
}

nlohmann::json PlayerService::getWhitelistOverview() {
    return callOnMainThread([this]() -> nlohmann::json { return buildWhitelistPayloadOnMainThread(); });
}

nlohmann::json PlayerService::updateWhitelistSettings(
    std::optional<bool> enabled,
    std::optional<bool> enforced,
    bool                auditLog
) {
    if (!enabled.has_value() && !enforced.has_value()) {
        throw BadRequestError("请至少提供 enabled 或 enforced 参数");
    }

    return callOnMainThread([this, enabled, enforced, auditLog]() -> nlohmann::json {
        mWhitelistManager.updateSettings(enabled, enforced);

        if (enabled.has_value()) {
            (void)runServerCommand(*enabled ? "allowlist on" : "allowlist off");
        }
        (void)runServerCommand("allowlist reload");

        // 开启严格模式时踢出不在白名单内的在线非 OP 玩家
        if (mWhitelistManager.isEnabled() && mWhitelistManager.isEnforced()) {
            if (auto level = ll::service::getLevel()) {
                std::vector<Player*> toKick;
                level->forEachPlayer([&](Player& pl) -> bool {
                    if (!mWhitelistManager.isAllowed(
                            pl.getUuid().asString(), pl.getXuid(), pl.getRealName(), pl.isOperator()
                        )) {
                        toKick.push_back(&pl);
                    }
                    return true;
                });
                for (Player* pl : toKick) {
                    pl->disconnect("服务器已开启白名单，你不在白名单中");
                }
            }
        }

        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info(
                "[Whitelist] 更新白名单设置: enabled={}, enforced={}",
                mWhitelistManager.isEnabled(),
                mWhitelistManager.isEnforced()
            );
        }
        return buildWhitelistPayloadOnMainThread();
    });
}

nlohmann::json PlayerService::addWhitelistPlayer(std::string const& rawPlayer, bool auditLog) {
    std::string token = trimCopy(rawPlayer);
    if (token.empty()) {
        throw BadRequestError("玩家名不能为空");
    }

    return callOnMainThread([this, token, auditLog]() -> nlohmann::json {
        WhitelistRecord rec;
        rec.name = token;

        // 优先从在线玩家或历史 PlayerInfo 补齐规范名称与 XUID/UUID
        if (auto level = ll::service::getLevel()) {
            Player* online = nullptr;
            if (auto parsedUuid = mce::UUID::tryFromString(token); parsedUuid.has_value()) {
                online = level->getPlayer(parsedUuid.value());
            }
            if (!online) online = level->getPlayerByXuid(token);
            if (!online) online = level->getPlayer(token);
            if (online) {
                rec.name = online->getRealName();
                rec.xuid = online->getXuid();
                rec.uuid = online->getUuid().asString();
            }
        }
        if (rec.xuid.empty() || rec.uuid.empty()) {
            auto& pi = ll::service::PlayerInfo::getInstance();
            std::optional<ll::service::PlayerInfo::PlayerInfoEntry> matched;
            if (auto parsedUuid = mce::UUID::tryFromString(token); parsedUuid.has_value()) {
                if (auto e = pi.fromUuid(parsedUuid.value())) matched = *e;
            }
            if (!matched) {
                if (auto e = pi.fromXuid(token)) matched = *e;
            }
            if (!matched) {
                if (auto e = pi.fromName(token)) matched = *e;
            }
            if (matched.has_value()) {
                rec.name = matched->name;
                rec.xuid = matched->xuid;
                rec.uuid = matched->uuid.asString();
            }
        }

        mWhitelistManager.addEntry(rec);
        (void)runServerCommand("allowlist add \"" + escapeCommandQuotes(rec.name) + "\"");
        (void)runServerCommand("allowlist reload");

        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info("[Whitelist] 已加入白名单: {}", rec.name);
        }
        nlohmann::json payload = buildWhitelistPayloadOnMainThread();
        payload["added"]       = rec.name;
        return payload;
    });
}

nlohmann::json PlayerService::removeWhitelistPlayer(std::string const& rawPlayer, bool auditLog) {
    std::string token = trimCopy(rawPlayer);
    if (token.empty()) {
        throw BadRequestError("玩家名不能为空");
    }

    return callOnMainThread([this, token, auditLog]() -> nlohmann::json {
        std::string removedName;
        if (!mWhitelistManager.removeEntry(token, removedName)) {
            throw BadRequestError("白名单中未找到该玩家: " + token);
        }

        (void)runServerCommand("allowlist remove \"" + escapeCommandQuotes(removedName) + "\"");
        (void)runServerCommand("allowlist reload");

        // 严格模式下移出白名单立刻踢出在线玩家
        if (mWhitelistManager.isEnabled() && mWhitelistManager.isEnforced()) {
            if (auto level = ll::service::getLevel()) {
                if (auto* online = level->getPlayer(removedName)) {
                    if (!online->isOperator()) {
                        online->disconnect("你已被移出服务器白名单");
                    }
                }
            }
        }

        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info("[Whitelist] 已移出白名单: {}", removedName);
        }
        nlohmann::json payload = buildWhitelistPayloadOnMainThread();
        payload["removed"]     = removedName;
        return payload;
    });
}

} // namespace hailan
