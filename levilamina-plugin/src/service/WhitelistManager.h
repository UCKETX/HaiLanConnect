#pragma once

#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "nlohmann/json.hpp"

namespace hailan {

struct WhitelistRecord {
    std::string name;
    std::string xuid;
    std::string uuid;
    bool        ignoresPlayerLimit{false};
};

class WhitelistManager {
public:
    WhitelistManager(std::filesystem::path stateFile, std::filesystem::path allowlistFile = "allowlist.json");

    bool                         isEnabled() const;
    bool                         isEnforced() const;
    std::vector<WhitelistRecord> listEntries() const;

    void updateSettings(std::optional<bool> enabled, std::optional<bool> enforced);
    void addEntry(WhitelistRecord entry);
    bool removeEntry(std::string_view query, std::string& removedNameOut);

    bool isAllowed(std::string_view uuid, std::string_view xuid, std::string_view name, bool isOp) const;

private:
    void loadState();
    void saveStateLocked() const;
    void loadAllowlistLocked() const;
    void saveAllowlistLocked() const;

    std::filesystem::path               mStateFile;
    std::filesystem::path               mAllowlistFile;
    mutable std::mutex                  mMutex;
    bool                                mEnabled{false};
    bool                                mEnforced{false};
    mutable std::vector<WhitelistRecord> mEntries;
};

} // namespace hailan
