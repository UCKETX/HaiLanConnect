#include "service/SystemMetricsService.h"

#include <algorithm>
#include <chrono>
#include <ctime>
#include <fstream>
#include <sstream>
#include <vector>

#include <windows.h>
#include <psapi.h>
#include <tlhelp32.h>

#include "ll/api/Versions.h"
#include "ll/api/memory/Hook.h"
#include "ll/api/service/Bedrock.h"
#include "mc/network/ServerNetworkHandler.h"
#include "mc/server/PropertiesSettings.h"
#include "mc/world/level/Level.h"
#include "mc/world/level/chunk/ChunkSource.h"
#include "mc/world/level/dimension/Dimension.h"

#include "Common.h"
#include "service/EconomyService.h"

namespace hailan {

namespace {

constexpr size_t  kMaxTickSamples = 18500; // 覆盖 15 分钟 20TPS 窗口并留出追帧余量
constexpr int64_t kNsPerSec       = 1'000'000'000LL;
constexpr int64_t kMaxTickUs      = 60'000'000LL;
constexpr double  kMaxTps         = 20.0;

struct TickSample {
    int64_t  endNs{0};
    uint32_t durationUs{0};
};

std::mutex                          gTickMutex;
std::array<TickSample, kMaxTickSamples> gTickSamples{};
size_t                              gTickWriteIdx{0};
size_t                              gTickCount{0};
int64_t                             gFirstTickNs{0};
std::atomic<bool>                   gTickHookInstalled{false};

void recordTickSample(int64_t endNs, uint32_t durationUs) noexcept {
    std::lock_guard lock(gTickMutex);
    if (gFirstTickNs == 0) {
        gFirstTickNs = endNs;
    }
    gTickSamples[gTickWriteIdx] = TickSample{endNs, durationUs};
    gTickWriteIdx               = (gTickWriteIdx + 1) % kMaxTickSamples;
    if (gTickCount < kMaxTickSamples) {
        ++gTickCount;
    }
}

struct TickStats {
    double tps1m{20.0};
    double tps5m{20.0};
    double tps15m{20.0};
    double mspt{0.0};
};

double calcWindowTps(size_t ticks, int64_t windowNs, int64_t uptimeNs) noexcept {
    if (uptimeNs < kNsPerSec / 4) return kMaxTps;
    int64_t effectiveNs = std::min(windowNs, uptimeNs);
    double  sec         = static_cast<double>(effectiveNs) / static_cast<double>(kNsPerSec);
    if (sec <= 0.0) return kMaxTps;
    return std::min(kMaxTps, static_cast<double>(ticks) / sec);
}

TickStats computeTickStats() {
    std::vector<TickSample> snap;
    int64_t                 firstNs = 0;
    int64_t const           nowNs   = nowSteadyNs();

    {
        std::lock_guard lock(gTickMutex);
        firstNs = gFirstTickNs;
        snap.reserve(gTickCount);
        size_t startIdx = (gTickCount == kMaxTickSamples) ? gTickWriteIdx : 0;
        for (size_t i = 0; i < gTickCount; ++i) {
            snap.push_back(gTickSamples[(startIdx + i) % kMaxTickSamples]);
        }
    }

    if (snap.empty()) {
        return TickStats{};
    }

    int64_t const uptimeNs = (firstNs > 0 && nowNs > firstNs) ? (nowNs - firstNs) : 0;
    int64_t const cut5s    = nowNs - 5LL * kNsPerSec;
    int64_t const cut1m    = nowNs - 60LL * kNsPerSec;
    int64_t const cut5m    = nowNs - 300LL * kNsPerSec;
    int64_t const cut15m   = nowNs - 900LL * kNsPerSec;

    size_t   cnt5s = 0, cnt1m = 0, cnt5m = 0, cnt15m = 0;
    uint64_t sumUs5s = 0;
    uint64_t sumUs1m = 0;

    for (auto const& s : snap) {
        if (s.endNs >= cut15m) ++cnt15m;
        if (s.endNs >= cut5m) ++cnt5m;
        if (s.endNs >= cut1m) {
            ++cnt1m;
            sumUs1m += s.durationUs;
        }
        if (s.endNs >= cut5s) {
            ++cnt5s;
            sumUs5s += s.durationUs;
        }
    }

    double mspt = 0.0;
    if (cnt5s > 0) {
        mspt = static_cast<double>(sumUs5s) / static_cast<double>(cnt5s) / 1000.0;
    } else if (cnt1m > 0) {
        mspt = static_cast<double>(sumUs1m) / static_cast<double>(cnt1m) / 1000.0;
    } else {
        mspt = static_cast<double>(snap.back().durationUs) / 1000.0;
    }

    return TickStats{
        round2(calcWindowTps(cnt1m, 60LL * kNsPerSec, uptimeNs)),
        round2(calcWindowTps(cnt5m, 300LL * kNsPerSec, uptimeNs)),
        round2(calcWindowTps(cnt15m, 900LL * kNsPerSec, uptimeNs)),
        round2(mspt),
    };
}

// 挂钩 Level::$tick 包裹完整游戏刻以采集精确 MSPT 与 TPS
LL_TYPE_INSTANCE_HOOK(
    HaiLanLevelTickHook,
    ll::memory::HookPriority::Highest,
    Level,
    &Level::$tick,
    void
) {
    auto const start = std::chrono::steady_clock::now();
    origin();
    auto const end   = std::chrono::steady_clock::now();
    auto const durUs = std::chrono::duration_cast<std::chrono::microseconds>(end - start).count();
    auto const endNs = std::chrono::duration_cast<std::chrono::nanoseconds>(end.time_since_epoch()).count();
    recordTickSample(endNs, durUs > 0 ? static_cast<uint32_t>(std::min<int64_t>(durUs, kMaxTickUs)) : 0u);
}

uint64_t fileTimeToU64(FILETIME const& ft) noexcept {
    ULARGE_INTEGER uli{};
    uli.LowPart  = ft.dwLowDateTime;
    uli.HighPart = ft.dwHighDateTime;
    return uli.QuadPart;
}

std::string queryHostname() {
    char  buf[256]{};
    DWORD len = sizeof(buf);
    if (GetComputerNameExA(ComputerNameDnsHostname, buf, &len) && len > 0) {
        return std::string(buf, len);
    }
    return "windows-node";
}

std::string queryOsName() {
    using RtlGetVersionFn = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);
    HMODULE ntdll         = GetModuleHandleW(L"ntdll.dll");
    if (ntdll) {
        auto fn = reinterpret_cast<RtlGetVersionFn>(GetProcAddress(ntdll, "RtlGetVersion"));
        if (fn) {
            RTL_OSVERSIONINFOW rovi{};
            rovi.dwOSVersionInfoSize = sizeof(rovi);
            if (fn(&rovi) == 0) {
                return "Windows " + std::to_string(rovi.dwMajorVersion) + "." + std::to_string(rovi.dwMinorVersion)
                     + " (Build " + std::to_string(rovi.dwBuildNumber) + ")";
            }
        }
    }
    return "Windows x64";
}

int queryCurrentProcessThreadCount() {
    DWORD  pid  = GetCurrentProcessId();
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snap == INVALID_HANDLE_VALUE) return 0;
    int           count = 0;
    THREADENTRY32 te{};
    te.dwSize = sizeof(te);
    if (Thread32First(snap, &te)) {
        do {
            if (te.th32OwnerProcessID == pid) {
                ++count;
            }
        } while (Thread32Next(snap, &te));
    }
    CloseHandle(snap);
    return count;
}

} // namespace

