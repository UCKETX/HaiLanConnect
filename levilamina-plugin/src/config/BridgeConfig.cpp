#include "config/BridgeConfig.h"

#include <algorithm>
#include <fstream>
#include <sstream>

#include <openssl/crypto.h>
#include <openssl/rand.h>

#include "Common.h"

namespace hailan {

namespace {

constexpr std::string_view kTokenChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";

std::string buildDefaultConfigJsonc(std::string const& generatedToken) {
    std::ostringstream oss;
    oss << "{\n"
        << "  // ============================================================\n"
        << "  // HaiLanConnect - LeviLamina 远程管理桥接插件配置 (JSONC)\n"
        << "  // ============================================================\n"
        << "  \"server\": {\n"
        << "    // 监听地址：0.0.0.0 允许局域网/公网连接，127.0.0.1 仅允许本机反代连接\n"
        << "    \"bind-host\": \"0.0.0.0\",\n"
        << "    // 单端口同时提供 HTTPS/HTTP REST API 与 WSS/WebSocket (/ws)\n"
        << "    \"port\": 25580,\n"
        << "    // 在 App 中展示的服务器名称\n"
        << "    \"display-name\": \"我的世界 LeviLamina 服务器\"\n"
        << "  },\n"
        << "  \"tls\": {\n"
        << "    // 是否启用插件内置 TLS 加密（HTTPS + WSS）\n"
        << "    \"enabled\": true,\n"
        << "    // 证书模式：auto 自动生成 10 年期 ECDSA 自签名证书；custom 加载自定义 PEM 证书链与私钥\n"
        << "    \"mode\": \"auto\",\n"
        << "    // auto 模式证书与私钥保存路径（相对于插件数据目录）\n"
        << "    \"auto-cert-path\": \"certs/hailan-cert.pem\",\n"
        << "    \"auto-key-path\": \"certs/hailan-key.pem\",\n"
        << "    // custom 模式 PEM 证书链与私钥路径（相对路径基于插件数据目录，支持绝对路径）\n"
        << "    \"cert-path\": \"certs/fullchain.pem\",\n"
        << "    \"key-path\": \"certs/privkey.pem\"\n"
        << "  },\n"
        << "  \"security\": {\n"
        << "    // 主管理员认证密钥（角色：admin），请妥善保管；修改后执行 /hailan reload 生效\n"
        << "    \"token\": \"" << generatedToken << "\",\n"
        << "    // 多设备 / 多角色可吊销密钥列表，role 支持 viewer / moderator / admin\n"
        << "    // 示例: { \"id\": \"mod-phone\", \"role\": \"moderator\", \"token\": \"至少16位随机密钥\" }\n"
        << "    \"tokens\": [],\n"
        << "    // IP 白名单（留空数组表示允许所有通过密钥鉴权的来源）\n"
        << "    \"ip-whitelist\": [],\n"
        << "    // 是否在控制台输出远程管理操作审计日志\n"
        << "    \"audit-log\": true\n"
        << "  },\n"
        << "  \"metrics\": {\n"
        << "    // WebSocket 推送服务器指标间隔（秒，范围 1~60）\n"
        << "    \"push-interval-seconds\": 2,\n"
        << "    // 控制台历史日志缓冲区最大条数（范围 50~2000）\n"
        << "    \"console-history-size\": 300\n"
        << "  },\n"
        << "  \"economy\": {\n"
        << "    // 经济后端：auto（优先 LLMoney，其次计分板）/ llmoney / scoreboard / none\n"
        << "    \"provider\": \"auto\",\n"
        << "    // 使用计分板模式时绑定的计分板名称\n"
        << "    \"scoreboard-objective\": \"money\",\n"
        << "    // 货币单位显示名（单数与复数）\n"
        << "    \"currency-singular\": \"金币\",\n"
        << "    \"currency-plural\": \"金币\",\n"
        << "    // 经济排行榜最多扫描的玩家数量（范围 20~5000）\n"
        << "    \"top-scan-limit\": 300\n"
        << "  }\n"
        << "}\n";
    return oss.str();
}

void writeFileAtomic(std::filesystem::path const& path, std::string const& content) {
    if (path.has_parent_path()) {
        std::error_code ec;
        std::filesystem::create_directories(path.parent_path(), ec);
    }
    auto tmpPath = path;
    tmpPath += ".tmp";
    {
        std::ofstream ofs(tmpPath, std::ios::binary | std::ios::trunc);
        ofs.write(content.data(), static_cast<std::streamsize>(content.size()));
    }
    std::error_code ec;
    std::filesystem::rename(tmpPath, path, ec);
    if (ec) {
        std::filesystem::remove(path, ec);
        std::filesystem::rename(tmpPath, path, ec);
    }
}

nlohmann::json const* getObject(nlohmann::json const& root, std::string_view key) {
    auto it = root.find(std::string{key});
    if (it != root.end() && it->is_object()) {
        return &(*it);
    }
    return nullptr;
}

std::string getString(nlohmann::json const* obj, std::string_view key, std::string const& fallback) {
    if (!obj) return fallback;
    auto it = obj->find(std::string{key});
    if (it != obj->end() && it->is_string()) {
        return it->get<std::string>();
    }
    return fallback;
}

int getInt(nlohmann::json const* obj, std::string_view key, int fallback) {
    if (!obj) return fallback;
    auto it = obj->find(std::string{key});
    if (it != obj->end() && it->is_number_integer()) {
        return it->get<int>();
    }
    return fallback;
}

bool getBool(nlohmann::json const* obj, std::string_view key, bool fallback) {
    if (!obj) return fallback;
    auto it = obj->find(std::string{key});
    if (it != obj->end() && it->is_boolean()) {
        return it->get<bool>();
    }
    return fallback;
}

} // namespace

std::string RoleHelper::wireName(Role role) {
    switch (role) {
    case Role::Admin:
        return "admin";
    case Role::Moderator:
        return "moderator";
    case Role::Viewer:
    default:
        return "viewer";
    }
}

Role RoleHelper::fromString(std::string_view raw) {
    std::string norm = toLowerCopy(trimCopy(raw));
    if (norm == "admin" || norm == "owner" || norm == "operator") {
        return Role::Admin;
    }
    if (norm == "moderator" || norm == "mod" || norm == "staff") {
        return Role::Moderator;
    }
    return Role::Viewer;
}

bool RoleHelper::canReadConsole(Role role) { return role == Role::Admin; }
bool RoleHelper::canExecuteConsole(Role role) { return role == Role::Admin; }
bool RoleHelper::canModeratePlayers(Role role) { return role == Role::Moderator || role == Role::Admin; }
bool RoleHelper::canManageOp(Role role) { return role == Role::Admin; }
bool RoleHelper::canModifyEconomy(Role role) { return role == Role::Admin; }
bool RoleHelper::canModifyLuckPerms(Role role) { return role == Role::Admin; }

nlohmann::json RoleHelper::toPermissionsJson(Role role) {
    return {
        {"canReadConsole",     canReadConsole(role)    },
        {"canExecuteConsole",  canExecuteConsole(role) },
        {"canModeratePlayers", canModeratePlayers(role)},
        {"canManageOp",        canManageOp(role)       },
        {"canModifyEconomy",   canModifyEconomy(role)  },
        {"canModifyLuckPerms", canModifyLuckPerms(role)},
    };
}

nlohmann::json TokenEntry::toPublicAuthJson() const {
    return {
        {"tokenId",     id                               },
        {"role",        RoleHelper::wireName(role)       },
        {"permissions", RoleHelper::toPermissionsJson(role)},
    };
}

std::string BridgeConfig::generateSecureToken(size_t length) {
    std::string result;
    result.reserve(length);
    std::vector<unsigned char> buf(length);
    if (RAND_bytes(buf.data(), static_cast<int>(buf.size())) != 1) {
        throw std::runtime_error("OpenSSL RAND_bytes 随机数生成失败");
    }
    for (size_t i = 0; i < length; ++i) {
        result.push_back(kTokenChars[buf[i] % kTokenChars.size()]);
    }
    return result;
}

BridgeConfig BridgeConfig::load(
    std::filesystem::path const&                   configFile,
    std::function<void(std::string const&)> const& warningSink
) {
    std::error_code ec;
    if (!std::filesystem::exists(configFile, ec)) {
        std::string generated = generateSecureToken(32);
        writeFileAtomic(configFile, buildDefaultConfigJsonc(generated));
        if (warningSink) {
            warningSink("已自动生成默认配置与 32 位安全认证密钥: " + configFile.string()
                        + "（请直接打开配置文件查看，密钥不会打印到控制台）");
        }
    }

    std::ifstream ifs(configFile, std::ios::binary);
    if (!ifs.is_open()) {
        throw std::runtime_error("无法读取配置文件: " + configFile.string());
    }
    std::stringstream ss;
    ss << ifs.rdbuf();
    std::string rawText = ss.str();

    nlohmann::json root = nlohmann::json::parse(rawText, nullptr, true, true);
    if (!root.is_object()) {
        throw std::runtime_error("配置文件根节点必须为 JSON 对象");
    }

    BridgeConfig cfg;
    auto const*  serverObj   = getObject(root, "server");
    auto const*  tlsObj      = getObject(root, "tls");
    auto const*  securityObj = getObject(root, "security");
    auto const*  metricsObj  = getObject(root, "metrics");
    auto const*  economyObj  = getObject(root, "economy");

    cfg.bindHost = trimCopy(getString(serverObj, "bind-host", "0.0.0.0"));
    if (cfg.bindHost.empty()) cfg.bindHost = "0.0.0.0";
    cfg.port        = std::clamp(getInt(serverObj, "port", 25580), 1, 65535);
    cfg.displayName = getString(serverObj, "display-name", "我的世界 LeviLamina 服务器");

    cfg.tlsEnabled      = getBool(tlsObj, "enabled", true);
    std::string modeRaw = toLowerCopy(trimCopy(getString(tlsObj, "mode", "auto")));
    cfg.tlsMode         = (modeRaw == "custom") ? "custom" : "auto";
    cfg.tlsAutoCertPath = getString(tlsObj, "auto-cert-path", "certs/hailan-cert.pem");
    cfg.tlsAutoKeyPath  = getString(tlsObj, "auto-key-path", "certs/hailan-key.pem");
    cfg.tlsCertPath     = getString(tlsObj, "cert-path", "certs/fullchain.pem");
    cfg.tlsKeyPath      = getString(tlsObj, "key-path", "certs/privkey.pem");

    std::string primary = trimCopy(getString(securityObj, "token", "CHANGE_ME"));
    if (primary.empty() || iequals(primary, "CHANGE_ME")) {
        primary = generateSecureToken(32);
        if (!root.contains("security") || !root["security"].is_object()) {
            root["security"] = nlohmann::json::object();
        }
        root["security"]["token"] = primary;
        writeFileAtomic(configFile, root.dump(2) + "\n");
        if (warningSink) {
            warningSink("检测到主密钥未设置，已自动生成 32 位认证密钥并写回配置文件（请直接查看配置文件）。");
        }
    }
    cfg.primaryToken = primary;
    cfg.tokens.push_back(TokenEntry{"default-admin", cfg.primaryToken, Role::Admin});

    if (securityObj && securityObj->contains("tokens") && (*securityObj)["tokens"].is_array()) {
        int idx = 1;
        for (auto const& item : (*securityObj)["tokens"]) {
            if (!item.is_object()) continue;
            std::string secret = trimCopy(getString(&item, "token", ""));
            if (secret.empty() || iequals(secret, "CHANGE_ME")) continue;
            if (secret.size() < 8) {
                if (warningSink) {
                    warningSink("security.tokens 中第 " + std::to_string(idx)
                                + " 条密钥长度小于 8 位，已忽略（建议至少 16 位随机密钥）。");
                }
                ++idx;
                continue;
            }
            std::string id = trimCopy(getString(&item, "id", ""));
            if (id.empty()) id = "device-" + std::to_string(idx);
            Role role = RoleHelper::fromString(getString(&item, "role", "viewer"));
            cfg.tokens.push_back(TokenEntry{std::move(id), std::move(secret), role});
            ++idx;
        }
    }

    if (securityObj && securityObj->contains("ip-whitelist") && (*securityObj)["ip-whitelist"].is_array()) {
        for (auto const& ipEl : (*securityObj)["ip-whitelist"]) {
            if (ipEl.is_string()) {
                std::string ip = trimCopy(ipEl.get<std::string>());
                if (!ip.empty()) {
                    cfg.ipWhitelist.insert(std::move(ip));
                }
            }
        }
    }

    cfg.auditLog            = getBool(securityObj, "audit-log", true);
    cfg.pushIntervalSeconds = std::clamp(getInt(metricsObj, "push-interval-seconds", 2), 1, 60);
    cfg.consoleHistorySize  = std::clamp(getInt(metricsObj, "console-history-size", 300), 50, 2000);

    std::string econProv    = toLowerCopy(trimCopy(getString(economyObj, "provider", "auto")));
    if (econProv != "auto" && econProv != "llmoney" && econProv != "scoreboard" && econProv != "none") {
        econProv = "auto";
    }
    cfg.economyProvider         = econProv;
    cfg.economyScoreboard       = trimCopy(getString(economyObj, "scoreboard-objective", "money"));
    cfg.economyCurrencySingular = getString(economyObj, "currency-singular", "金币");
    cfg.economyCurrencyPlural   = getString(economyObj, "currency-plural", "金币");
    cfg.economyTopScanLimit     = std::clamp(getInt(economyObj, "top-scan-limit", 300), 20, 5000);

    return cfg;
}

std::optional<TokenEntry> BridgeConfig::authenticate(std::string_view providedToken) const {
    if (providedToken.empty()) return std::nullopt;
    std::optional<TokenEntry> matched;
    for (auto const& entry : tokens) {
        bool equalLen = (entry.secret.size() == providedToken.size());
        bool same     = false;
        if (equalLen && !entry.secret.empty()) {
            same = (CRYPTO_memcmp(entry.secret.data(), providedToken.data(), entry.secret.size()) == 0);
        }
        if (same && !matched.has_value()) {
            matched = entry;
        }
    }
    return matched;
}

std::vector<std::string> BridgeConfig::getAllSecretTokens() const {
    std::vector<std::string> secrets;
    secrets.reserve(tokens.size());
    for (auto const& entry : tokens) {
        if (entry.secret.size() >= 4) {
            secrets.push_back(entry.secret);
        }
    }
    std::sort(secrets.begin(), secrets.end(), [](std::string const& a, std::string const& b) {
        return a.size() > b.size();
    });
    return secrets;
}

bool BridgeConfig::isLoopbackBind() const {
    std::string h = toLowerCopy(trimCopy(bindHost));
    return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "[::1]";
}

bool BridgeConfig::isIpAllowed(std::string_view remoteIp) const {
    if (ipWhitelist.empty()) return true;
    return !remoteIp.empty() && ipWhitelist.contains(std::string{remoteIp});
}

} // namespace hailan
