#pragma once

#include <cstdint>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "nlohmann/json.hpp"

namespace hailan {

struct BanEntry {
    std::string name;
    std::string uuid;
    std::string xuid;
    std::string reason;
    std::string source{"HaiLanConnect"};
    int64_t     createdAt{0};
    int64_t     expiresAt{0}; // 0 表示永久封禁

    bool isExpired(int64_t nowMs) const noexcept { return expiresAt > 0 && nowMs >= expiresAt; }

    nlohmann::json toJson() const {
        return {
            {"name",      name           },
            {"uuid",      uuid           },
            {"reason",    reason         },
            {"source",    source         },
            {"provider",  "HaiLanConnect"},
            {"createdAt", createdAt      },
            {"expiresAt", expiresAt      },
        };
    }
};

class BanManager {
public:
    explicit BanManager(std::filesystem::path banFile);

    void addBan(BanEntry entry);
    bool removeBan(std::string_view query);

    std::optional<BanEntry> findActiveBan(
        std::string_view uuid,
        std::string_view xuid,
        std::string_view name
    );

    bool                  isBanned(std::string_view uuid, std::string_view xuid, std::string_view name);
    std::vector<BanEntry> listActiveBans();

private:
    void load();
    void saveLocked() const;
    bool pruneExpiredLocked(int64_t nowMs);

    std::filesystem::path mBanFile;
    mutable std::mutex    mMutex;
    std::vector<BanEntry> mEntries;
};

} // namespace hailan