void SystemMetricsService::WeeklyBucket::record(int64_t nowMs, double cpu, int players, double intensity) {
    if (lastUpdatedMs > 0 && (nowMs - lastUpdatedMs) > kBucketTtlMs) {
        samples      = 0;
        cpuSum       = 0.0;
        intensitySum = 0.0;
        peakPlayers  = 0;
    }
    lastUpdatedMs = nowMs;
    ++samples;
    cpuSum += cpu;
    intensitySum += intensity;
    if (players > peakPlayers) {
        peakPlayers = players;
    }
}

void SystemMetricsService::WeeklyBucket::restore(
    int64_t updatedMs,
    int     sampleCount,
    double  cpu,
    double  intensity,
    int     peak
) {
    lastUpdatedMs = updatedMs;
    samples       = std::max(0, sampleCount);
    cpuSum        = std::max(0.0, cpu);
    intensitySum  = std::max(0.0, intensity);
    peakPlayers   = std::max(0, peak);
}

void SystemMetricsService::installTickHook() {
    if (!gTickHookInstalled.exchange(true)) {
        HaiLanLevelTickHook::hook();
    }
}

void SystemMetricsService::uninstallTickHook() {
    if (gTickHookInstalled.exchange(false)) {
        HaiLanLevelTickHook::unhook();
    }
}

