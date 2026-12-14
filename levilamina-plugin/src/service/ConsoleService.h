#pragma once

#include <atomic>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#include "ll/api/event/ListenerBase.h"
#include "nlohmann/json.hpp"

namespace hailan {

struct ConsoleEntry {
    int64_t     id{0};
    int64_t     timestampMs{0};
    std::string level{"INFO"};
    std::string logger{"Server"};
    std::string thread{"main"};
    std::string message;

    nlohmann::json toJson() const {
        return {
            {"id",          id         },
            {"timestampMs", timestampMs},
            {"level",       level      },
            {"logger",      logger     },
            {"thread",      thread     },
            {"message",     message    },
        };
    }
};

class ConsoleService {
public:
    using LiveListener = std::function<void(ConsoleEntry const&)>;

    ConsoleService(int maxHistory, std::vector<std::string> secretTokens);
    ~ConsoleService();

    void setLiveListener(LiveListener listener);
    void start();
    void stop();

    nlohmann::json getHistory(int limit) const;
    bool           dispatchCommand(std::string const& rawCommand, bool auditLog);

    static std::string stripFormatting(std::string_view input);
    std::string        redactSecrets(std::string_view input) const;

private:
    void onConsoleOutput(std::string_view rawChunk);
    void recordLine(std::string_view rawLine);

    size_t                   mMaxHistory;
    std::vector<std::string> mSecretTokens;

    mutable std::mutex       mHistoryMutex;
    std::deque<ConsoleEntry> mHistory;
    std::atomic<int64_t>     mSequence{0};

    std::mutex   mListenerMutex;
    LiveListener mLiveListener;

    ll::event::ListenerPtr mConsoleListener;
};

} // namespace hailan
