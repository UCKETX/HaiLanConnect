import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hailan_connect/models/system_metrics.dart';
import 'package:hailan_connect/pages/console_page.dart';
import 'package:hailan_connect/pages/players_page.dart';
import 'package:hailan_connect/services/bridge_controller.dart';
import 'package:hailan_connect/services/demo_bridge_client.dart';
import 'package:hailan_connect/services/tls_http_client.dart';
import 'package:hailan_connect/services/token_storage.dart';
import 'package:hailan_connect/theme/flclash_theme.dart';
import 'package:hailan_connect/widgets/fl_controls.dart';
import 'package:hailan_connect/widgets/fl_navigation_dock.dart';
import 'package:hailan_connect/widgets/fl_toast.dart';
import 'package:hailan_connect/widgets/group_detail_sheet.dart';
import 'package:hailan_connect/widgets/liquid_glass.dart';
import 'package:hailan_connect/widgets/server_heatmap_card.dart';
import 'package:hailan_connect/widgets/tls_trust_sheet.dart';

Widget _wrapTestApp(Widget child) {
  return LiquidGlassScope(
    enabled: false,
    highQuality: false,
    child: MaterialApp(
      theme: FlClashTheme.buildTheme(
        brightness: Brightness.light,
        seedColor: FlClashTheme.presets.first.color,
      ),
      builder: (context, inner) => FlToastHost(
        child: inner ?? const SizedBox.shrink(),
      ),
      home: FlDockInsetScope(
        bottomInset: 96,
        child: Scaffold(body: child),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ServerHeatmapCard switches cleanly between 7-day and live load views', (tester) async {
    final demo = DemoBridgeApiClient();
    final overview = demo.buildOverview();
    final history = demo.generateInitialHistory();

    await tester.pumpWidget(
      _wrapTestApp(
        SingleChildScrollView(
          child: ServerHeatmapCard(overview: overview, metricHistory: history),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('7日活跃'), findsOneWidget);
    expect(find.text('实时负载'), findsOneWidget);

    await tester.tap(find.text('实时负载'));
    await tester.pumpAndSettle();
    expect(find.text('实时负载'), findsOneWidget);
  });

  testWidgets('FlToastHost renders and dismisses top atomic pill toast', (tester) async {
    late BuildContext capturedCtx;
    await tester.pumpWidget(
      _wrapTestApp(
        Builder(
          builder: (ctx) {
            capturedCtx = ctx;
            return const Center(child: Text('Body'));
          },
        ),
      ),
    );

    FlToast.success(capturedCtx, '已连接测试节点');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('已连接测试节点'), findsOneWidget);

    FlToastHost.maybeOf(capturedCtx)?.dismiss();
    await tester.pumpAndSettle();
    expect(find.text('已连接测试节点'), findsNothing);
  });

  testWidgets('ConsolePage shows RBAC lock screen for viewer role', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = BridgeController(tokenStorage: InMemoryTokenStorage());
    addTearDown(controller.dispose);
    await controller.enterDemoMode(startTimers: false);
    controller.authInfo = const AuthInfo(tokenId: 'tv-readonly', role: AuthRole.viewer);

    await tester.pumpWidget(_wrapTestApp(ConsolePage(controller: controller)));
    await tester.pump();

    expect(find.text('控制台访问受限'), findsOneWidget);
    expect(find.textContaining('只读'), findsOneWidget);
  });

  testWidgets('showTlsTrustSheet renders TOFU fingerprint and MITM mismatch warning', (tester) async {
    late BuildContext capturedCtx;
    bool? trustedResult;

    await tester.pumpWidget(
      _wrapTestApp(
        Builder(
          builder: (ctx) {
            capturedCtx = ctx;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final fpNew = List.generate(32, (i) => (i + 1).toRadixString(16).padLeft(2, '0')).join(':').toUpperCase();
    final fpOld = List.generate(32, (i) => (i + 33).toRadixString(16).padLeft(2, '0')).join(':').toUpperCase();

    final future = showTlsTrustSheet(
      capturedCtx,
      challenge: UntrustedCertificateException(
        profileId: 'srv_1',
        host: 'mc.example.com',
        port: 25580,
        sha256Fingerprint: fpNew,
        expectedFingerprint: fpOld,
        subject: 'CN=HaiLanConnect',
        issuer: 'CN=HaiLanConnect',
        validUntil: DateTime(2036, 1, 1),
      ),
    ).then((v) => trustedResult = v);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('TLS 证书指纹已变更'), findsOneWidget);
    expect(find.text('确认更换并固定证书'), findsOneWidget);

    await tester.tap(find.text('确认更换并固定证书'));
    await tester.pumpAndSettle();
    await future;
    expect(trustedResult, isTrue);
  });

  testWidgets('FlNavigationDock routes fast cross-tab taps to exact tapped destinations', (tester) async {
    int selectedIndex = 0;
    const destinations = [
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

    await tester.pumpWidget(
      _wrapTestApp(
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.bottomCenter,
            child: FlNavigationDock(
              destinations: destinations,
              selectedIndex: selectedIndex,
              onSelected: (idx) => setState(() => selectedIndex = idx),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> quickTap(String label, Duration hold) async {
      final center = tester.getCenter(find.text(label).first);
      final gesture = await tester.startGesture(center);
      if (hold > Duration.zero) {
        await tester.pump(hold);
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    // Regression: fast 45ms tap from 仪表盘(0) -> 配置(3) must land on 3, NOT 控制台(2)
    await quickTap('配置', const Duration(milliseconds: 45));
    expect(selectedIndex, 3);

    // Regression: fast 45ms tap from 配置(3) -> 仪表盘(0) must land on 0, NOT 管理(1)
    await quickTap('仪表盘', const Duration(milliseconds: 45));
    expect(selectedIndex, 0);

    // Instant 0ms taps across all destinations
    await quickTap('控制台', Duration.zero);
    expect(selectedIndex, 2);

    await quickTap('管理', Duration.zero);
    expect(selectedIndex, 1);

    // Drag across dock from 管理(1) to 配置(3)
    final start = tester.getCenter(find.text('管理').first);
    final end = tester.getCenter(find.text('配置').first);
    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 24));
    await drag.moveTo(Offset.lerp(start, end, 0.5)!);
    await tester.pump(const Duration(milliseconds: 24));
    await drag.moveTo(end);
    await tester.pump(const Duration(milliseconds: 24));
    await drag.up();
    await tester.pumpAndSettle();
    expect(selectedIndex, 3);
  });

  testWidgets('GroupDetailSheet toggles existing permission node between true and false via FlSwitch', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = BridgeController(tokenStorage: InMemoryTokenStorage());
    addTearDown(controller.dispose);
    await controller.enterDemoMode(startTimers: false);

    final mvp = controller.luckPermsGroups.firstWhere((g) => g.name == 'mvp');
    expect(mvp.permissions.firstWhere((p) => p.key == 'essentials.fly').value, isTrue);

    await tester.pumpWidget(
      _wrapTestApp(
        GroupDetailSheet(controller: controller, initialGroup: mvp),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('essentials.fly'), findsOneWidget);
    final switches = find.byType(FlSwitch);
    expect(switches, findsWidgets);

    // Tap first permission switch (essentials.enderchest / essentials.fly sorted)
    final firstKey = mvp.permissions.first.key;
    await tester.ensureVisible(switches.first);
    await tester.pumpAndSettle();
    await tester.tap(switches.first);
    await tester.pumpAndSettle();

    final updatedGroup = controller.luckPermsGroups.firstWhere((g) => g.name == 'mvp');
    expect(
      updatedGroup.permissions.firstWhere((p) => p.key == firstKey).value,
      isFalse,
    );
    expect(find.text('拒绝 (false)'), findsOneWidget);
  });

  testWidgets('PlayersPage whitelist tab toggles whitelist, adds and removes players', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = BridgeController(tokenStorage: InMemoryTokenStorage());
    addTearDown(controller.dispose);
    await controller.enterDemoMode(startTimers: false);

    await tester.pumpWidget(
      _wrapTestApp(
        ListenableBuilder(
          listenable: controller,
          builder: (_, __) => PlayersPage(controller: controller),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('白名单').first);
    await tester.pumpAndSettle();

    expect(find.text('服务器白名单'), findsOneWidget);
    expect(controller.whitelistOverview?.enabled, isFalse);

    // Enable whitelist via first FlSwitch
    await tester.tap(find.byType(FlSwitch).first);
    await tester.pumpAndSettle();
    expect(controller.whitelistOverview?.enabled, isTrue);

    // Add a player via Add button + dialog
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)),
      'NewBuilder',
    );
    await tester.tap(find.widgetWithText(FilledButton, '添加'));
    await tester.pumpAndSettle();

    expect(
      controller.whitelistOverview?.players.any((p) => p.name == 'NewBuilder'),
      isTrue,
    );

    // Switch to Banned tab and unban with reason dialog
    await tester.tap(find.text('封禁').first);
    await tester.pumpAndSettle();
    expect(find.text('GriefBot_99'), findsOneWidget);

    await tester.tap(find.text('解封').first);
    await tester.pumpAndSettle();
    expect(find.text('解封理由'), findsOneWidget);

    await tester.tap(find.text('申诉通过'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '确认解封'));
    await tester.pumpAndSettle();

    expect(
      controller.playersOverview?.banned.any((b) => b.name == 'GriefBot_99'),
      isFalse,
    );
  });
}