SystemMetricsService::SystemMetricsService(std::filesystem::path heatmapCacheFile)
: mHeatmapCacheFile(std::move(heatmapCacheFile)),
  mHostname(queryHostname()),
  mOsName(queryOsName()),
  mStartedAtEpochMs(nowEpochMs()) {
    SYSTEM_INFO sysInfo{};
    GetSystemInfo(&sysInfo);
    mCpuCores = std::max(1, static_cast<int>(sysInfo.dwNumberOfProcessors));

    loadHeatmapCache();
    // 预热一次系统与进程 CPU 基线
    sampleSystemCpuPercent();
    sampleProcessCpuPercent();
}

SystemMetricsService::~SystemMetricsService() { saveHeatmapCache(); }

void SystemMetricsService::sampleMainThread() {
    ServerSnapshot snap;
    auto           gameVer   = ll::getGameVersion().to_string();
    auto           loaderVer = ll::getLoaderVersion().to_string();
    snap.version             = "Bedrock " + gameVer + " (LeviLamina " + loaderVer + ")";
    snap.loaderVersion       = "LeviLamina " + loaderVer;

    if (auto props = ll::service::getPropertiesSettings()) {
        snap.motd       = *props->mServerName;
        snap.port       = static_cast<int>(props->mServerPort);
        snap.maxPlayers = static_cast<int>(props->mMaxPlayers);
    }

    if (auto level = ll::service::getLevel()) {
        int online = 0;
        level->forEachPlayer([&](Player&) -> bool {
            ++online;
            return true;
        });
        snap.onlinePlayers = online;

        int worlds = 0;
        int chunks = 0;
        level->forEachDimension([&](Dimension& dim) -> bool {
            ++worlds;
            if (dim.mChunkSource) {
                auto const& storage = dim.mChunkSource->getStorage();
                for (auto const& [pos, weakChunk] : storage) {
                    if (!weakChunk.expired()) {
                        ++chunks;
                    }
                }
            }
            return true;
        });
        snap.worldsCount  = worlds;
        snap.loadedChunks = chunks;

        auto actors        = level->getRuntimeActorList();
        snap.totalEntities = static_cast<int>(actors.size());
    }

    TickStats ts = computeTickStats();
    snap.tps1m   = ts.tps1m;
    snap.tps5m   = ts.tps5m;
    snap.tps15m  = ts.tps15m;
    snap.mspt    = ts.mspt;

    std::lock_guard lock(mSnapshotMutex);
    mSnapshot = std::move(snap);
}

