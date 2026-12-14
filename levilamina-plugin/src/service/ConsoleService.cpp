#include "service/ConsoleService.h"

#include <algorithm>
#include <memory>
#include <sstream>

#include "ll/api/event/EventBus.h"
#include "ll/api/event/io/ConsoleOutputEvent.h"
#include "ll/api/service/Bedrock.h"
#include "mc/deps/core/utility/MCRESULT.h"
#include "mc/server/commands/CommandContext.h"
#include "mc/server/commands/CommandPermissionLevel.h"
#include "mc/server/commands/CurrentCmdVersion.h"
#include "mc/server/commands/MinecraftCommands.h"
#include "mc/server/commands/ServerCommandOrigin.h"
#include "mc/world/Minecraft.h"
#include "mc/world/level/Level.h"
#include "mc/world/level/dimension/DimensionType.h"

#include "Common.h"
#include "Entry.h"

namespace hailan {

namespace {

void parseLevelAndLogger(std::string_view line, std::string& outLevel, std::string& outLogger) {
    outLevel  = "INFO";
    outLogger = "Server";

    if (line.find("FATAL") != std::string_view::npos) {
        outLevel = "FATAL";
    } else if (line.find("ERROR") != std::string_view::npos || line.find(" ERR ") != std::string_view::npos) {
        outLevel = "ERROR";
    } else if (line.find("WARN") != std::string_view::npos) {
        outLevel = "WARN";
    } else if (line.find("DEBUG") != std::string_view::npos) {
        outLevel = "DEBUG";
    }

    // 提取形如 "12:00:00 INFO [ModName] ..." 中的模块名
    size_t openBracket = line.find('[');
    if (openBracket != std::string_view::npos) {
        size_t closeBracket = line.find(']', openBracket + 1);
        if (closeBracket != std::string_view::npos && closeBracket > openBracket + 1
            && (closeBracket - openBracket - 1) <= 40) {
            std::string candidate = trimCopy(line.substr(openBracket + 1, closeBracket - openBracket - 1));
            if (!candidate.empty()) {
                outLogger = std::move(candidate);
            }
        }
    }
}

} // namespace

ConsoleService::ConsoleService(int maxHistory, std::vector<std::string> secretTokens)
: mMaxHistory(static_cast<size_t>(std::max(50, maxHistory))),
  mSecretTokens(std::move(secretTokens)) {
    std::sort(mSecretTokens.begin(), mSecretTokens.end(), [](std::string const& a, std::string const& b) {
        return a.size() > b.size();
    });
}

ConsoleService::~ConsoleService() { stop(); }

void ConsoleService::setLiveListener(LiveListener listener) {
    std::lock_guard lock(mListenerMutex);
    mLiveListener = std::move(listener);
}

void ConsoleService::start() {
    if (mConsoleListener) return;
    auto& bus        = ll::event::EventBus::getInstance();
    mConsoleListener = bus.emplaceListener<ll::event::ConsoleOutputtedEvent>(
        [this](ll::event::ConsoleOutputtedEvent& ev) {
            if (!ev.isCancelled()) {
                onConsoleOutput(ev.message());
            }
        },
        ll::event::EventPriority::Monitor
    );
}

void ConsoleService::stop() {
    if (mConsoleListener) {
        ll::event::EventBus::getInstance().removeListener(mConsoleListener);
        mConsoleListener.reset();
    }
}

void ConsoleService::onConsoleOutput(std::string_view rawChunk) {
    if (rawChunk.empty()) return;
    size_t start = 0;
    while (start < rawChunk.size()) {
        size_t nl = rawChunk.find('\n', start);
        if (nl == std::string_view::npos) {
            recordLine(rawChunk.substr(start));
            break;
        }
        recordLine(rawChunk.substr(start, nl - start));
        start = nl + 1;
    }
}

void ConsoleService::recordLine(std::string_view rawLine) {
    std::string cleaned = stripFormatting(rawLine);
    while (!cleaned.empty() && (cleaned.back() == '\r' || cleaned.back() == '\n')) {
        cleaned.pop_back();
    }
    if (cleaned.empty()) return;

    cleaned = redactSecrets(cleaned);

    std::string level;
    std::string logger;
    parseLevelAndLogger(cleaned, level, logger);

    ConsoleEntry entry;
    entry.id          = mSequence.fetch_add(1, std::memory_order_relaxed) + 1;
    entry.timestampMs = nowEpochMs();
    entry.level       = std::move(level);
    entry.logger      = std::move(logger);
    entry.thread      = "Server";
    entry.message     = std::move(cleaned);

    {
        std::lock_guard lock(mHistoryMutex);
        mHistory.push_back(entry);
        while (mHistory.size() > mMaxHistory) {
            mHistory.pop_front();
        }
    }

    LiveListener listenerCopy;
    {
        std::lock_guard lock(mListenerMutex);
        listenerCopy = mLiveListener;
    }
    if (listenerCopy) {
        try {
            listenerCopy(entry);
        } catch (...) {
            // 回调内严禁再次写日志，防止递归
        }
    }
}

nlohmann::json ConsoleService::getHistory(int limit) const {
    size_t clamped = static_cast<size_t>(std::clamp(limit, 1, static_cast<int>(mMaxHistory)));
    nlohmann::json arr = nlohmann::json::array();

    std::lock_guard lock(mHistoryMutex);
    size_t          total = mHistory.size();
    size_t          start = total > clamped ? (total - clamped) : 0;
    for (size_t i = start; i < total; ++i) {
        arr.push_back(mHistory[i].toJson());
    }
    return arr;
}

bool ConsoleService::dispatchCommand(std::string const& rawCommand, bool auditLog) {
    std::string cmd = trimCopy(rawCommand);
    if (!cmd.empty() && cmd.front() == '/') {
        cmd = trimCopy(cmd.substr(1));
    }
    if (cmd.empty()) {
        throw BadRequestError("指令不能为空");
    }

    std::string redacted = redactSecrets(cmd);
    return callOnMainThread([cmd = std::move(cmd), redacted = std::move(redacted), auditLog]() -> bool {
        auto mc    = ll::service::getMinecraft();
        auto level = ll::service::getLevel();
        if (!mc || !level || !mc->mCommands) {
            throw ServiceUnavailableError("Minecraft 命令系统尚未就绪");
        }
        if (auditLog) {
            Entry::getInstance().getSelf().getLogger().info("[Console] 执行指令: /{}", redacted);
        }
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
    });
}

std::string ConsoleService::stripFormatting(std::string_view input) {
    std::string out;
    out.reserve(input.size());
    size_t i = 0;
    while (i < input.size()) {
        unsigned char c = static_cast<unsigned char>(input[i]);
        // 剥离 ANSI CSI 转义序列 \x1B[...m
        if (c == 0x1B && i + 1 < input.size() && input[i + 1] == '[') {
            i += 2;
            while (i < input.size()) {
                unsigned char ch = static_cast<unsigned char>(input[i]);
                ++i;
                if (ch >= 0x40 && ch <= 0x7E) break;
            }
            continue;
        }
        // 剥离 UTF-8 编码的 Minecraft 颜色码 §x (0xC2 0xA7 + 1 char)
        if (c == 0xC2 && i + 1 < input.size() && static_cast<unsigned char>(input[i + 1]) == 0xA7) {
            i += 2;
            if (i < input.size()) ++i;
            continue;
        }
        out.push_back(input[i]);
        ++i;
    }
    return out;
}

std::string ConsoleService::redactSecrets(std::string_view input) const {
    if (input.empty() || mSecretTokens.empty()) {
        return std::string(input);
    }
    std::string out(input);
    for (auto const& secret : mSecretTokens) {
        if (secret.size() < 4) continue;
        size_t pos = 0;
        while ((pos = out.find(secret, pos)) != std::string::npos) {
            out.replace(pos, secret.size(), "***[REDACTED]***");
            pos += 16;
        }
    }
    return out;
}

} // namespace hailan
