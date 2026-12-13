import 'package:flutter/material.dart';

import '../services/bridge_controller.dart';
import '../theme/flclash_theme.dart';
import '../widgets/elastic_motion.dart';
import '../widgets/fl_controls.dart';
import '../widgets/fl_navigation_dock.dart';
import '../widgets/fl_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/tls_trust_sheet.dart';
import 'console_page.dart';
import 'dashboard_page.dart';
import 'players_page.dart';
import 'profiles_settings_page.dart';

class HomeShell extends StatefulWidget {
  final BridgeController controller;
  final int initialTab;

  const HomeShell({
    super.key,
    required this.controller,
    this.initialTab = 0,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell>
    with SingleTickerProviderStateMixin {
  static final Listenable _idleListenable = Listenable.merge(const []);
  static const _titles = ['仪表盘', '玩家与权限', '控制台', '配置'];
  static const _destinations = [
    FlDockDestination(
      label: '仪表盘',
      icon: Icons.space_dashboard_outlined,
      selectedIcon: Icons.space_dashboard_rounded,
    ),
    FlDockDestination(
      label: '管理',
      icon: Icons.groups_outlined,
      selectedIcon: Icons.groups_rounded,
    ),
    FlDockDestination(
      label: '控制台',
      icon: Icons.terminal_outlined,
      selectedIcon: Icons.terminal_rounded,
    ),
    FlDockDestination(
      label: '配置',
      icon: Icons.tune_outlined,
      selectedIcon: Icons.tune_rounded,
    ),
  ];

  late final AnimationController _switchAnim;
  late final List<bool> _mountedTabs;
  late int _tabIndex;
  late int _prevIndex;
  bool _showingCertSheet = false;

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTab.clamp(0, _destinations.length - 1);
    _prevIndex = _tabIndex;
    _mountedTabs = List<bool>.generate(_destinations.length, (i) => i == _tabIndex);
    _switchAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: 1.0,
    );
    widget.controller.addListener(_onControllerChanged);
    _onControllerChanged();
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _onControllerChanged();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _switchAnim.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final challenge = widget.controller.pendingCertChallenge;
    if (challenge == null || _showingCertSheet || !mounted) return;
    _showingCertSheet = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _showingCertSheet = false;
        return;
      }
      try {
        final trusted = await showTlsTrustSheet(context, challenge: challenge);
        if (!mounted) return;
        if (trusted) {
          await widget.controller.trustPendingCertificate();
          if (mounted) {
            FlToast.success(context, '已信任并固定 TLS 证书，正在连接...');
          }
        } else {
          widget.controller.dismissPendingCertificate();
        }
      } finally {
        _showingCertSheet = false;
      }
    });
  }

  void _switchTab(int index) {
    if (index == _tabIndex) return;
    setState(() {
      _prevIndex = _tabIndex;
      _tabIndex = index;
      _mountedTabs[index] = true;
    });
    _switchAnim.forward(from: 0.0);
    if (index == 1) {
      widget.controller.refreshPlayers(silent: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ctrl = widget.controller;
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final glassOn = LiquidGlassScope.of(context);
    final highQuality = LiquidGlassScope.highQualityOf(context);
    final pageBg = FlSurfaceLevel.page.colorOf(scheme);

    final refreshButton = FlGlassBarButton(
      icon: Icons.refresh_rounded,
      tooltip: '刷新数据',
      onTap: () {
        if (_tabIndex == 0) {
          ctrl.refreshOverview();
          ctrl.refreshPlayers(silent: true);
        } else if (_tabIndex == 1) {
          ctrl.refreshPlayers(silent: false);
          ctrl.refreshEconomy(silent: true);
          ctrl.refreshLuckPermsGroups(silent: true);
          ctrl.refreshWhitelist(silent: true);
        } else if (_tabIndex == 2) {
          ctrl.reloadConsoleHistory();
        } else {
          ctrl.refreshOverview();
        }
      },
    );

    // Build each tab's widget wrapper ONCE outside AnimatedBuilder(_switchAnim) so
    // tab-switch frames hit Flutter's O(1) identical-widget fast path (zero page rebuilds
    // during animation!), and gate ListenableBuilder to the active tab so hidden Offstage
    // tabs never rebuild on 1.5s metric ticks or streaming console logs.
    final tabWidgets = List<Widget>.generate(_destinations.length, (i) {
      if (!_mountedTabs[i]) return const SizedBox.shrink();
      final isActive = i == _tabIndex;
      return RepaintBoundary(
        child: ColoredBox(
          color: pageBg,
          child: ListenableBuilder(
            listenable: isActive ? ctrl : _idleListenable,
            builder: (context, _) {
              return switch (i) {
                0 => DashboardPage(controller: ctrl, onSwitchTab: _switchTab),
                1 => PlayersPage(controller: ctrl),
                2 => ConsolePage(controller: ctrl),
                _ => ProfilesSettingsPage(controller: ctrl),
              };
            },
          ),
        ),
      );
    });

    final Widget crossFadeBody = AnimatedBuilder(
      animation: _switchAnim,
      builder: (context, _) {
        final raw = _switchAnim.value;
        final springT = AtomicSpringCurve.snappy.transform(raw);
        final fadeT = Curves.easeOutCubic.transform(raw);
        final dir = (_tabIndex >= _prevIndex) ? 1.0 : -1.0;
        final animating = _prevIndex != _tabIndex && _switchAnim.isAnimating;

        // Paint leaving tab underneath, entering tab on top so only 1 Opacity layer is active.
        final order = <int>[
          for (int i = 0; i < _destinations.length; i++)
            if (i != _tabIndex) i,
          _tabIndex,
        ];

        return Stack(
          fit: StackFit.expand,
          children: [
            for (final i in order)
              if (_mountedTabs[i])
                Offstage(
                  key: ValueKey<int>(i),
                  offstage: !(i == _tabIndex || (i == _prevIndex && animating)),
                  child: IgnorePointer(
                    ignoring: i != _tabIndex,
                    child: Opacity(
                      opacity: i == _tabIndex
                          ? (animating ? fadeT.clamp(0.0, 1.0) : 1.0)
                          : (i == _prevIndex && animating ? 1.0 : 0.0),
                      child: Transform(
                        alignment: Alignment.center,
                        transform: (!animating || (i != _tabIndex && i != _prevIndex))
                            ? Matrix4.identity()
                            : (Matrix4.identity()
                              ..translateByDouble(
                                i == _tabIndex
                                    ? dir * 14.0 * (1.0 - springT)
                                    : -dir * 10.0 * fadeT,
                                0.0,
                                0.0,
                                1.0,
                              )
                              ..scaleByDouble(
                                i == _tabIndex ? 0.986 + 0.014 * springT : 1.0,
                                i == _tabIndex ? 0.986 + 0.014 * springT : 1.0,
                                1.0,
                                1.0,
                              )),
                        child: TickerMode(
                          enabled: i == _tabIndex,
                          child: tabWidgets[i],
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        );
      },
    );

    final Widget liveHeaderActions = ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final statusButton = _buildLiveStatusButton(context, ctrl);
        final showRefresh = isWide || _tabIndex != 3;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (statusButton != null) statusButton,
            if (statusButton != null && showRefresh) const SizedBox(width: 8),
            if (showRefresh) refreshButton,
          ],
        );
      },
    );

    if (isWide) {
      final chromeBg = scheme.brightness == Brightness.dark
          ? scheme.surfaceContainerLow
          : scheme.surfaceContainerHighest;

      return Scaffold(
        body: HaiLanGlassHost(
          enabled: glassOn,
          highQuality: highQuality,
          fallbackBackground: pageBg,
          child: FlSurfaceScope(
            level: FlSurfaceLevel.page,
            child: Row(
              children: [
                Container(
                  width: 84,
                  color: chromeBg,
                  child: SafeArea(
                    child: Column(
                      children: [
                        const SizedBox(height: 16),
                        ListenableBuilder(
                          listenable: ctrl,
                          builder: (_, __) => CookieBadge(
                            active: ctrl.isConnected,
                            icon: Icons.view_in_ar_rounded,
                            size: 44,
                          ),
                        ),
                        const SizedBox(height: 20),
                        for (int i = 0; i < _destinations.length; i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
                            child: _SidebarNavItem(
                              dest: _destinations[i],
                              selected: _tabIndex == i,
                              onTap: () => _switchTab(i),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Container(width: 0.6, color: scheme.onSurface.withValues(alpha: 0.12)),
                Expanded(
                  child: FlDockInsetScope(
                    bottomInset: 24.0,
                    child: Stack(
                      children: [
                        Positioned.fill(child: crossFadeBody),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: FlFloatingHeader(
                            title: _titles[_tabIndex],
                            actions: [liveHeaderActions],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Mobile: True scroll-under-glass layout backed by single-pass HaiLanGlassHost (zero BackdropFilter).
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: HaiLanGlassHost(
        enabled: glassOn,
        highQuality: highQuality,
        fallbackBackground: pageBg,
        child: FlSurfaceScope(
          level: FlSurfaceLevel.page,
          child: FlDockInsetScope(
            bottomInset: FlNavigationDock.bottomClearance(context),
            child: Stack(
              children: [
                // 1. Full-bleed scrolling pages running under BOTH floating top bar & bottom glass dock
                Positioned.fill(child: crossFadeBody),

                // 2. Floating transparent top header with 8-step vertical mist scrim + glass buttons
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FlFloatingHeader(
                    title: _titles[_tabIndex],
                    actions: [liveHeaderActions],
                  ),
                ),

                // 3. Soft bottom edge mist scrim behind the floating dock's safe-area gap
                if (!keyboardOpen)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: MediaQuery.paddingOf(context).bottom + 54,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              pageBg.withValues(alpha: 0.0),
                              pageBg.withValues(alpha: 0.45),
                              pageBg.withValues(alpha: 0.86),
                            ],
                            stops: const [0.0, 0.55, 1.0],
                          ),
                        ),
                      ),
                    ),
                  ),

                // 4. Floating Liquid Glass Pill Dock (glides away cleanly while keyboard is visible)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: keyboardOpen,
                    child: AnimatedSlide(
                      offset: keyboardOpen ? const Offset(0, 1.4) : Offset.zero,
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity: keyboardOpen ? 0.0 : 1.0,
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOut,
                        child: FlNavigationDock(
                          destinations: _destinations,
                          selectedIndex: _tabIndex,
                          onSelected: _switchTab,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// FlClash `LiveStatusButton`: floating tinted liquid glass pill in the top bar
  /// showing live connection state / latency and toggling connection with elastic bounce.
  Widget? _buildLiveStatusButton(BuildContext context, BridgeController ctrl) {
    if (ctrl.activeProfile == null) return null;
    final scheme = Theme.of(context).colorScheme;
    final status = context.flStatus;

    final (IconData icon, String label, Color? tint, Color fg) =
        switch (ctrl.connectionState) {
      BridgeConnectionState.connected => ctrl.isDemoMode
          ? (
              Icons.stop_rounded,
              '演示 ${ctrl.wsLatencyMs ?? 21}ms',
              scheme.primaryContainer,
              scheme.onPrimaryContainer,
            )
          : (
              Icons.stop_rounded,
              ctrl.wsLatencyMs != null ? '${ctrl.wsLatencyMs}ms' : '已连接',
              status.okContainer,
              status.onOkContainer,
            ),
      BridgeConnectionState.connecting => (
          Icons.sync_rounded,
          '连接中',
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
        ),
      BridgeConnectionState.reconnecting => (
          Icons.sync_problem_rounded,
          '重连中',
          status.warnContainer,
          status.onWarnContainer,
        ),
      BridgeConnectionState.error => (
          Icons.play_arrow_rounded,
          '重试',
          scheme.errorContainer,
          scheme.onErrorContainer,
        ),
      BridgeConnectionState.disconnected => (
          Icons.play_arrow_rounded,
          '连接',
          null,
          scheme.primary,
        ),
    };

    return FlGlassBarButton(
      icon: icon,
      label: label,
      tooltip: ctrl.isDemoMode
          ? '退出演示模式'
          : (ctrl.isActive ? '断开服务器连接' : '连接服务器'),
      tintColor: tint,
      foregroundColor: fg,
      onTap: () => ctrl.toggleConnection(),
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  final FlDockDestination dest;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarNavItem({
    required this.dest,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ElasticPress(
      onTap: onTap,
      maxScaleBoost: 0.08,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: ShapeDecoration(
          color: selected
              ? scheme.onSurface.withValues(alpha: 0.08)
              : Colors.transparent,
          shape: FlShape.all(14),
        ),
        child: Column(
          children: [
            Icon(
              selected ? dest.selectedIcon : dest.icon,
              size: 22,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 4),
            Text(
              dest.label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