void SystemMetricsService::sampleAsyncSystemMetrics() {
    double  cpu    = sampleSystemCpuPercent();
    MemInfo mem    = readMemoryInfo();
    double  ramPct = mem.totalBytes > 0
                       ? clampPercent(static_cast<double>(mem.usedBytes) * 100.0 / static_cast<double>(mem.totalBytes))
                       : 0.0;

    ServerSnapshot snap;
    {
        std::lock_guard lock(mSnapshotMutex);
        snap = mSnapshot;
    }

    int64_t now       = nowEpochMs();
    double  loadScore = computeCompositeIntensity(cpu, ramPct, snap.tps1m, snap.mspt, snap.onlinePlayers, snap.maxPlayers);

    bool shouldPersist = false;
    {
        std::lock_guard lock(mHeatmapMutex);
        if (now - mLastRecordedEpochMs < 900 && !mRecentHeatmap.empty()) {
            return;
        }
        mLastRecordedEpochMs = now;
        if (mRecentHeatmap.size() >= kRecentCapacity) {
            mRecentHeatmap.pop_front();
        }
        mRecentHeatmap.push_back(RecentHeatmapPoint{
            now,
            round2(cpu),
            round2(ramPct),
            snap.tps1m,
            snap.onlinePlayers,
            round2(loadScore),
        });

        std::time_t tt = static_cast<std::time_t>(now / 1000);
        std::tm     localTm{};
        localtime_s(&localTm, &tt);
        // tm_wday: 0=周日..6=周六，转换为 0=周一..6=周日
        int dayIdx  = (localTm.tm_wday + 6) % 7;
        int slotIdx = std::min(kWeeklyCols - 1, std::max(0, localTm.tm_hour / 2));
        mWeeklyBuckets[static_cast<size_t>(dayIdx * kWeeklyCols + slotIdx)].record(now, cpu, snap.onlinePlayers, loadScore);

        if (!mHeatmapCacheFile.empty() && (now - mLastPersistedEpochMs) >= kPersistIntervalMs) {
            mLastPersistedEpochMs = now;
            shouldPersist         = true;
        }
    }

    if (shouldPersist) {
        saveHeatmapCache();
    }
}

void SystemMetricsService::loadHeatmapCache() {
    if (mHeatmapCacheFile.empty()) return;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(mHeatmapCacheFile, ec)) return;

    try {
        std::ifstream ifs(mHeatmapCacheFile, std::ios::binary);
        if (!ifs.is_open()) return;
        nlohmann::json root = nlohmann::json::parse(ifs);
        if (!root.is_object() || !root.contains("weekly") || !root["weekly"].is_array()) return;

        int64_t now = nowEpochMs();
        auto const& arr = root["weekly"];
        std::lock_guard lock(mHeatmapMutex);
        size_t count = std::min(arr.size(), mWeeklyBuckets.size());
        for (size_t i = 0; i < count; ++i) {
            if (!arr[i].is_object()) continue;
            int64_t updated = arr[i].value("u", 0LL);
            int     samples = arr[i].value("n", 0);
            if (updated <= 0 || samples <= 0 || (now - updated) > kBucketTtlMs) continue;
            double cpuSum       = arr[i].value("c", 0.0);
            double intensitySum = arr[i].value("i", 0.0);
            int    peakPlayers  = arr[i].value("p", 0);
            mWeeklyBuckets[i].restore(updated, samples, cpuSum, intensitySum, peakPlayers);
        }
        mLastPersistedEpochMs = now;
    } catch (...) {
        // 损坏的缓存文件忽略，运行时自动重建
    }
}

void SystemMetricsService::saveHeatmapCache() {
    if (mHeatmapCacheFile.empty()) return;

    nlohmann::json weeklyArr = nlohmann::json::array();
    int64_t const  now       = nowEpochMs();
    {
        std::lock_guard lock(mHeatmapMutex);
        for (auto const& b : mWeeklyBuckets) {
            if (b.samples > 0 && b.lastUpdatedMs > 0 && (now - b.lastUpdatedMs) <= kBucketTtlMs) {
                weeklyArr.push_back({
                    {"u", b.lastUpdatedMs        },
                    {"n", b.samples              },
                    {"c", round2(b.cpuSum)       },
                    {"i", round2(b.intensitySum) },
                    {"p", b.peakPlayers          },
                });
            } else {
                weeklyArr.push_back({
                    {"u", 0LL},
                    {"n", 0  },
                });
            }
        }
    }

    std::lock_guard persistLock(mPersistMutex);
    try {
        if (mHeatmapCacheFile.has_parent_path()) {
            std::error_code ec;
            std::filesystem::create_directories(mHeatmapCacheFile.parent_path(), ec);
        }
        nlohmann::json payload = {
            {"version", 1        },
            {"savedAt", now      },
            {"weekly",  weeklyArr},
        };
        auto tmpPath = mHeatmapCacheFile;
        tmpPath += ".tmp";
        {
            std::ofstream ofs(tmpPath, std::ios::binary | std::ios::trunc);
            ofs << payload.dump();
        }
        std::error_code ec;
        std::filesystem::rename(tmpPath, mHeatmapCacheFile, ec);
        if (ec) {
            std::filesystem::remove(mHeatmapCacheFile, ec);
            std::filesystem::rename(tmpPath, mHeatmapCacheFile, ec);
        }
    } catch (...) {
        // 缓存写入尽力而为，不影响主流程
    }
}

