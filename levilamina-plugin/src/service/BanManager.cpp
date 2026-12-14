#include "service/BanManager.h"

#include <algorithm>
#include <fstream>

#include "Common.h"

namespace hailan {

BanManager::BanManager(std::filesystem::path banFile) : mBanFile(std::move(banFile)) { load(); }

void BanManager::load() {
    std::lock_guard lock(mMutex);
    mEntries.clear();
    if (mBanFile.empty()) return;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(mBanFile, ec)) return;

    try {
        std::ifstream ifs(mBanFile, std::ios::binary);
        if (!ifs.is_open()) return;
        nlohmann::json root = nlohmann::json::parse(ifs);
        if (!root.is_array()) return;

        int64_t now = nowEpochMs();
        for (auto const& item : root) {
            if (!item.is_object()) continue;
            BanEntry e;
            e.name      = item.value("name", "");
            e.uuid      = item.value("uuid", "");
            e.xuid      = item.value("xuid", "");
            e.reason    = item.value("reason", "");
            e.source    = item.value("source", "HaiLanConnect");
            e.createdAt = item.value("createdAt", 0LL);
            e.expiresAt = item.value("expiresAt", 0LL);
            if (!e.isExpired(now) && (!e.name.empty() || !e.uuid.empty() || !e.xuid.empty())) {
                mEntries.push_back(std::move(e));
            }
        }
    } catch (...) {
        mEntries.clear();
    }
}

void BanManager::saveLocked() const {
    if (mBanFile.empty()) return;
    try {
        if (mBanFile.has_parent_path()) {
            std::error_code ec;
            std::filesystem::create_directories(mBanFile.parent_path(), ec);
        }
        nlohmann::json arr = nlohmann::json::array();
        for (auto const& e : mEntries) {
            arr.push_back({
                {"name",      e.name     },
                {"uuid",      e.uuid     },
                {"xuid",      e.xuid     },
                {"reason",    e.reason   },
                {"source",    e.source   },
                {"createdAt", e.createdAt},
                {"expiresAt", e.expiresAt},
            });
        }
        auto tmpPath = mBanFile;
        tmpPath += ".tmp";
        {
            std::ofstream ofs(tmpPath, std::ios::binary | std::ios::trunc);
            ofs << arr.dump(2);
        }
        std::error_code ec;
        std::filesystem::rename(tmpPath, mBanFile, ec);
        if (ec) {
            std::filesystem::remove(mBanFile, ec);
            std::filesystem::rename(tmpPath, mBanFile, ec);
        }
    } catch (...) {}
}

bool BanManager::pruneExpiredLocked(int64_t nowMs) {
    size_t before = mEntries.size();
    mEntries.erase(
        std::remove_if(mEntries.begin(), mEntries.end(), [nowMs](BanEntry const& e) { return e.isExpired(nowMs); }),
        mEntries.end()
    );
    return mEntries.size() != before;
}

void BanManager::addBan(BanEntry entry) {
    std::lock_guard lock(mMutex);
    int64_t         now = nowEpochMs();
    pruneExpiredLocked(now);
    if (entry.createdAt <= 0) entry.createdAt = now;

    // 替换同一玩家的旧封禁记录
    mEntries.erase(
        std::remove_if(
            mEntries.begin(),
            mEntries.end(),
            [&](BanEntry const& e) {
                if (!entry.uuid.empty() && !e.uuid.empty() && iequals(e.uuid, entry.uuid)) return true;
                if (!entry.xuid.empty() && !e.xuid.empty() && e.xuid == entry.xuid) return true;
                if (!entry.name.empty() && !e.name.empty() && iequals(e.name, entry.name)) return true;
                return false;
            }
        ),
        mEntries.end()
    );
    mEntries.push_back(std::move(entry));
    saveLocked();
}

bool BanManager::removeBan(std::string_view query) {
    std::string trimmed = trimCopy(query);
    if (trimmed.empty()) return false;

    std::lock_guard lock(mMutex);
    size_t          before = mEntries.size();
    mEntries.erase(
        std::remove_if(
            mEntries.begin(),
            mEntries.end(),
            [&](BanEntry const& e) {
                return (!e.name.empty() && iequals(e.name, trimmed))
                    || (!e.uuid.empty() && iequals(e.uuid, trimmed))
                    || (!e.xuid.empty() && e.xuid == trimmed);
            }
        ),
        mEntries.end()
    );
    if (mEntries.size() != before) {
        saveLocked();
        return true;
    }
    return false;
}

std::optional<BanEntry> BanManager::findActiveBan(
    std::string_view uuid,
    std::string_view xuid,
    std::string_view name
) {
    std::lock_guard lock(mMutex);
    int64_t         now = nowEpochMs();
    if (pruneExpiredLocked(now)) {
        saveLocked();
    }
    for (auto const& e : mEntries) {
        if (!uuid.empty() && !e.uuid.empty() && iequals(e.uuid, uuid)) return e;
        if (!xuid.empty() && !e.xuid.empty() && e.xuid == xuid) return e;
        if (!name.empty() && !e.name.empty() && iequals(e.name, name)) return e;
    }
    return std::nullopt;
}

bool BanManager::isBanned(std::string_view uuid, std::string_view xuid, std::string_view name) {
    return findActiveBan(uuid, xuid, name).has_value();
}

std::vector<BanEntry> BanManager::listActiveBans() {
    std::lock_guard lock(mMutex);
    int64_t         now = nowEpochMs();
    if (pruneExpiredLocked(now)) {
        saveLocked();
    }
    return mEntries;
}

} // namespace hailan
