#include "service/WhitelistManager.h"

#include <algorithm>
#include <fstream>
#include <sstream>

#include "ll/api/service/Bedrock.h"
#include "mc/server/PropertiesSettings.h"

#include "Common.h"

namespace hailan {

namespace {

void writeAtomicText(std::filesystem::path const& path, std::string const& content) {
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

bool readAllowListFromServerProperties() {
    try {
        std::ifstream ifs("server.properties", std::ios::binary);
        if (!ifs.is_open()) return false;
        std::string line;
        while (std::getline(ifs, line)) {
            std::string trimmed = trimCopy(line);
            if (trimmed.empty() || trimmed.front() == '#') continue;
            size_t eq = trimmed.find('=');
            if (eq == std::string::npos) continue;
            std::string key = toLowerCopy(trimCopy(trimmed.substr(0, eq)));
            std::string val = toLowerCopy(trimCopy(trimmed.substr(eq + 1)));
            if (key == "allow-list" || key == "white-list") {
                return val == "true";
            }
        }
    } catch (...) {}
    return false;
}

} // namespace

WhitelistManager::WhitelistManager(std::filesystem::path stateFile, std::filesystem::path allowlistFile)
: mStateFile(std::move(stateFile)),
  mAllowlistFile(std::move(allowlistFile)) {
    loadState();
    std::lock_guard lock(mMutex);
    loadAllowlistLocked();
}

void WhitelistManager::loadState() {
    std::lock_guard lock(mMutex);
    mEnabled  = readAllowListFromServerProperties();
    mEnforced = false;

    if (mStateFile.empty()) return;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(mStateFile, ec)) return;
    try {
        std::ifstream ifs(mStateFile, std::ios::binary);
        if (!ifs.is_open()) return;
        nlohmann::json root = nlohmann::json::parse(ifs);
        if (root.is_object()) {
            mEnabled  = root.value("enabled", mEnabled);
            mEnforced = root.value("enforced", false);
        }
    } catch (...) {}
}

void WhitelistManager::saveStateLocked() const {
    if (mStateFile.empty()) return;
    try {
        nlohmann::json root = {
            {"enabled",  mEnabled },
            {"enforced", mEnforced},
        };
        writeAtomicText(mStateFile, root.dump(2) + "\n");
    } catch (...) {}
}

void WhitelistManager::loadAllowlistLocked() const {
    mEntries.clear();
    if (mAllowlistFile.empty()) return;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(mAllowlistFile, ec)) return;

    try {
        std::ifstream ifs(mAllowlistFile, std::ios::binary);
        if (!ifs.is_open()) return;
        nlohmann::json root = nlohmann::json::parse(ifs);
        if (!root.is_array()) return;

        for (auto const& item : root) {
            if (!item.is_object()) continue;
            WhitelistRecord rec;
            rec.name               = trimCopy(item.value("name", ""));
            rec.xuid               = trimCopy(item.value("xuid", ""));
            rec.uuid               = trimCopy(item.value("uuid", ""));
            rec.ignoresPlayerLimit = item.value("ignoresPlayerLimit", false);
            if (!rec.name.empty() || !rec.xuid.empty() || !rec.uuid.empty()) {
                mEntries.push_back(std::move(rec));
            }
        }
    } catch (...) {
        mEntries.clear();
    }
}

void WhitelistManager::saveAllowlistLocked() const {
    if (mAllowlistFile.empty()) return;
    nlohmann::json arr = nlohmann::json::array();
    for (auto const& e : mEntries) {
        nlohmann::json obj = {
            {"ignoresPlayerLimit", e.ignoresPlayerLimit},
            {"name",               e.name              },
        };
        if (!e.xuid.empty()) obj["xuid"] = e.xuid;
        if (!e.uuid.empty()) obj["uuid"] = e.uuid;
        arr.push_back(std::move(obj));
    }
    writeAtomicText(mAllowlistFile, arr.dump(2) + "\n");
}

bool WhitelistManager::isEnabled() const {
    std::lock_guard lock(mMutex);
    return mEnabled;
}

bool WhitelistManager::isEnforced() const {
    std::lock_guard lock(mMutex);
    return mEnforced;
}

std::vector<WhitelistRecord> WhitelistManager::listEntries() const {
    std::lock_guard lock(mMutex);
    loadAllowlistLocked();
    return mEntries;
}

void WhitelistManager::updateSettings(std::optional<bool> enabled, std::optional<bool> enforced) {
    std::lock_guard lock(mMutex);
    if (enabled.has_value()) mEnabled = *enabled;
    if (enforced.has_value()) mEnforced = *enforced;
    saveStateLocked();
}

void WhitelistManager::addEntry(WhitelistRecord entry) {
    std::lock_guard lock(mMutex);
    loadAllowlistLocked();

    auto it = std::find_if(mEntries.begin(), mEntries.end(), [&](WhitelistRecord const& e) {
        if (!entry.xuid.empty() && !e.xuid.empty() && e.xuid == entry.xuid) return true;
        if (!entry.uuid.empty() && !e.uuid.empty() && iequals(e.uuid, entry.uuid)) return true;
        if (!entry.name.empty() && !e.name.empty() && iequals(e.name, entry.name)) return true;
        return false;
    });
    if (it != mEntries.end()) {
        if (!entry.name.empty()) it->name = entry.name;
        if (!entry.xuid.empty()) it->xuid = entry.xuid;
        if (!entry.uuid.empty()) it->uuid = entry.uuid;
    } else {
        mEntries.push_back(std::move(entry));
    }
    saveAllowlistLocked();
}

bool WhitelistManager::removeEntry(std::string_view query, std::string& removedNameOut) {
    std::string trimmed = trimCopy(query);
    if (trimmed.empty()) return false;

    std::lock_guard lock(mMutex);
    loadAllowlistLocked();

    auto it = std::find_if(mEntries.begin(), mEntries.end(), [&](WhitelistRecord const& e) {
        return (!e.name.empty() && iequals(e.name, trimmed))
            || (!e.xuid.empty() && e.xuid == trimmed)
            || (!e.uuid.empty() && iequals(e.uuid, trimmed));
    });
    if (it == mEntries.end()) {
        return false;
    }
    removedNameOut = !it->name.empty() ? it->name : trimmed;
    mEntries.erase(it);
    saveAllowlistLocked();
    return true;
}

bool WhitelistManager::isAllowed(
    std::string_view uuid,
    std::string_view xuid,
    std::string_view name,
    bool             isOp
) const {
    std::lock_guard lock(mMutex);
    if (!mEnabled || isOp) return true;
    loadAllowlistLocked();

    for (auto const& e : mEntries) {
        if (!xuid.empty() && !e.xuid.empty() && e.xuid == xuid) return true;
        if (!uuid.empty() && !e.uuid.empty() && iequals(e.uuid, uuid)) return true;
        if (!name.empty() && !e.name.empty() && iequals(e.name, name)) return true;
    }
    return false;
}

} // namespace hailan