nlohmann::json SystemMetricsService::buildOverview(
    BridgeConfig const&   config,
    EconomyService const& economyService
) {
    ServerSnapshot snap;
    {
        std::lock_guard lock(mSnapshotMutex);
        snap = mSnapshot;
    }

    int64_t now      = nowEpochMs();
    int64_t uptimeMs = std::max<int64_t>(0, now - mStartedAtEpochMs);

    nlohmann::json serverObj = {
        {"name",             config.displayName  },
        {"version",          snap.version        },
        {"bukkitVersion",    snap.loaderVersion  },
        {"motd",             snap.motd           },
        {"port",             snap.port           },
        {"onlinePlayers",    snap.onlinePlayers  },
        {"maxPlayers",       snap.maxPlayers     },
        {"tps1m",            snap.tps1m          },
        {"tps5m",            snap.tps5m          },
        {"tps15m",           snap.tps15m         },
        {"mspt",             snap.mspt           },
        {"uptimeMs",         uptimeMs            },
        {"startedAtEpochMs", mStartedAtEpochMs   },
        {"worldsCount",      snap.worldsCount    },
        {"loadedChunks",     snap.loadedChunks   },
        {"totalEntities",    snap.totalEntities  },
    };

    nlohmann::json integrations = {
        {"vaultAvailable",     economyService.isAvailable()        },
        {"economyProvider",    economyService.getProviderName()    },
        {"currencySingular",   economyService.getCurrencySingular()},
        {"currencyPlural",     economyService.getCurrencyPlural()  },
        {"luckPermsAvailable", false                               },
        {"banProvider",        "HaiLanConnect"                     },
    };

    return {
        {"timestampMs",  now                  },
        {"server",       serverObj            },
        {"vps",          buildVpsMetrics()    },
        {"jvm",          buildProcessMetrics()},
        {"integrations", integrations         },
        {"heatmap",      buildHeatmapPayload()},
    };
}

nlohmann::json SystemMetricsService::buildVpsMetrics() {
    double  sysCpu  = sampleSystemCpuPercent();
    double  procCpu = sampleProcessCpuPercent();
    MemInfo mem     = readMemoryInfo();
    double  ramPct  = mem.totalBytes > 0
                        ? round2(static_cast<double>(mem.usedBytes) * 100.0 / static_cast<double>(mem.totalBytes))
                        : 0.0;
    int64_t vpsUptimeMs = static_cast<int64_t>(GetTickCount64());

    return {
        {"osName",               mOsName              },
        {"osArch",               "amd64"              },
        {"hostname",             mHostname            },
        {"cpuCores",             mCpuCores            },
        {"systemCpuPercent",     round2(sysCpu)       },
        {"processCpuPercent",    round2(procCpu)      },
        {"loadAvg1m",            0.0                  },
        {"loadAvg5m",            0.0                  },
        {"loadAvg15m",           0.0                  },
        {"totalMemoryBytes",     mem.totalBytes       },
        {"usedMemoryBytes",      mem.usedBytes        },
        {"availableMemoryBytes", mem.availableBytes   },
        {"memoryUsagePercent",   ramPct               },
        {"swapTotalBytes",       mem.swapTotalBytes   },
        {"swapUsedBytes",        mem.swapUsedBytes    },
        {"vpsUptimeMs",          vpsUptimeMs          },
    };
}

