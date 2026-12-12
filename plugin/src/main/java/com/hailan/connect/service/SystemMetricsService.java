package com.hailan.connect.service;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.hailan.connect.config.BridgeConfig;
import net.kyori.adventure.text.serializer.plain.PlainTextComponentSerializer;
import org.bukkit.Bukkit;
import org.bukkit.World;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.management.ManagementFactory;
import java.lang.management.MemoryUsage;
import java.lang.management.OperatingSystemMXBean;
import java.lang.management.RuntimeMXBean;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class SystemMetricsService {

    private static final Path PROC_STAT = Path.of("/proc/stat");
    private static final Path PROC_MEMINFO = Path.of("/proc/meminfo");
    private static final Path PROC_UPTIME = Path.of("/proc/uptime");
    private static final Path PROC_LOADAVG = Path.of("/proc/loadavg");
    private static final int RECENT_HEATMAP_CAPACITY = 60;
    private static final int WEEKLY_ROWS = 7;
    private static final int WEEKLY_COLS = 12;
    private static final long HEATMAP_PERSIST_INTERVAL_MS = 5L * 60L * 1000L;
    private static final long BUCKET_TTL_MS = 6L * 24L * 3600L * 1000L;
    private static final long MIN_VALID_BOOT_EPOCH_MS = 946_684_800_000L; // 2000-01-01T00:00:00Z
    private static final long BOOT_PROBE_RETRY_INTERVAL_MS = 60_000L;
    private static final long BOOT_PROBE_REFRESH_INTERVAL_MS = 30L * 60_000L;
    private static final long HOST_PROBE_TIMEOUT_SECONDS = 5L;
    private static final int MAX_PROBE_OUTPUT_BYTES = 8192;
    private static final Pattern WMIC_BOOT_PATTERN = Pattern.compile(
            "(?i)LastBootUpTime\\s*=\\s*(\\d{4})(\\d{2})(\\d{2})(\\d{2})(\\d{2})(\\d{2})\\.(\\d{1,6}|\\*{1,6})([+-])(\\d{3})"
    );
    private static final Pattern MACOS_BOOT_PATTERN = Pattern.compile("sec\\s*=\\s*(\\d+)");
    private static final Gson GSON = new Gson();

    private final Object cpuLock = new Object();
    private long prevTotalCpuTicks = -1L;
    private long prevIdleCpuTicks = -1L;
    private long lastCpuSampleEpochMs = 0L;
    private volatile double lastSystemCpuPercent = 0.0;

    private volatile long hostBootEpochMs = -1L;
    private volatile long lastBootProbeAttemptMs = 0L;
    private final AtomicBoolean hostBootProbeInFlight = new AtomicBoolean(false);

    private final Object heatmapLock = new Object();
    private final Object persistLock = new Object();
    private final Deque<RecentHeatmapPoint> recentHeatmap = new ArrayDeque<>(RECENT_HEATMAP_CAPACITY);
    private final WeeklyBucket[] weeklyBuckets = new WeeklyBucket[WEEKLY_ROWS * WEEKLY_COLS];
    private final Path heatmapCacheFile;
    private long lastRecordedEpochMs = 0L;
    private long lastPersistedEpochMs = 0L;

    private final String hostname;
    private final long startedAtEpochMs;

    private volatile ServerSnapshot serverSnapshot = new ServerSnapshot(
            "Paper", "", "", 25565, 0, 20, 20.0, 20.0, 20.0, 0.0, 0, 0, 0
    );

    public SystemMetricsService() {
        this(null);
    }

    public SystemMetricsService(Path heatmapCacheFile) {
        this.heatmapCacheFile = heatmapCacheFile;
        this.hostname = resolveHostname();
        this.startedAtEpochMs = ManagementFactory.getRuntimeMXBean().getStartTime();
        for (int i = 0; i < weeklyBuckets.length; i++) {
            weeklyBuckets[i] = new WeeklyBucket();
        }
        loadHeatmapCache();
        // Prime /proc/stat baseline without recording a bogus 0%-CPU boot heatmap point
        sampleSystemCpuPercent();
        // Resolve Windows/macOS host boot timestamp asynchronously off the Paper main thread
        triggerHostBootTimeProbeAsync();
    }

    /**
     * Safe to invoke off the Paper main thread to keep VPS CPU/RAM & heatmap history fresh
     * even when no Android client is actively connected.
     */
    public void sampleAsyncSystemMetrics() {
        triggerHostBootTimeProbeAsync();
        double cpu = sampleSystemCpuPercent();
        MemInfo mem = readMemoryInfo(ManagementFactory.getOperatingSystemMXBean());
        double ramPct = mem.totalBytes > 0
                ? clampPercent((double) mem.usedBytes * 100.0 / (double) mem.totalBytes)
                : 0.0;

        long now = System.currentTimeMillis();
        ServerSnapshot snap = this.serverSnapshot;
        double loadScore = computeCompositeIntensity(cpu, ramPct, snap.tps1m, snap.mspt, snap.onlinePlayers, snap.maxPlayers);

        boolean shouldPersist = false;
        synchronized (heatmapLock) {
            // Avoid duplicate samples within the same second
            if (now - lastRecordedEpochMs < 900L && !recentHeatmap.isEmpty()) {
                return;
            }
            lastRecordedEpochMs = now;
            if (recentHeatmap.size() >= RECENT_HEATMAP_CAPACITY) {
                recentHeatmap.removeFirst();
            }
            recentHeatmap.addLast(new RecentHeatmapPoint(
                    now,
                    round2(cpu),
                    round2(ramPct),
                    snap.tps1m,
                    snap.onlinePlayers,
                    round2(loadScore)
            ));

            ZonedDateTime zdt = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault());
            int dayIdx = zdt.getDayOfWeek().getValue() - 1; // 0 = Mon .. 6 = Sun
            int slotIdx = Math.min(WEEKLY_COLS - 1, zdt.getHour() / 2);
            WeeklyBucket bucket = weeklyBuckets[dayIdx * WEEKLY_COLS + slotIdx];
            bucket.record(now, cpu, snap.onlinePlayers, loadScore);

            if (heatmapCacheFile != null && (now - lastPersistedEpochMs) >= HEATMAP_PERSIST_INTERVAL_MS) {
                lastPersistedEpochMs = now;
                shouldPersist = true;
            }
        }
        if (shouldPersist) {
            saveHeatmapCache();
        }
    }

    /**
     * Loads persisted 7-day weekly heatmap buckets across server restarts.
     */
    private void loadHeatmapCache() {
        if (heatmapCacheFile == null || !Files.isRegularFile(heatmapCacheFile)) {
            return;
        }
        try {
            String raw = Files.readString(heatmapCacheFile, StandardCharsets.UTF_8);
            JsonElement rootEl = JsonParser.parseString(raw);
            if (rootEl == null || !rootEl.isJsonObject()) {
                return;
            }
            JsonObject root = rootEl.getAsJsonObject();
            JsonArray arr = root.getAsJsonArray("weekly");
            if (arr == null) {
                return;
            }
            long now = System.currentTimeMillis();
            synchronized (heatmapLock) {
                for (int i = 0; i < Math.min(arr.size(), weeklyBuckets.length); i++) {
                    if (!arr.get(i).isJsonObject()) {
                        continue;
                    }
                    JsonObject obj = arr.get(i).getAsJsonObject();
                    long updated = obj.has("u") ? obj.get("u").getAsLong() : 0L;
                    int samples = obj.has("n") ? obj.get("n").getAsInt() : 0;
                    if (updated <= 0L || samples <= 0 || (now - updated) > BUCKET_TTL_MS) {
                        continue;
                    }
                    double cpuSum = obj.has("c") ? obj.get("c").getAsDouble() : 0.0;
                    double intensitySum = obj.has("i") ? obj.get("i").getAsDouble() : 0.0;
                    int peakPlayers = obj.has("p") ? obj.get("p").getAsInt() : 0;
                    weeklyBuckets[i].restore(updated, samples, cpuSum, intensitySum, peakPlayers);
                }
                lastPersistedEpochMs = now;
            }
        } catch (Throwable ignored) {
            // Ignore malformed or unreadable cache file; fresh buckets will rebuild naturally
        }
    }

    /**
     * Atomically writes the 7-day weekly heatmap buckets to disk so history survives server restarts.
     */
    public void saveHeatmapCache() {
        if (heatmapCacheFile == null) {
            return;
        }
        List<Map<String, Object>> serialized = new ArrayList<>(weeklyBuckets.length);
        long now = System.currentTimeMillis();
        synchronized (heatmapLock) {
            for (WeeklyBucket b : weeklyBuckets) {
                Map<String, Object> item = new LinkedHashMap<>();
                if (b.samples > 0 && b.lastUpdatedMs > 0L && (now - b.lastUpdatedMs) <= BUCKET_TTL_MS) {
                    item.put("u", b.lastUpdatedMs);
                    item.put("n", b.samples);
                    item.put("c", round2(b.cpuSum));
                    item.put("i", round2(b.intensitySum));
                    item.put("p", b.peakPlayers);
                } else {
                    item.put("u", 0L);
                    item.put("n", 0);
                }
                serialized.add(item);
            }
        }
        synchronized (persistLock) {
            try {
                Path parent = heatmapCacheFile.getParent();
                if (parent != null) {
                    Files.createDirectories(parent);
                }
                Map<String, Object> payload = new LinkedHashMap<>();
                payload.put("version", 1);
                payload.put("savedAt", now);
                payload.put("weekly", serialized);
                String json = GSON.toJson(payload);
                Path tmp = heatmapCacheFile.resolveSibling(heatmapCacheFile.getFileName() + ".tmp");
                Files.writeString(tmp, json, StandardCharsets.UTF_8);
                try {
                    Files.move(tmp, heatmapCacheFile, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
                } catch (IOException fallbackEx) {
                    Files.move(tmp, heatmapCacheFile, StandardCopyOption.REPLACE_EXISTING);
                }
            } catch (Throwable ignored) {
                // Best-effort cache write; never disrupt server shutdown or telemetry loop
            }
        }
    }

    private static double computeCompositeIntensity(
            double cpuPct,
            double ramPct,
            double tps1m,
            double mspt,
            int onlinePlayers,
            int maxPlayers
    ) {
        double cpuNorm = clampPercent(cpuPct) / 100.0;
        double msptNorm = Math.min(1.0, Math.max(0.0, mspt / 50.0));
        double tpsPenalty = Math.min(1.0, Math.max(0.0, (20.0 - tps1m) / 6.0));
        double playerNorm = maxPlayers > 0 ? Math.min(1.0, (double) onlinePlayers / Math.max(10.0, maxPlayers * 0.5)) : 0.0;
        double ramNorm = clampPercent(ramPct) / 100.0;
        double composite = cpuNorm * 0.45 + msptNorm * 0.25 + playerNorm * 0.15 + ramNorm * 0.15 + tpsPenalty * 0.20;
        return Math.max(0.0, Math.min(1.0, composite));
    }

    /**
     * Must be invoked periodically on the Paper main thread.
     */
    public void sampleMainThread() {
        double[] tps = Bukkit.getTPS();
        double tps1m = tps.length > 0 ? round2(Math.min(20.0, tps[0])) : 20.0;
        double tps5m = tps.length > 1 ? round2(Math.min(20.0, tps[1])) : 20.0;
        double tps15m = tps.length > 2 ? round2(Math.min(20.0, tps[2])) : 20.0;

        long[] tickTimes = Bukkit.getTickTimes();
        double mspt = 0.0;
        if (tickTimes != null && tickTimes.length > 0) {
            long sum = 0L;
            for (long t : tickTimes) {
                sum += t;
            }
            mspt = round2(((double) sum / tickTimes.length) / 1_000_000.0);
        }

        List<World> worlds = Bukkit.getWorlds();
        int loadedChunks = 0;
        int totalEntities = 0;
        for (World world : worlds) {
            loadedChunks += world.getLoadedChunks().length;
            totalEntities += world.getEntityCount();
        }

        String motd = "";
        try {
            motd = PlainTextComponentSerializer.plainText().serialize(Bukkit.motd());
        } catch (Throwable ignored) {
            motd = "";
        }

        this.serverSnapshot = new ServerSnapshot(
                Bukkit.getVersion(),
                Bukkit.getBukkitVersion(),
                motd,
                Bukkit.getPort(),
                Bukkit.getOnlinePlayers().size(),
                Bukkit.getMaxPlayers(),
                tps1m,
                tps5m,
                tps15m,
                mspt,
                worlds.size(),
                loadedChunks,
                totalEntities
        );
    }

    public Map<String, Object> buildOverview(
            BridgeConfig config,
            EconomyService economyService,
            LuckPermsService luckPermsService
    ) {
        return buildOverview(config, economyService, luckPermsService, null);
    }

    public Map<String, Object> buildOverview(
            BridgeConfig config,
            EconomyService economyService,
            LuckPermsService luckPermsService,
            BanService banService
    ) {
        ServerSnapshot snap = this.serverSnapshot;
        RuntimeMXBean runtimeBean = ManagementFactory.getRuntimeMXBean();

        Map<String, Object> serverMap = new LinkedHashMap<>();
        serverMap.put("name", config.getDisplayName());
        serverMap.put("version", snap.version);
        serverMap.put("bukkitVersion", snap.bukkitVersion);
        serverMap.put("motd", snap.motd);
        serverMap.put("port", snap.port);
        serverMap.put("onlinePlayers", snap.onlinePlayers);
        serverMap.put("maxPlayers", snap.maxPlayers);
        serverMap.put("tps1m", snap.tps1m);
        serverMap.put("tps5m", snap.tps5m);
        serverMap.put("tps15m", snap.tps15m);
        serverMap.put("mspt", snap.mspt);
        serverMap.put("uptimeMs", runtimeBean.getUptime());
        serverMap.put("startedAtEpochMs", startedAtEpochMs);
        serverMap.put("worldsCount", snap.worldsCount);
        serverMap.put("loadedChunks", snap.loadedChunks);
        serverMap.put("totalEntities", snap.totalEntities);

        Map<String, Object> vpsMap = buildVpsMetrics();
        Map<String, Object> jvmMap = buildJvmMetrics();

        Map<String, Object> integrations = new LinkedHashMap<>();
        integrations.put("vaultAvailable", economyService.isAvailable());
        integrations.put("economyProvider", economyService.getProviderName());
        integrations.put("currencySingular", economyService.getCurrencySingular());
        integrations.put("currencyPlural", economyService.getCurrencyPlural());
        integrations.put("luckPermsAvailable", luckPermsService.isAvailable());
        integrations.put("banProvider", banService != null ? banService.getProviderName() : BanService.Provider.VANILLA.displayName());

        Map<String, Object> root = new LinkedHashMap<>();
        root.put("timestampMs", System.currentTimeMillis());
        root.put("server", serverMap);
        root.put("vps", vpsMap);
        root.put("jvm", jvmMap);
        root.put("integrations", integrations);
        root.put("heatmap", buildHeatmapPayload());
        return root;
    }

    private Map<String, Object> buildHeatmapPayload() {
        List<Map<String, Object>> recentList = new ArrayList<>(RECENT_HEATMAP_CAPACITY);
        List<Map<String, Object>> weeklyList = new ArrayList<>(WEEKLY_ROWS * WEEKLY_COLS);
        long now = System.currentTimeMillis();
        long staleCutoffMs = 7L * 24L * 3600L * 1000L;

        synchronized (heatmapLock) {
            for (RecentHeatmapPoint p : recentHeatmap) {
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("ts", p.timestampMs);
                item.put("cpu", p.cpuPercent);
                item.put("ram", p.ramPercent);
                item.put("tps", p.tps1m);
                item.put("players", p.onlinePlayers);
                item.put("intensity", p.intensity);
                recentList.add(item);
            }
            for (int day = 0; day < WEEKLY_ROWS; day++) {
                for (int slot = 0; slot < WEEKLY_COLS; slot++) {
                    WeeklyBucket b = weeklyBuckets[day * WEEKLY_COLS + slot];
                    boolean stale = b.lastUpdatedMs > 0 && (now - b.lastUpdatedMs) > staleCutoffMs;
                    Map<String, Object> cell = new LinkedHashMap<>();
                    cell.put("day", day);
                    cell.put("slot", slot);
                    cell.put("intensity", stale || b.samples == 0 ? 0.0 : round2(b.avgIntensity()));
                    cell.put("peakPlayers", stale ? 0 : b.peakPlayers);
                    cell.put("avgCpu", stale || b.samples == 0 ? 0.0 : round2(b.avgCpu()));
                    cell.put("samples", stale ? 0 : b.samples);
                    weeklyList.add(cell);
                }
            }
        }

        Map<String, Object> map = new LinkedHashMap<>();
        map.put("recent", recentList);
        map.put("weeklyRows", WEEKLY_ROWS);
        map.put("weeklyCols", WEEKLY_COLS);
        map.put("weekly", weeklyList);
        return map;
    }

    private Map<String, Object> buildVpsMetrics() {
        OperatingSystemMXBean osBean = ManagementFactory.getOperatingSystemMXBean();
        int cores = Runtime.getRuntime().availableProcessors();
        double systemCpu = sampleSystemCpuPercent();
        double processCpu = sampleProcessCpuPercent(osBean);
        double[] loadAvg = readLoadAverage(osBean);
        MemInfo mem = readMemoryInfo(osBean);
        long vpsUptimeMs = readVpsUptimeMs();

        Map<String, Object> vps = new LinkedHashMap<>();
        vps.put("osName", System.getProperty("os.name", "Unknown") + " " + System.getProperty("os.version", ""));
        vps.put("osArch", System.getProperty("os.arch", "Unknown"));
        vps.put("hostname", hostname);
        vps.put("cpuCores", cores);
        vps.put("systemCpuPercent", round2(systemCpu));
        vps.put("processCpuPercent", round2(processCpu));
        vps.put("loadAvg1m", round2(loadAvg[0]));
        vps.put("loadAvg5m", round2(loadAvg[1]));
        vps.put("loadAvg15m", round2(loadAvg[2]));
        vps.put("totalMemoryBytes", mem.totalBytes);
        vps.put("usedMemoryBytes", mem.usedBytes);
        vps.put("availableMemoryBytes", mem.availableBytes);
        double ramPct = mem.totalBytes > 0
                ? round2((double) mem.usedBytes * 100.0 / (double) mem.totalBytes)
                : 0.0;
        vps.put("memoryUsagePercent", ramPct);
        vps.put("swapTotalBytes", mem.swapTotalBytes);
        vps.put("swapUsedBytes", mem.swapUsedBytes);
        vps.put("vpsUptimeMs", vpsUptimeMs);
        return vps;
    }

    private Map<String, Object> buildJvmMetrics() {
        MemoryUsage heap = ManagementFactory.getMemoryMXBean().getHeapMemoryUsage();
        long used = Math.max(0L, heap.getUsed());
        long committed = Math.max(0L, heap.getCommitted());
        long max = heap.getMax() > 0 ? heap.getMax() : Runtime.getRuntime().maxMemory();
        double usagePct = max > 0 ? round2((double) used * 100.0 / (double) max) : 0.0;

        Map<String, Object> jvm = new LinkedHashMap<>();
        jvm.put("heapUsedBytes", used);
        jvm.put("heapCommittedBytes", committed);
        jvm.put("heapMaxBytes", max);
        jvm.put("heapUsagePercent", usagePct);
        jvm.put("javaVersion", System.getProperty("java.version", "21"));
        jvm.put("threadCount", ManagementFactory.getThreadMXBean().getThreadCount());
        return jvm;
    }

    private double sampleSystemCpuPercent() {
        synchronized (cpuLock) {
            long nowMs = System.currentTimeMillis();
            if (lastCpuSampleEpochMs > 0L && (nowMs - lastCpuSampleEpochMs) < 500L) {
                return lastSystemCpuPercent;
            }
            if (Files.isReadable(PROC_STAT)) {
                try {
                    List<String> lines = Files.readAllLines(PROC_STAT);
                    if (!lines.isEmpty() && lines.get(0).startsWith("cpu ")) {
                        String[] parts = lines.get(0).trim().split("\\s+");
                        if (parts.length >= 5) {
                            long user = parseLongSafe(parts[1]);
                            long nice = parseLongSafe(parts[2]);
                            long system = parseLongSafe(parts[3]);
                            long idle = parseLongSafe(parts[4]);
                            long iowait = parts.length > 5 ? parseLongSafe(parts[5]) : 0L;
                            long irq = parts.length > 6 ? parseLongSafe(parts[6]) : 0L;
                            long softirq = parts.length > 7 ? parseLongSafe(parts[7]) : 0L;
                            long steal = parts.length > 8 ? parseLongSafe(parts[8]) : 0L;

                            long idleAll = idle + iowait;
                            long nonIdle = user + nice + system + irq + softirq + steal;
                            long total = idleAll + nonIdle;

                            if (prevTotalCpuTicks > 0) {
                                long totalDelta = total - prevTotalCpuTicks;
                                long idleDelta = idleAll - prevIdleCpuTicks;
                                if (totalDelta > 0) {
                                    double pct = ((double) (totalDelta - idleDelta) / (double) totalDelta) * 100.0;
                                    lastSystemCpuPercent = clampPercent(pct);
                                }
                                lastCpuSampleEpochMs = nowMs;
                            }
                            prevTotalCpuTicks = total;
                            prevIdleCpuTicks = idleAll;
                            return lastSystemCpuPercent;
                        }
                    }
                } catch (IOException ignored) {
                    // Fallback to MXBean below
                }
            }

            OperatingSystemMXBean osBean = ManagementFactory.getOperatingSystemMXBean();
            if (osBean instanceof com.sun.management.OperatingSystemMXBean sunBean) {
                double load = sunBean.getCpuLoad();
                if (load >= 0.0) {
                    lastSystemCpuPercent = clampPercent(load * 100.0);
                    lastCpuSampleEpochMs = nowMs;
                    return lastSystemCpuPercent;
                }
            }
            return lastSystemCpuPercent;
        }
    }

    private double sampleProcessCpuPercent(OperatingSystemMXBean osBean) {
        if (osBean instanceof com.sun.management.OperatingSystemMXBean sunBean) {
            double load = sunBean.getProcessCpuLoad();
            if (load >= 0.0) {
                return clampPercent(load * 100.0);
            }
        }
        return 0.0;
    }

    private double[] readLoadAverage(OperatingSystemMXBean osBean) {
        if (Files.isReadable(PROC_LOADAVG)) {
            try {
                String content = Files.readString(PROC_LOADAVG).trim();
                String[] parts = content.split("\\s+");
                if (parts.length >= 3) {
                    return new double[]{
                            parseDoubleSafe(parts[0]),
                            parseDoubleSafe(parts[1]),
                            parseDoubleSafe(parts[2])
                    };
                }
            } catch (IOException ignored) {
                // Fallback below
            }
        }
        double load1 = Math.max(0.0, osBean.getSystemLoadAverage());
        return new double[]{load1, 0.0, 0.0};
    }

    private MemInfo readMemoryInfo(OperatingSystemMXBean osBean) {
        if (Files.isReadable(PROC_MEMINFO)) {
            try {
                long memTotalKb = -1L;
                long memAvailableKb = -1L;
                long memFreeKb = 0L;
                long buffersKb = 0L;
                long cachedKb = 0L;
                long swapTotalKb = 0L;
                long swapFreeKb = 0L;

                for (String line : Files.readAllLines(PROC_MEMINFO)) {
                    if (line.startsWith("MemTotal:")) {
                        memTotalKb = parseProcKb(line);
                    } else if (line.startsWith("MemAvailable:")) {
                        memAvailableKb = parseProcKb(line);
                    } else if (line.startsWith("MemFree:")) {
                        memFreeKb = parseProcKb(line);
                    } else if (line.startsWith("Buffers:")) {
                        buffersKb = parseProcKb(line);
                    } else if (line.startsWith("Cached:")) {
                        cachedKb = parseProcKb(line);
                    } else if (line.startsWith("SwapTotal:")) {
                        swapTotalKb = parseProcKb(line);
                    } else if (line.startsWith("SwapFree:")) {
                        swapFreeKb = parseProcKb(line);
                    }
                }

                if (memTotalKb > 0) {
                    long availKb = memAvailableKb >= 0 ? memAvailableKb : (memFreeKb + buffersKb + cachedKb);
                    long totalBytes = memTotalKb * 1024L;
                    long availBytes = Math.min(totalBytes, Math.max(0L, availKb * 1024L));
                    long usedBytes = Math.max(0L, totalBytes - availBytes);
                    long swapTotalBytes = Math.max(0L, swapTotalKb * 1024L);
                    long swapUsedBytes = Math.max(0L, (swapTotalKb - swapFreeKb) * 1024L);
                    return new MemInfo(totalBytes, usedBytes, availBytes, swapTotalBytes, swapUsedBytes);
                }
            } catch (IOException ignored) {
                // Fallback below
            }
        }

        if (osBean instanceof com.sun.management.OperatingSystemMXBean sunBean) {
            long total = Math.max(0L, sunBean.getTotalMemorySize());
            long free = Math.max(0L, sunBean.getFreeMemorySize());
            long used = Math.max(0L, total - free);
            long swapTotal = Math.max(0L, sunBean.getTotalSwapSpaceSize());
            long swapFree = Math.max(0L, sunBean.getFreeSwapSpaceSize());
            return new MemInfo(total, used, free, swapTotal, Math.max(0L, swapTotal - swapFree));
        }

        return new MemInfo(0L, 0L, 0L, 0L, 0L);
    }

    long readVpsUptimeMs() {
        if (Files.isReadable(PROC_UPTIME)) {
            try {
                String content = Files.readString(PROC_UPTIME).trim();
                String[] parts = content.split("\\s+");
                if (parts.length >= 1) {
                    double seconds = parseDoubleSafe(parts[0]);
                    if (seconds > 0) {
                        return (long) (seconds * 1000.0);
                    }
                }
            } catch (IOException ignored) {
                // Fallback below
            }
        }
        long bootMs = this.hostBootEpochMs;
        if (bootMs > 0L) {
            long now = System.currentTimeMillis();
            return now >= bootMs ? (now - bootMs) : 0L;
        }
        triggerHostBootTimeProbeAsync();
        return -1L;
    }

    private void triggerHostBootTimeProbeAsync() {
        if (Files.isReadable(PROC_UPTIME)) {
            return;
        }
        long now = System.currentTimeMillis();
        long lastAttempt = this.lastBootProbeAttemptMs;
        long bootMs = this.hostBootEpochMs;
        if (bootMs > 0L) {
            if (lastAttempt > 0L && (now - lastAttempt) < BOOT_PROBE_REFRESH_INTERVAL_MS) {
                return;
            }
        } else if (lastAttempt > 0L && (now - lastAttempt) < BOOT_PROBE_RETRY_INTERVAL_MS) {
            return;
        }
        if (!hostBootProbeInFlight.compareAndSet(false, true)) {
            return;
        }
        try {
            Thread.ofVirtual().name("hailan-host-uptime-probe").start(() -> {
                try {
                    long probed = probeHostBootEpochMs();
                    if (isPlausibleBootEpochMs(probed)) {
                        this.hostBootEpochMs = probed;
                    }
                } finally {
                    this.lastBootProbeAttemptMs = System.currentTimeMillis();
                    hostBootProbeInFlight.set(false);
                }
            });
        } catch (Throwable t) {
            hostBootProbeInFlight.set(false);
        }
    }

    static long probeHostBootEpochMs() {
        String os = System.getProperty("os.name", "").toLowerCase(Locale.ROOT);
        if (os.contains("win")) {
            return probeWindowsBootEpochMs();
        }
        if (os.contains("mac")) {
            return probeMacOsBootEpochMs();
        }
        return -1L;
    }

    private static long probeWindowsBootEpochMs() {
        String psExe = resolveWindowsExecutable("System32\\WindowsPowerShell\\v1.0\\powershell.exe", "powershell");
        // 1. Primary: CIM Win32_OperatingSystem.LastBootUpTime (locale-independent, works on Win 10/11 & Server 2016+)
        String cimOut = runProbeCommand(List.of(
                psExe, "-NoProfile", "-NonInteractive", "-Command",
                "$t=(Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime; if($t){[DateTimeOffset]::new($t).ToUnixTimeMilliseconds()}"
        ), HOST_PROBE_TIMEOUT_SECONDS);
        long bootMs = parseEpochMillisLine(cimOut);
        if (isPlausibleBootEpochMs(bootMs)) {
            return bootMs;
        }

        // 2. Fallback 1: WMIC DMTF timestamp (works when PowerShell is restricted; deprecated on Win 11 24H2+)
        String wmicExe = resolveWindowsExecutable("System32\\wbem\\WMIC.exe", "wmic");
        String wmicOut = runProbeCommand(List.of(
                wmicExe, "os", "get", "LastBootUpTime", "/value"
        ), HOST_PROBE_TIMEOUT_SECONDS);
        bootMs = parseWmicBootTimeToEpochMs(wmicOut);
        if (isPlausibleBootEpochMs(bootMs)) {
            return bootMs;
        }

        // 3. Fallback 2: NT System kernel process (PID 4) start time (works if WMI service is disabled/broken)
        String pid4Out = runProbeCommand(List.of(
                psExe, "-NoProfile", "-NonInteractive", "-Command",
                "$t=(Get-Process -Id 4 -ErrorAction Stop).StartTime; if($t){[DateTimeOffset]::new($t).ToUnixTimeMilliseconds()}"
        ), HOST_PROBE_TIMEOUT_SECONDS);
        bootMs = parseEpochMillisLine(pid4Out);
        return isPlausibleBootEpochMs(bootMs) ? bootMs : -1L;
    }

    private static long probeMacOsBootEpochMs() {
        String sysctlOut = runProbeCommand(List.of("sysctl", "-n", "kern.boottime"), HOST_PROBE_TIMEOUT_SECONDS);
        long bootMs = parseMacOsBootTimeToEpochMs(sysctlOut);
        return isPlausibleBootEpochMs(bootMs) ? bootMs : -1L;
    }

    static long parseEpochMillisLine(String output) {
        if (output == null || output.isBlank()) {
            return -1L;
        }
        for (String rawLine : output.split("\\R")) {
            String line = rawLine.trim();
            if (line.isEmpty()) {
                continue;
            }
            try {
                long epochMs = Long.parseLong(line);
                if (epochMs >= MIN_VALID_BOOT_EPOCH_MS) {
                    return epochMs;
                }
            } catch (NumberFormatException ignored) {
                // Continue scanning remaining lines
            }
        }
        return -1L;
    }

    static long parseWmicBootTimeToEpochMs(String output) {
        if (output == null || output.isBlank()) {
            return -1L;
        }
        Matcher matcher = WMIC_BOOT_PATTERN.matcher(output);
        if (!matcher.find()) {
            return -1L;
        }
        try {
            int year = Integer.parseInt(matcher.group(1));
            int month = Integer.parseInt(matcher.group(2));
            int day = Integer.parseInt(matcher.group(3));
            int hour = Integer.parseInt(matcher.group(4));
            int minute = Integer.parseInt(matcher.group(5));
            int second = Integer.parseInt(matcher.group(6));
            String fracRaw = matcher.group(7);
            int nanos = 0;
            if (fracRaw != null && !fracRaw.contains("*")) {
                String microsPadded = (fracRaw + "000000").substring(0, 6);
                nanos = Integer.parseInt(microsPadded) * 1_000;
            }
            int sign = "-".equals(matcher.group(8)) ? -1 : 1;
            int offsetMinutes = Integer.parseInt(matcher.group(9));
            ZoneOffset offset = ZoneOffset.ofTotalSeconds(sign * offsetMinutes * 60);
            long epochMs = OffsetDateTime.of(year, month, day, hour, minute, second, nanos, offset)
                    .toInstant()
                    .toEpochMilli();
            return epochMs >= MIN_VALID_BOOT_EPOCH_MS ? epochMs : -1L;
        } catch (RuntimeException ignored) {
            return -1L;
        }
    }

    static long parseMacOsBootTimeToEpochMs(String output) {
        if (output == null || output.isBlank()) {
            return -1L;
        }
        Matcher matcher = MACOS_BOOT_PATTERN.matcher(output);
        if (!matcher.find()) {
            return -1L;
        }
        try {
            long bootSeconds = Long.parseLong(matcher.group(1));
            long epochMs = bootSeconds * 1000L;
            return epochMs >= MIN_VALID_BOOT_EPOCH_MS ? epochMs : -1L;
        } catch (NumberFormatException ignored) {
            return -1L;
        }
    }

    private static boolean isPlausibleBootEpochMs(long epochMs) {
        return epochMs >= MIN_VALID_BOOT_EPOCH_MS && epochMs <= System.currentTimeMillis() + 60_000L;
    }

    private static String resolveWindowsExecutable(String relativeSystemRootPath, String fallbackCommand) {
        String systemRoot = System.getenv("SystemRoot");
        if (systemRoot != null && !systemRoot.isBlank()) {
            Path candidate = Path.of(systemRoot, relativeSystemRootPath);
            if (Files.isRegularFile(candidate)) {
                return candidate.toString();
            }
        }
        return fallbackCommand;
    }

    private static String runProbeCommand(List<String> command, long timeoutSeconds) {
        Process process = null;
        try {
            ProcessBuilder pb = new ProcessBuilder(command);
            pb.redirectError(ProcessBuilder.Redirect.DISCARD);
            process = pb.start();
            try {
                process.getOutputStream().close();
            } catch (IOException ignored) {
                // Best effort
            }
            final Process proc = process;
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            Thread reader = Thread.ofVirtual().start(() -> {
                try (InputStream in = proc.getInputStream()) {
                    byte[] buf = new byte[1024];
                    int total = 0;
                    int n;
                    while ((n = in.read(buf)) != -1) {
                        int remaining = MAX_PROBE_OUTPUT_BYTES - total;
                        if (remaining > 0) {
                            int len = Math.min(n, remaining);
                            baos.write(buf, 0, len);
                            total += len;
                        }
                    }
                } catch (IOException ignored) {
                    // Stream closed on exit or timeout
                }
            });
            boolean finished = process.waitFor(timeoutSeconds, TimeUnit.SECONDS);
            if (!finished) {
                process.destroyForcibly();
                return null;
            }
            reader.join(1000L);
            if (process.exitValue() != 0) {
                return null;
            }
            return baos.toString(StandardCharsets.UTF_8);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            if (process != null) {
                process.destroyForcibly();
            }
            return null;
        } catch (Throwable ignored) {
            if (process != null) {
                process.destroyForcibly();
            }
            return null;
        }
    }

    private static long parseProcKb(String line) {
        String[] parts = line.trim().split("\\s+");
        if (parts.length >= 2) {
            return parseLongSafe(parts[1]);
        }
        return 0L;
    }

    private static long parseLongSafe(String s) {
        try {
            return Long.parseLong(s);
        } catch (NumberFormatException e) {
            return 0L;
        }
    }

    private static double parseDoubleSafe(String s) {
        try {
            return Double.parseDouble(s);
        } catch (NumberFormatException e) {
            return 0.0;
        }
    }

    private static double clampPercent(double val) {
        if (Double.isNaN(val) || Double.isInfinite(val)) {
            return 0.0;
        }
        return Math.max(0.0, Math.min(100.0, val));
    }

    private static double round2(double value) {
        return Math.round(value * 100.0) / 100.0;
    }

    private static String resolveHostname() {
        try {
            return InetAddress.getLocalHost().getHostName();
        } catch (Exception e) {
            return "vps-node";
        }
    }

    private record MemInfo(
            long totalBytes,
            long usedBytes,
            long availableBytes,
            long swapTotalBytes,
            long swapUsedBytes
    ) {
    }

    private record RecentHeatmapPoint(
            long timestampMs,
            double cpuPercent,
            double ramPercent,
            double tps1m,
            int onlinePlayers,
            double intensity
    ) {
    }

    private static final class WeeklyBucket {
        private long lastUpdatedMs = 0L;
        private int samples = 0;
        private double cpuSum = 0.0;
        private double intensitySum = 0.0;
        private int peakPlayers = 0;

        void record(long nowMs, double cpu, int players, double intensity) {
            // Reset bucket if it belongs to a previous week (> 6 days old)
            if (lastUpdatedMs > 0L && (nowMs - lastUpdatedMs) > BUCKET_TTL_MS) {
                samples = 0;
                cpuSum = 0.0;
                intensitySum = 0.0;
                peakPlayers = 0;
            }
            lastUpdatedMs = nowMs;
            samples++;
            cpuSum += cpu;
            intensitySum += intensity;
            if (players > peakPlayers) {
                peakPlayers = players;
            }
        }

        void restore(long updatedMs, int samples, double cpuSum, double intensitySum, int peakPlayers) {
            this.lastUpdatedMs = updatedMs;
            this.samples = Math.max(0, samples);
            this.cpuSum = Math.max(0.0, cpuSum);
            this.intensitySum = Math.max(0.0, intensitySum);
            this.peakPlayers = Math.max(0, peakPlayers);
        }

        double avgCpu() {
            return samples > 0 ? cpuSum / samples : 0.0;
        }

        double avgIntensity() {
            return samples > 0 ? intensitySum / samples : 0.0;
        }
    }

    private record ServerSnapshot(
            String version,
            String bukkitVersion,
            String motd,
            int port,
            int onlinePlayers,
            int maxPlayers,
            double tps1m,
            double tps5m,
            double tps15m,
            double mspt,
            int worldsCount,
            int loadedChunks,
            int totalEntities
    ) {
    }
}
