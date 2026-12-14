#include "web/BridgeHttpHandler.h"

#include <exception>

#include "nlohmann/json.hpp"

#include "Common.h"
#include "service/ConsoleService.h"
#include "service/EconomyService.h"
#include "service/PlayerService.h"
#include "service/SystemMetricsService.h"

namespace hailan {

namespace {

nlohmann::json parseJsonObject(std::string const& body) {
    if (trimCopy(body).empty()) {
        return nlohmann::json::object();
    }
    try {
        auto parsed = nlohmann::json::parse(body);
        if (parsed.is_object()) {
            return parsed;
        }
    } catch (std::exception const& e) {
        throw BadRequestError(std::string("JSON 请求体格式错误: ") + e.what());
    }
    throw BadRequestError("请求体必须为 JSON 对象");
}

std::string getQueryParam(std::unordered_map<std::string, std::string> const& query, std::string const& key) {
    auto it = query.find(key);
    return it != query.end() ? it->second : "";
}

int parseIntParam(std::string const& value, int fallback) {
    if (trimCopy(value).empty()) return fallback;
    try {
        return std::stoi(trimCopy(value));
    } catch (...) {
        return fallback;
    }
}

std::string getJsonString(nlohmann::json const& obj, char const* key, std::string const& fallback = "") {
    auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (it->is_string()) return it->get<std::string>();
    return it->dump();
}

int64_t getJsonInt64(nlohmann::json const& obj, char const* key, int64_t fallback = 0) {
    auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (it->is_number_integer()) return it->get<int64_t>();
    if (it->is_number()) return static_cast<int64_t>(it->get<double>());
    return fallback;
}

double getJsonDouble(nlohmann::json const& obj, char const* key, double fallback = -1.0) {
    auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return fallback;
    if (it->is_number()) return it->get<double>();
    return fallback;
}

std::optional<bool> getJsonOptionalBool(nlohmann::json const& obj, char const* key) {
    auto it = obj.find(key);
    if (it == obj.end() || it->is_null()) return std::nullopt;
    if (it->is_boolean()) return it->get<bool>();
    return std::nullopt;
}

} // namespace

BridgeHttpHandler::BridgeHttpHandler(
    std::string           pluginVersion,
    BridgeConfig          config,
    SystemMetricsService& metricsService,
    ConsoleService&       consoleService,
    PlayerService&        playerService,
    EconomyService&       economyService
)
: mPluginVersion(std::move(pluginVersion)),
  mConfig(std::move(config)),
  mMetricsService(metricsService),
  mConsoleService(consoleService),
  mPlayerService(playerService),
  mEconomyService(economyService) {}

ApiResponse BridgeHttpHandler::handle(
    std::string const&                                  method,
    std::string const&                                  path,
    std::unordered_map<std::string, std::string> const& query,
    std::string const&                                  bodyText,
    std::optional<TokenEntry> const&                    auth
) {
    try {
        // 公开存活探测接口
        if (method == "GET" && path == "/api/ping") {
            return ApiResponse::success({
                {"name",        "HaiLanConnect"     },
                {"version",     mPluginVersion      },
                {"displayName", mConfig.displayName },
                {"tlsEnabled",  mConfig.tlsEnabled  },
                {"timestampMs", nowEpochMs()        },
            });
        }

        if (!auth.has_value()) {
            return ApiResponse::error(401, "未授权访问：请检查认证密钥是否正确");
        }
        Role const role = auth->role;

        // 当前鉴权身份与权限矩阵
        if (method == "GET" && path == "/api/v1/auth/me") {
            return ApiResponse::success(auth->toPublicAuthJson());
        }

        // 服务器、宿主机与热力图总览
        if (method == "GET" && path == "/api/v1/overview") {
            nlohmann::json overview = mMetricsService.buildOverview(mConfig, mEconomyService);
            overview["auth"]        = auth->toPublicAuthJson();
            return ApiResponse::success(std::move(overview));
        }

        // 玩家管理
        if (method == "GET" && path == "/api/v1/players") {
            return ApiResponse::success(mPlayerService.getPlayersOverview());
        }
        if (method == "GET" && path == "/api/v1/players/lookup") {
            std::string q = getQueryParam(query, "query");
            if (trimCopy(q).empty()) {
                q = getQueryParam(query, "player");
            }
            return ApiResponse::success(mPlayerService.lookupPlayer(q));
        }
        if (method == "POST" && path == "/api/v1/players/action") {
            if (!RoleHelper::canModeratePlayers(role)) {
                return ApiResponse::error(403, "权限不足：当前只读密钥不允许执行玩家管理操作");
            }
            nlohmann::json json             = parseJsonObject(bodyText);
            std::string    target           = getJsonString(json, "target");
            std::string    action           = getJsonString(json, "action");
            std::string    normalizedAction = toLowerCopy(trimCopy(action));
            if ((normalizedAction == "op" || normalizedAction == "deop") && !RoleHelper::canManageOp(role)) {
                return ApiResponse::error(403, "权限不足：仅管理员密钥允许修改玩家 OP 权限");
            }
            std::string reason          = getJsonString(json, "reason");
            std::string value           = getJsonString(json, "value");
            int64_t     durationMinutes = getJsonInt64(json, "durationMinutes", 0);
            auto        res             = mPlayerService.executeAction(
                target, action, reason, value, durationMinutes, mConfig.auditLog
            );
            std::string msg = res.value("message", "OK");
            return ApiResponse::success(std::move(msg), std::move(res));
        }

        // 服务器白名单管理
        if (method == "GET" && path == "/api/v1/whitelist") {
            return ApiResponse::success(mPlayerService.getWhitelistOverview());
        }
        if (method == "POST" && path == "/api/v1/whitelist/toggle") {
            if (!RoleHelper::canModeratePlayers(role)) {
                return ApiResponse::error(403, "权限不足：当前只读密钥不允许修改白名单开关");
            }
            nlohmann::json      json     = parseJsonObject(bodyText);
            std::optional<bool> enabled  = getJsonOptionalBool(json, "enabled");
            std::optional<bool> enforced = getJsonOptionalBool(json, "enforced");
            if (!enabled.has_value() && !enforced.has_value()) {
                return ApiResponse::error(400, "请至少提供 enabled 或 enforced 参数");
            }
            auto updated = mPlayerService.updateWhitelistSettings(enabled, enforced, mConfig.auditLog);
            return ApiResponse::success("白名单设置已更新", std::move(updated));
        }
        if (method == "POST" && path == "/api/v1/whitelist/add") {
            if (!RoleHelper::canModeratePlayers(role)) {
                return ApiResponse::error(403, "权限不足：当前只读密钥不允许编辑白名单");
            }
            nlohmann::json json    = parseJsonObject(bodyText);
            std::string    player  = getJsonString(json, "player");
            auto           updated = mPlayerService.addWhitelistPlayer(player, mConfig.auditLog);
            std::string    added   = updated.value("added", player);
            return ApiResponse::success("已将 " + added + " 加入白名单", std::move(updated));
        }
        if (method == "POST" && path == "/api/v1/whitelist/remove") {
            if (!RoleHelper::canModeratePlayers(role)) {
                return ApiResponse::error(403, "权限不足：当前只读密钥不允许编辑白名单");
            }
            nlohmann::json json    = parseJsonObject(bodyText);
            std::string    player  = getJsonString(json, "player");
            auto           updated = mPlayerService.removeWhitelistPlayer(player, mConfig.auditLog);
            std::string    removed = updated.value("removed", player);
            return ApiResponse::success("已将 " + removed + " 移出白名单", std::move(updated));
        }

        // 经济管理（LLMoney / 计分板）
        if (method == "GET" && path == "/api/v1/economy/status") {
            return ApiResponse::success(mEconomyService.getStatus());
        }
        if (method == "GET" && path == "/api/v1/economy/top") {
            int limit = parseIntParam(getQueryParam(query, "limit"), 30);
            return ApiResponse::success({
                {"status",  mEconomyService.getStatus()                                  },
                {"entries", mEconomyService.getTopBalances(limit, mConfig.economyTopScanLimit)},
            });
        }
        if (method == "GET" && path == "/api/v1/economy/balance") {
            std::string    playerQuery = getQueryParam(query, "player");
            PlayerIdentity target      = mPlayerService.resolvePlayer(playerQuery);
            return ApiResponse::success(mEconomyService.getPlayerBalance(target));
        }
        if (method == "POST" && path == "/api/v1/economy/modify") {
            if (!RoleHelper::canModifyEconomy(role)) {
                return ApiResponse::error(403, "权限不足：仅管理员密钥允许修改玩家经济余额");
            }
            nlohmann::json json        = parseJsonObject(bodyText);
            std::string    playerQuery = getJsonString(json, "player");
            std::string    operation   = getJsonString(json, "operation");
            double         amount      = getJsonDouble(json, "amount", -1.0);
            PlayerIdentity target      = mPlayerService.resolvePlayer(playerQuery);
            auto           res = mEconomyService.modifyBalance(target, operation, amount, mConfig.auditLog);
            return ApiResponse::success("经济余额已更新", std::move(res));
        }

        // 权限组接口（LeviLamina 端未对接 LuckPerms，按协议返回未连接）
        if (method == "GET" && path == "/api/v1/luckperms/groups") {
            return ApiResponse::success({
                {"available", false                  },
                {"groups",    nlohmann::json::array()},
            });
        }
        if (path.starts_with("/api/v1/luckperms/")) {
            if (method == "POST" && !RoleHelper::canModifyLuckPerms(role)) {
                return ApiResponse::error(403, "权限不足：仅管理员密钥允许修改权限组");
            }
            return ApiResponse::error(503, "LeviLamina 服务端暂不支持 LuckPerms 权限组管理");
        }

        // 控制台（仅 admin 角色可访问）
        if (method == "GET" && path == "/api/v1/console/history") {
            if (!RoleHelper::canReadConsole(role)) {
                return ApiResponse::error(403, "权限不足：仅管理员密钥允许查看控制台日志");
            }
            int limit = parseIntParam(getQueryParam(query, "limit"), 200);
            return ApiResponse::success({
                {"entries", mConsoleService.getHistory(limit)},
            });
        }
        if (method == "POST" && path == "/api/v1/console/command") {
            if (!RoleHelper::canExecuteConsole(role)) {
                return ApiResponse::error(403, "权限不足：仅管理员密钥允许执行控制台指令");
            }
            nlohmann::json json     = parseJsonObject(bodyText);
            std::string    command  = getJsonString(json, "command");
            bool           executed = mConsoleService.dispatchCommand(command, mConfig.auditLog);
            return ApiResponse::success(
                executed ? "指令已执行" : "指令已发送（未匹配已知命令）",
                {
                    {"command",  command },
                    {"executed", executed},
                }
            );
        }

        return ApiResponse::error(404, "未找到接口: " + method + " " + path);
    } catch (BadRequestError const& e) {
        return ApiResponse::error(400, e.what());
    } catch (ServiceUnavailableError const& e) {
        return ApiResponse::error(503, e.what());
    } catch (std::exception const& e) {
        return ApiResponse::error(500, std::string("服务端内部错误: ") + e.what());
    } catch (...) {
        return ApiResponse::error(500, "服务端内部未知错误");
    }
}

} // namespace hailan