nlohmann::json SystemMetricsService::buildProcessMetrics() const {
    PROCESS_MEMORY_COUNTERS_EX pmc{};
    pmc.cb = sizeof(pmc);
    int64_t workingSet   = 0;
    int64_t privateBytes = 0;
    if (GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&pmc), sizeof(pmc))) {
        workingSet   = static_cast<int64_t>(pmc.WorkingSetSize);
        privateBytes = static_cast<int64_t>(pmc.PrivateUsage);
    }

    MemInfo mem = readMemoryInfo();
    int64_t maxBytes = mem.totalBytes > 0 ? mem.totalBytes : std::max<int64_t>(workingSet, 1);
    double  usagePct = maxBytes > 0 ? round2(static_cast<double>(workingSet) * 100.0 / static_cast<double>(maxBytes)) : 0.0;

    return {
        {"heapUsedBytes",      workingSet                      },
        {"heapCommittedBytes", privateBytes                    },
        {"heapMaxBytes",       maxBytes                        },
        {"heapUsagePercent",   usagePct                        },
        {"javaVersion",        "Native C++20 (LeviLamina)"     },
        {"threadCount",        queryCurrentProcessThreadCount()},
    };
}

nlohmann::json SystemMetricsService::buildHeatmapPayload() {
    nlohmann::json recentArr     = nlohmann::json::array();
    nlohmann::json weeklyArr     = nlohmann::json::array();
    int64_t const  now           = nowEpochMs();
    int64_t const  staleCutoffMs = 7LL * 24LL * 3600LL * 1000LL;

    std::lock_guard lock(mHeatmapMutex);
    for (auto const& p : mRecentHeatmap) {
        recentArr.push_back({
            {"ts",        p.timestampMs  },
            {"cpu",       p.cpuPercent   },
            {"ram",       p.ramPercent   },
            {"tps",       p.tps1m        },
            {"players",   p.onlinePlayers},
            {"intensity", p.intensity    },
        });
    }
    for (int day = 0; day < kWeeklyRows; ++day) {
        for (int slot = 0; slot < kWeeklyCols; ++slot) {
            auto const& b     = mWeeklyBuckets[static_cast<size_t>(day * kWeeklyCols + slot)];
            bool        stale = b.lastUpdatedMs > 0 && (now - b.lastUpdatedMs) > staleCutoffMs;
            weeklyArr.push_back({
                {"day",         day                                                         },
                {"slot",        slot                                                        },
                {"intensity",   (stale || b.samples == 0) ? 0.0 : round2(b.avgIntensity())  },
                {"peakPlayers", stale ? 0 : b.peakPlayers                                   },
                {"avgCpu",      (stale || b.samples == 0) ? 0.0 : round2(b.avgCpu())        },
                {"samples",     stale ? 0 : b.samples                                       },
            });
        }
    }

    return {
        {"recent",     recentArr  },
        {"weeklyRows", kWeeklyRows},
        {"weeklyCols", kWeeklyCols},
        {"weekly",     weeklyArr  },
    };
}

double SystemMetricsService::sampleSystemCpuPercent() {
    std::lock_guard lock(mCpuMutex);
    int64_t         nowMs = nowEpochMs();
    if (mLastSysCpuSampleMs > 0 && (nowMs - mLastSysCpuSampleMs) < 500) {
        return mLastSysCpuPercent;
    }

    FILETIME idleFt{}, kernelFt{}, userFt{};
    if (!GetSystemTimes(&idleFt, &kernelFt, &userFt)) {
        return mLastSysCpuPercent;
    }

    uint64_t idle   = fileTimeToU64(idleFt);
    uint64_t kernel = fileTimeToU64(kernelFt);
    uint64_t user   = fileTimeToU64(userFt);

    if (mPrevSysKernel > 0 || mPrevSysUser > 0) {
        uint64_t idleDelta   = idle - mPrevSysIdle;
        uint64_t kernelDelta = kernel - mPrevSysKernel;
        uint64_t userDelta   = user - mPrevSysUser;
        uint64_t totalDelta  = kernelDelta + userDelta;
        if (totalDelta > 0) {
            double busy       = static_cast<double>(totalDelta > idleDelta ? (totalDelta - idleDelta) : 0ULL);
            mLastSysCpuPercent = clampPercent((busy / static_cast<double>(totalDelta)) * 100.0);
        }
        mLastSysCpuSampleMs = nowMs;
    }

    mPrevSysIdle   = idle;
    mPrevSysKernel = kernel;
    mPrevSysUser   = user;
    return mLastSysCpuPercent;
}

