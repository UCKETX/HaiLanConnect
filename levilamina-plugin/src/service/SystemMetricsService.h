#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <mutex>
#include <string>

#include "nlohmann/json.hpp"

#include "config/BridgeConfig.h"

namespace hailan {

class EconomyService;

class SystemMetricsService {
public:
    explicit SystemMetricsService(std::filesystem::path heatmapCacheFile);
    ~SystemMetricsService();

    // 挂载与卸载 Level::$tick 钩子以统计真实 TPS 与 MSPT
    static void installTickHook();
    static void uninstallTickHook();

    // 在主线程周期采集 BDS 世界、在线人数、区块与实体快照
    void sampleMainThread();

    // 在后台线程采集宿主机 CPU/内存并写入实时与周活跃热力图
    void sampleAsyncSystemMetrics();

    // 持久化 7x12 周活跃热力图
    void saveHeatmapCache();

    // 构建兼容 HaiLanConnect 协议的 /api/v1/overview 载荷
    nlohmann::json buildOverview(BridgeConfig const& config, EconomyService const& economyService);

private:
    struct ServerSnapshot {
        std::string version{"Bedrock"};
        std::string loaderVersion{"LeviLamina"};
        std::string motd;
        int         port{19132};
        int         onlinePlayers{0};
        int         maxPlayers{20};
        double      tps1m{20.0};
        double      tps5m{20.0};
        double      tps15m{20.0};
        double      mspt{0.0};
        int         worldsCount{0};
        int         loadedChunks{0};
        int         totalEntities{0};
    };

    struct RecentHeatmapPoint {
        int64_t timestampMs{0};
        double  cpuPercent{0.0};
        double  ramPercent{0.0};
        double  tps1m{20.0};
        int     onlinePlayers{0};
        double  intensity{0.0};
    };

    struct WeeklyBucket {
        int64_t lastUpdatedMs{0};
        int     samples{0};
        double  cpuSum{0.0};
        double  intensitySum{0.0};
        int     peakPlayers{0};

        void   record(int64_t nowMs, double cpu, int players, double intensity);
        void   restore(int64_t updatedMs, int sampleCount, double cpu, double intensity, int peak);
        double avgCpu() const { return samples > 0 ? cpuSum / samples : 0.0; }
        double avgIntensity() const { return samples > 0 ? intensitySum / samples : 0.0; }
    };

    struct MemInfo {
        int64_t totalBytes{0};
        int64_t usedBytes{0};
        int64_t availableBytes{0};
        int64_t swapTotalBytes{0};
        int64_t swapUsedBytes{0};
    };

    static constexpr size_t  kRecentCapacity    = 60;
    static constexpr int     kWeeklyRows        = 7;
    static constexpr int     kWeeklyCols        = 12;
    static constexpr int64_t kPersistIntervalMs = 5LL * 60LL * 1000LL;
    static constexpr int64_t kBucketTtlMs       = 6LL * 24LL * 3600LL * 1000LL;

    void           loadHeatmapCache();
    double         sampleSystemCpuPercent();
    double         sampleProcessCpuPercent();
    MemInfo        readMemoryInfo() const;
    nlohmann::json buildVpsMetrics();
    nlohmann::json buildProcessMetrics() const;
    nlohmann::json buildHeatmapPayload();

    static double computeCompositeIntensity(
        double cpuPct,
        double ramPct,
        double tps1m,
        double mspt,
        int    onlinePlayers,
        int    maxPlayers
    );

    std::filesystem::path mHeatmapCacheFile;
    std::string           mHostname;
    std::string           mOsName;
    int                   mCpuCores{1};
    int64_t               mStartedAtEpochMs{0};

    std::mutex     mSnapshotMutex;
    ServerSnapshot mSnapshot;

    std::mutex mCpuMutex;
    uint64_t   mPrevSysIdle{0};
    uint64_t   mPrevSysKernel{0};
    uint64_t   mPrevSysUser{0};
    int64_t    mLastSysCpuSampleMs{0};
    double     mLastSysCpuPercent{0.0};

    uint64_t   mPrevProcKernel{0};
    uint64_t   mPrevProcUser{0};
    int64_t    mPrevProcTimeNs{0};
    double     mLastProcCpuPercent{0.0};

    std::mutex                                          mHeatmapMutex;
    std::mutex                                          mPersistMutex;
    std::deque<RecentHeatmapPoint>                      mRecentHeatmap;
    std::array<WeeklyBucket, kWeeklyRows * kWeeklyCols> mWeeklyBuckets{};
    int64_t                                             mLastRecordedEpochMs{0};
    int64_t                                             mLastPersistedEpochMs{0};
};

} // namespace hailan
