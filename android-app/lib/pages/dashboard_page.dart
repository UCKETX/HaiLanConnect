import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/system_metrics.dart';
import '../services/bridge_controller.dart';
import '../theme/flclash_theme.dart';
import '../widgets/elastic_motion.dart';
import '../widgets/fl_card.dart';
import '../widgets/fl_controls.dart';
import '../widgets/fl_navigation_dock.dart';
import '../widgets/fl_toast.dart';
import '../widgets/metric_line_chart.dart';
import '../widgets/server_heatmap_card.dart';
import 'profiles_settings_page.dart';

class DashboardPage extends StatelessWidget {
  final BridgeController controller;
  final ValueChanged<int> onSwitchTab;

  const DashboardPage({
    super.key,
    required this.controller,
    required this.onSwitchTab,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = context.flStatus;
    final profile = controller.activeProfile;
    final overview = controller.overview;

    final topPad = FlFloatingHeader.topClearance(context);
    final bottomPad = FlDockInsetScope.of(context);

    return RefreshIndicator(
      edgeOffset: topPad,
      onRefresh: () async {
        await controller.refreshOverview();
        await controller.refreshPlayers(silent: true);
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
        padding: EdgeInsets.fromLTRB(16, topPad + 4, 16, bottomPad + 16),
        children: [
          // 1. Hero Server Connection Card (borderless 34dp superellipse + FlNotchedBadge)
          AtomicReveal(index: 0, child: _buildHeroCard(context)),

          if (profile == null) ...[
            const SizedBox(height: 14),
            AtomicReveal(
              index: 1,
              child: FlDashboardCard(
              title: '快速开始',
              icon: Icons.rocket_launch_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '将 HaiLanConnect 插件放入 Paper 1.21.x 服务端的 plugins 目录启动后，直接填写服务器地址、端口号与 plugins/HaiLanConnect/config.yml 中的认证密钥即可连接。',
                    style: FlText.subheadline(context, color: scheme.onSurfaceVariant)
                        .copyWith(height: 1.55),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      ElasticPress(
                        onTap: () => showServerConnectSheet(
                          context,
                          controller: controller,
                        ),
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          decoration: ShapeDecoration(
                            color: scheme.primary,
                            shape: FlShape.full,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.bolt_rounded, size: 19, color: scheme.onPrimary),
                              const SizedBox(width: 7),
                              Text(
                                '连接服务器',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      ElasticPress(
                        onTap: () => controller.enterDemoMode(),
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          decoration: ShapeDecoration(
                            color: FlSurfaceLevel.block.colorOf(scheme),
                            shape: FlShape.full,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_circle_outline_rounded,
                                  size: 19, color: scheme.onSurface),
                              const SizedBox(width: 7),
                              Text(
                                '体验演示模式',
                                style: FlText.subheadline(
                                  context,
                                  emphasized: true,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            ),
          ] else ...[
            const SizedBox(height: 14),

            // 2. VPS CPU Live Telemetry Card (FlClash NetworkSpeed Dual-Block Sparkline Pattern)
            AtomicReveal(
              index: 1,
              child: FlDashboardCard(
              title: 'VPS 处理器负载',
              icon: Icons.memory_rounded,
              trailing: overview != null
                  ? FlStatusPill(
                      label: '${overview.vps.cpuCores} 核 · Load ${overview.vps.loadAvg1m.toStringAsFixed(2)}',
                      tone: FlPillTone.idle,
                    )
                  : null,
              child: Row(
                children: [
                  Expanded(
                    child: _SparklineMetricTile(
                      label: 'VPS 总 CPU',
                      numericValue: overview?.vps.systemCpuPercent,
                      unit: '%',
                      values: controller.metricHistory.map((e) => e.systemCpu).toList(),
                      seriesColor: scheme.primary,
                      subtitle: overview != null
                          ? '5m ${overview.vps.loadAvg5m.toStringAsFixed(2)} · 15m ${overview.vps.loadAvg15m.toStringAsFixed(2)}'
                          : '宿主机总占用',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _SparklineMetricTile(
                      label: 'MC 进程 CPU',
                      numericValue: overview?.vps.processCpuPercent,
                      unit: '%',
                      values: controller.metricHistory.map((e) => e.processCpu).toList(),
                      seriesColor: status.series2,
                      subtitle: overview != null
                          ? 'Java ${overview.jvm.javaVersion} · ${overview.jvm.threadCount} 线程'
                          : 'Paper JVM 进程',
                    ),
                  ),
                ],
              ),
            ),
            ),

            const SizedBox(height: 14),

            // 3. Server Activity & Load Heatmap Card (7-day activity + 60-tick live matrix)
            AtomicReveal(
              index: 2,
              child: ServerHeatmapCard(
                overview: overview,
                metricHistory: controller.metricHistory,
              ),
            ),

            const SizedBox(height: 14),

            // 4. VPS Physical RAM + JVM Heap Telemetry Card
            AtomicReveal(
              index: 3,
              child: FlDashboardCard(
              title: '内存监控',
              icon: Icons.storage_rounded,
              trailing: overview != null
                  ? FlStatusPill(
                      label: '${overview.vps.memoryUsagePercent.toStringAsFixed(1)}%',
                      tone: overview.vps.memoryUsagePercent > 85
                          ? FlPillTone.error
                          : (overview.vps.memoryUsagePercent > 70
                              ? FlPillTone.warn
                              : FlPillTone.idle),
                    )
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _SparklineMetricTile(
                          label: 'VPS 物理内存',
                          numericValue: overview?.vps.memoryUsagePercent,
                          unit: '%',
                          values: controller.metricHistory
                              .map((e) => e.vpsRamPercent)
                              .toList(),
                          seriesColor: scheme.primary,
                          subtitle: overview != null
                              ? '${formatBytes(overview.vps.usedMemoryBytes)} / ${formatBytes(overview.vps.totalMemoryBytes)}'
                              : '宿主机 RAM',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _SparklineMetricTile(
                          label: 'JVM 堆内存',
                          numericValue: overview?.jvm.heapUsagePercent,
                          unit: '%',
                          values: controller.metricHistory
                              .map((e) => e.jvmHeapPercent)
                              .toList(),
                          seriesColor: status.series2,
                          subtitle: overview != null
                              ? '${formatBytes(overview.jvm.heapUsedBytes)} / ${formatBytes(overview.jvm.heapMaxBytes)}'
                              : '服务端堆内存',
                        ),
                      ),
                    ],
                  ),
                  if (overview != null) ...[
                    const SizedBox(height: 14),
                    _MemoryProportionSummary(
                      jvmUsedBytes: overview.jvm.heapUsedBytes,
                      vpsUsedBytes: overview.vps.usedMemoryBytes,
                      vpsTotalBytes: overview.vps.totalMemoryBytes,
                      swapUsedBytes: overview.vps.swapUsedBytes,
                      swapTotalBytes: overview.vps.swapTotalBytes,
                    ),
                  ],
                ],
              ),
            ),
            ),

            const SizedBox(height: 14),

            // 5. Cohesive 2x2 Bento Card (Server Uptime / VPS Uptime / TPS / Players)
            AtomicReveal(
              index: 4,
              child: FlDashboardCard(
              title: '运行概览',
              icon: Icons.insights_rounded,
              child: Column(
                children: [
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _CompactBentoBlock(
                            label: '服务器运行时间',
                            icon: Icons.timer_outlined,
                            value: overview != null
                                ? formatDurationZh(overview.server.uptimeMs)
                                : '--',
                            subtitle: overview != null
                                ? '端口 ${overview.server.port}'
                                : '本次开服时长',
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _CompactBentoBlock(
                            label: 'VPS 运行时间',
                            icon: Icons.dns_outlined,
                            value: overview != null
                                ? formatDurationZh(overview.vps.vpsUptimeMs)
                                : '--',
                            subtitle: overview != null
                                ? '${overview.vps.hostname} · ${overview.vps.osArch}'
                                : '宿主机在线',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _CompactBentoBlock(
                            label: 'TPS / MSPT',
                            icon: Icons.speed_rounded,
                            value: overview != null
                                ? overview.server.tps1m.toStringAsFixed(2)
                                : '--',
                            unit: overview != null ? 'TPS' : null,
                            pill: overview != null
                                ? FlStatusPill(
                                    label: '${overview.server.mspt.toStringAsFixed(1)}ms',
                                    tone: overview.server.tps1m >= 19.0
                                        ? FlPillTone.ok
                                        : (overview.server.tps1m >= 16.0
                                            ? FlPillTone.warn
                                            : FlPillTone.error),
                                  )
                                : null,
                            subtitle: overview != null
                                ? '5m ${overview.server.tps5m.toStringAsFixed(1)} · 15m ${overview.server.tps15m.toStringAsFixed(1)}'
                                : 'Paper Tick 稳定度',
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _CompactBentoBlock(
                            label: '在线玩家',
                            icon: Icons.groups_2_outlined,
                            value: overview != null
                                ? '${overview.server.onlinePlayers}'
                                : '--',
                            unit: overview != null ? '/ ${overview.server.maxPlayers}' : null,
                            subtitle: overview != null
                                ? '${overview.server.worldsCount} 世界 · ${overview.server.loadedChunks} 区块 · ${overview.server.totalEntities} 实体'
                                : '点击进入玩家管理',
                            onTap: () => onSwitchTab(1),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ),

            const SizedBox(height: 14),

            // 6. Integrations & Quick Actions Card
            AtomicReveal(
              index: 5,
              child: FlDashboardCard(
              title: '联动与快捷控制',
              icon: Icons.extension_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FlStatusPill(
                        label: overview?.integrations.vaultAvailable == true
                            ? 'Vault · ${overview!.integrations.economyProvider}'
                            : 'Vault 经济未接入',
                        icon: Icons.account_balance_wallet_outlined,
                        tone: overview?.integrations.vaultAvailable == true
                            ? FlPillTone.ok
                            : FlPillTone.idle,
                      ),
                      FlStatusPill(
                        label: overview?.integrations.luckPermsAvailable == true
                            ? 'LuckPerms 已联动'
                            : 'LuckPerms 未安装',
                        icon: Icons.verified_user_outlined,
                        tone: overview?.integrations.luckPermsAvailable == true
                            ? FlPillTone.primary
                            : FlPillTone.idle,
                      ),
                      if (overview != null &&
                          overview.integrations.banProvider.isNotEmpty &&
                          overview.integrations.banProvider != 'Vanilla')
                        FlStatusPill(
                          label: '封禁 · ${overview.integrations.banProvider}',
                          icon: Icons.gavel_outlined,
                          tone: FlPillTone.primary,
                        ),
                      if (controller.authInfo != null)
                        FlStatusPill(
                          label: '角色 · ${controller.currentRole.labelZh}',
                          icon: Icons.badge_outlined,
                          tone: controller.currentRole == AuthRole.admin
                              ? FlPillTone.ok
                              : (controller.currentRole == AuthRole.moderator
                                  ? FlPillTone.warn
                                  : FlPillTone.idle),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (controller.canModeratePlayers) ...[
                        Expanded(
                          child: FlDashboardBlock(
                            elastic: true,
                            onTap: () => _openBroadcastDialog(context),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.campaign_outlined, size: 19, color: scheme.primary),
                                const SizedBox(width: 8),
                                Text(
                                  '发送全服公告',
                                  style: FlText.subheadline(context, emphasized: true),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: FlDashboardBlock(
                          elastic: true,
                          onTap: () => onSwitchTab(2),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                controller.canReadConsole
                                    ? Icons.terminal_rounded
                                    : Icons.lock_outline_rounded,
                                size: 19,
                                color: scheme.onSurface,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                controller.canReadConsole ? '进入控制台' : '控制台（仅管理员）',
                                style: FlText.subheadline(context, emphasized: true),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeroCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = context.flStatus;
    final profile = controller.activeProfile;
    final overview = controller.overview;

    final Color? dotColor = switch (controller.connectionState) {
      BridgeConnectionState.connected =>
        controller.isDemoMode ? scheme.primary : status.ok,
      BridgeConnectionState.connecting => scheme.primary,
      BridgeConnectionState.reconnecting => status.warn,
      BridgeConnectionState.error => scheme.error,
      BridgeConnectionState.disconnected => null,
    };

    final String statusSuffix = switch (controller.connectionState) {
      BridgeConnectionState.connected => controller.isDemoMode
          ? '演示模式'
          : (controller.wsLatencyMs != null ? '已连接 · ${controller.wsLatencyMs}ms' : '已连接'),
      BridgeConnectionState.connecting => '正在连接...',
      BridgeConnectionState.reconnecting => '重连中...',
      BridgeConnectionState.error => controller.lastError ?? '连接异常',
      BridgeConnectionState.disconnected => '未连接',
    };

    return FlDashboardCard(
      onTap: () {
        if (profile == null) {
          showServerConnectSheet(context, controller: controller);
        } else {
          onSwitchTab(3);
        }
      },
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Row(
        children: [
          FlNotchedBadge(
            size: 46,
            radius: 15,
            backgroundColor: controller.isConnected
                ? scheme.primaryContainer
                : FlSurfaceLevel.block.colorOf(scheme),
            statusDotColor: dotColor,
            child: Icon(
              Icons.view_in_ar_rounded,
              size: 23,
              color: controller.isConnected
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile != null
                      ? (overview?.server.name.isNotEmpty == true
                          ? overview!.server.name
                          : profile.name)
                      : '连接你的 Paper 服务器',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FlText.title2(context),
                ),
                const SizedBox(height: 3),
                Text(
                  profile != null
                      ? (overview != null
                          ? '${profile.endpointLabel} · ${overview.server.bukkitVersion}'
                          : '${profile.endpointLabel} · $statusSuffix')
                      : '填写地址、端口与 config.yml 认证密钥',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FlText.footnote(context),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }

  Future<void> _openBroadcastDialog(BuildContext context) async {
    final api = controller.apiClient;
    if (api == null) return;
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发送全服公告'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: '输入要广播给所有在线玩家的消息...',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('发送')),
        ],
      ),
    );
    if (ok != true || ctrl.text.trim().isEmpty) return;
    try {
      final msg = await api.playerAction(action: 'broadcast', value: ctrl.text.trim());
      if (context.mounted) {
        FlToast.success(context, msg);
      }
    } catch (e) {
      if (context.mounted) {
        FlToast.error(context, e.toString());
      }
    }
  }
}

/// FlClash `NetworkSpeedCard` inner block: large tabular figure (rolling via
/// OriginOS `AtomicNumberText`) perched over a tranquil Gaussian-smoothed live sparkline.
class _SparklineMetricTile extends StatelessWidget {
  final String label;
  final double? numericValue;
  final String unit;
  final String subtitle;
  final List<double> values;
  final Color seriesColor;

  const _SparklineMetricTile({
    required this.label,
    required this.numericValue,
    required this.unit,
    required this.subtitle,
    required this.values,
    required this.seriesColor,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FlDashboardBlock(
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: 144,
        child: Stack(
          children: [
            // Full-bleed live tranquil sparkline hugging the unobstructed bottom band
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MetricLineChart(
                height: 54,
                minY: 0,
                maxY: 100,
                strokeWidth: 2.0,
                fillAlpha: 0.18,
                bleed: true,
                series: [
                  ChartSeries(
                    label: label,
                    values: values,
                    color: seriesColor,
                  ),
                ],
              ),
            ),
            // Foreground typography stacked cleanly above the sparkline
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: seriesColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: FlText.caption(context, emphasized: true),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        AtomicNumberText(
                          value: numericValue,
                          formatter: (v) => v.toStringAsFixed(1),
                          style: FlText.title1(context),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          unit,
                          style: FlText.subheadline(
                            context,
                            emphasized: true,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: FlText.caption(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactBentoBlock extends StatelessWidget {
  final String label;
  final IconData icon;
  final String value;
  final String? unit;
  final Widget? pill;
  final String subtitle;
  final VoidCallback? onTap;

  const _CompactBentoBlock({
    required this.label,
    required this.icon,
    required this.value,
    required this.subtitle,
    this.unit,
    this.pill,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FlDashboardBlock(
      elastic: onTap != null,
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FlText.caption(context, emphasized: true),
                ),
              ),
              if (onTap != null)
                Icon(Icons.chevron_right_rounded, size: 16, color: scheme.onSurfaceVariant),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  style: FlText.title2(context),
                ),
                if (unit != null) ...[
                  const SizedBox(width: 4),
                  Text(
                    unit!,
                    style: FlText.footnote(context, emphasized: true),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (pill != null) ...[
            pill!,
            const SizedBox(height: 4),
          ],
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: FlText.caption(context),
          ),
        ],
      ),
    );
  }
}

/// FlClash `MemoryInfo`-style segmented proportion bar + color-dot breakdown legend.
class _MemoryProportionSummary extends StatelessWidget {
  final int jvmUsedBytes;
  final int vpsUsedBytes;
  final int vpsTotalBytes;
  final int swapUsedBytes;
  final int swapTotalBytes;

  const _MemoryProportionSummary({
    required this.jvmUsedBytes,
    required this.vpsUsedBytes,
    required this.vpsTotalBytes,
    required this.swapUsedBytes,
    required this.swapTotalBytes,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = context.flStatus;
    final total = math.max(1, vpsTotalBytes);
    final jvmClamped = jvmUsedBytes.clamp(0, total);
    final otherUsed = math.max(0, vpsUsedBytes.clamp(0, total) - jvmClamped);
    final freeBytes = math.max(0, total - jvmClamped - otherUsed);
    final freeColor = FlSurfaceLevel.inset.colorOf(scheme);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FlProportionBar(
          segments: [
            (value: jvmClamped.toDouble(), color: scheme.primary),
            (value: otherUsed.toDouble(), color: status.series2),
            (value: freeBytes.toDouble(), color: freeColor),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 14,
          runSpacing: 6,
          children: [
            _LegendDot(
              color: scheme.primary,
              label: 'JVM 堆 ${formatBytes(jvmUsedBytes)}',
            ),
            _LegendDot(
              color: status.series2,
              label: '系统其他 ${formatBytes(otherUsed)}',
            ),
            _LegendDot(
              color: freeColor,
              label: '空闲 ${formatBytes(freeBytes)}',
            ),
          ],
        ),
        if (swapTotalBytes > 0) ...[
          const SizedBox(height: 8),
          Text(
            'Swap 交换区: ${formatBytes(swapUsedBytes)} / ${formatBytes(swapTotalBytes)}',
            style: FlText.caption(context),
          ),
        ],
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(label, style: FlText.caption(context)),
      ],
    );
  }
}