double SystemMetricsService::sampleProcessCpuPercent() {
    std::lock_guard lock(mCpuMutex);
    FILETIME        createFt{}, exitFt{}, kernelFt{}, userFt{};
    if (!GetProcessTimes(GetCurrentProcess(), &createFt, &exitFt, &kernelFt, &userFt)) {
        return mLastProcCpuPercent;
    }

    uint64_t kernel = fileTimeToU64(kernelFt);
    uint64_t user   = fileTimeToU64(userFt);
    int64_t  nowNs  = nowSteadyNs();

    if (mPrevProcTimeNs > 0 && nowNs > mPrevProcTimeNs) {
        // FILETIME 单位为 100ns
        double cpuTimeNs  = static_cast<double>((kernel - mPrevProcKernel) + (user - mPrevProcUser)) * 100.0;
        double wallTimeNs = static_cast<double>(nowNs - mPrevProcTimeNs);
        if (wallTimeNs > 0.0) {
            mLastProcCpuPercent = clampPercent((cpuTimeNs / (wallTimeNs * static_cast<double>(mCpuCores))) * 100.0);
        }
    }

    mPrevProcKernel = kernel;
    mPrevProcUser   = user;
    mPrevProcTimeNs = nowNs;
    return mLastProcCpuPercent;
}

SystemMetricsService::MemInfo SystemMetricsService::readMemoryInfo() const {
    MEMORYSTATUSEX ms{};
    ms.dwLength = sizeof(ms);
    if (!GlobalMemoryStatusEx(&ms)) {
        return MemInfo{};
    }

    int64_t totalPhys = static_cast<int64_t>(ms.ullTotalPhys);
    int64_t availPhys = static_cast<int64_t>(ms.ullAvailPhys);
    int64_t usedPhys  = std::max<int64_t>(0, totalPhys - availPhys);

    int64_t totalPage = static_cast<int64_t>(ms.ullTotalPageFile);
    int64_t availPage = static_cast<int64_t>(ms.ullAvailPageFile);
    int64_t swapTotal = std::max<int64_t>(0, totalPage - totalPhys);
    int64_t pageUsed  = std::max<int64_t>(0, totalPage - availPage);
    int64_t swapUsed  = std::max<int64_t>(0, std::min(swapTotal, pageUsed - usedPhys));

    return MemInfo{totalPhys, usedPhys, availPhys, swapTotal, swapUsed};
}

double SystemMetricsService::computeCompositeIntensity(
    double cpuPct,
    double ramPct,
    double tps1m,
    double mspt,
    int    onlinePlayers,
    int    maxPlayers
) {
    double cpuNorm    = clampPercent(cpuPct) / 100.0;
    double msptNorm   = std::clamp(mspt / 50.0, 0.0, 1.0);
    double tpsPenalty = std::clamp((20.0 - tps1m) / 6.0, 0.0, 1.0);
    double playerNorm = maxPlayers > 0
                          ? std::min(1.0, static_cast<double>(onlinePlayers) / std::max(10.0, maxPlayers * 0.5))
                          : 0.0;
    double ramNorm    = clampPercent(ramPct) / 100.0;
    double composite  = cpuNorm * 0.45 + msptNorm * 0.25 + playerNorm * 0.15 + ramNorm * 0.15 + tpsPenalty * 0.20;
    return std::clamp(composite, 0.0, 1.0);
}

} // namespace hailan
