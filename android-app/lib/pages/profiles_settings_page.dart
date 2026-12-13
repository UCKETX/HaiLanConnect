import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../services/api_client.dart';
import '../services/bridge_controller.dart';
import '../services/tls_http_client.dart';
import '../theme/flclash_theme.dart';
import '../widgets/elastic_motion.dart';
import '../widgets/fl_card.dart';
import '../widgets/fl_controls.dart';
import '../widgets/fl_navigation_dock.dart';
import '../widgets/fl_toast.dart';
import '../widgets/tls_trust_sheet.dart';

/// Opens the ultra-clean 3-field FlClash floating sheet to add or edit a Paper server:
/// Address + Port + Auth Token (from `plugins/HaiLanConnect/config.yml`).
Future<void> showServerConnectSheet(
  BuildContext context, {
  required BridgeController controller,
  ServerProfile? existing,
}) async {
  final saved = await showFlBottomSheet<ServerProfile>(
    context: context,
    title: existing == null ? '连接服务器' : '编辑服务器',
    subtitle: '填入地址、端口与服务端 config.yml 中的认证密钥',
    builder: (ctx) => _ServerConnectSheetBody(existing: existing),
  );

  if (saved != null) {
    await controller.saveProfile(saved, selectAfterSave: true);
    if (context.mounted) {
      if (controller.pendingCertChallenge != null) {
        FlToast.info(context, '已保存 ${saved.name}，请核对服务器 TLS 证书指纹');
      } else if (controller.isConnected) {
        FlToast.success(context, '已保存并连接 ${saved.name} (${saved.endpointLabel})');
      } else {
        FlToast.info(context, '已保存 ${saved.name} (${saved.endpointLabel})');
      }
    }
  }
}

class _ServerConnectSheetBody extends StatefulWidget {
  final ServerProfile? existing;

  const _ServerConnectSheetBody({this.existing});

  @override
  State<_ServerConnectSheetBody> createState() => _ServerConnectSheetBodyState();
}

class _ServerConnectSheetBodyState extends State<_ServerConnectSheetBody> {
  late final TextEditingController _hostCtrl;
  late final TextEditingController _portCtrl;
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _nameCtrl;
  late bool _useTls;
  bool _obscureToken = true;
  late bool _showAdvanced;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _hostCtrl = TextEditingController(text: e?.host ?? '');
    _portCtrl = TextEditingController(text: (e?.port ?? 25580).toString());
    _tokenCtrl = TextEditingController(text: e?.token ?? '');
    _nameCtrl = TextEditingController(
      text: (e != null && e.name != e.host) ? e.name : '',
    );
    _useTls = e?.useTls ?? true;
    _showAdvanced = e != null &&
        (!e.useTls || (e.name.isNotEmpty && e.name != e.host));
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _tokenCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = ServerProfile.parseEndpoint(
      _hostCtrl.text,
      _portCtrl.text,
      fallbackTls: _useTls,
    );
    final token = _tokenCtrl.text.trim();
    if (parsed.host.isEmpty) {
      setState(() => _validationError = '请填写服务器地址（IP 或域名）');
      return;
    }
    if (token.isEmpty) {
      setState(() => _validationError = '请填写认证密钥（在服务端 config.yml 查看）');
      return;
    }
    final customName = _nameCtrl.text.trim();
    final existing = widget.existing;
    final endpointUnchanged = existing != null &&
        existing.host == parsed.host &&
        existing.port == parsed.port &&
        existing.useTls == parsed.useTls;
    final profile = ServerProfile(
      id: existing?.id ?? 'srv_${DateTime.now().millisecondsSinceEpoch}',
      name: customName.isEmpty ? parsed.host : customName,
      host: parsed.host,
      port: parsed.port,
      token: token,
      useTls: parsed.useTls,
      certFingerprint: endpointUnchanged ? existing.certFingerprint : null,
    );
    Navigator.pop(context, profile);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FlGroupedCard(
          dividerIndent: 52,
          children: [
            _SheetFieldRow(
              icon: Icons.dns_outlined,
              label: '服务器地址',
              child: TextField(
                controller: _hostCtrl,
                textInputAction: TextInputAction.next,
                style: FlText.subheadline(context),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  hintText: '如 1.2.3.4 或 mc.example.com',
                  hintStyle: FlText.footnote(context),
                ),
                onChanged: (_) {
                  if (_validationError != null) {
                    setState(() => _validationError = null);
                  }
                },
              ),
            ),
            _SheetFieldRow(
              icon: Icons.tag_rounded,
              label: '端口号',
              child: TextField(
                controller: _portCtrl,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                style: FlText.subheadline(context).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  hintText: '25580',
                  hintStyle: FlText.footnote(context),
                ),
              ),
            ),
            _SheetFieldRow(
              icon: Icons.vpn_key_outlined,
              label: '认证密钥 (Token)',
              trailing: IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  _obscureToken ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                  size: 19,
                  color: scheme.onSurfaceVariant,
                ),
                onPressed: () => setState(() => _obscureToken = !_obscureToken),
              ),
              child: TextField(
                controller: _tokenCtrl,
                obscureText: _obscureToken,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                style: FlText.subheadline(context),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  hintText: '查看服务端 config.yml 的 security.token',
                  hintStyle: FlText.footnote(context),
                ),
                onChanged: (_) {
                  if (_validationError != null) {
                    setState(() => _validationError = null);
                  }
                },
              ),
            ),
          ],
        ),

        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.shield_outlined, size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '默认启用内置 TLS 加密直连（首次自动校验 SHA-256 指纹）；密钥保存在服务端 config.yml 与手机 Keystore 硬件加密存储中。',
                  style: FlText.caption(context).copyWith(height: 1.4),
                ),
              ),
            ],
          ),
        ),

        // Optional collapsible section for custom nickname & HTTPS/WSS
        const SizedBox(height: 10),
        FlPressSurface(
          borderRadius: 14,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          onTap: () => setState(() => _showAdvanced = !_showAdvanced),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _showAdvanced
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                '可选设置（备注名 / HTTPS）',
                style: FlText.caption(context, emphasized: true),
              ),
            ],
          ),
        ),

        AnimatedCrossFade(
          duration: const Duration(milliseconds: 220),
          crossFadeState:
              _showAdvanced ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          firstChild: const SizedBox.shrink(),
          secondChild: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FlGroupedCard(
              dividerIndent: 52,
              children: [
                _SheetFieldRow(
                  icon: Icons.badge_outlined,
                  label: '备注名称（留空自动使用地址）',
                  child: TextField(
                    controller: _nameCtrl,
                    style: FlText.subheadline(context),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: '例如：主生存服',
                      hintStyle: FlText.footnote(context),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline_rounded,
                          size: 20, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'HTTPS / WSS 加密（强烈推荐）',
                              style: FlText.subheadline(context, emphasized: true),
                            ),
                            Text(
                              _useTls
                                  ? '已开启端到端 TLS 加密，支持插件内置自签证书 TOFU 固定'
                                  : '已关闭加密：密钥与指令将明文传输，仅限受信任内网使用',
                              style: FlText.caption(
                                context,
                                color: _useTls ? null : scheme.error,
                              ),
                            ),
                          ],
                        ),
                      ),
                      FlSwitch(
                        value: _useTls,
                        onChanged: (v) => setState(() => _useTls = v),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        if (_validationError != null) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              _validationError!,
              style: FlText.caption(context, emphasized: true, color: scheme.error),
            ),
          ),
        ],

        const SizedBox(height: 16),
        ElasticPress(
          maxScaleBoost: 0.04,
          onTap: _submit,
          child: Container(
            width: double.infinity,
            height: 48,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: scheme.primary,
              shape: FlShape.full,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.bolt_rounded, size: 19, color: scheme.onPrimary),
                const SizedBox(width: 6),
                Text(
                  widget.existing == null ? '保存并连接' : '保存更改',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SheetFieldRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Widget child;
  final Widget? trailing;

  const _SheetFieldRow({
    required this.icon,
    required this.label,
    required this.child,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: FlText.caption(context, emphasized: true)),
                const SizedBox(height: 3),
                child,
              ],
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class ProfilesSettingsPage extends StatelessWidget {
  final BridgeController controller;

  const ProfilesSettingsPage({super.key, required this.controller});

  Future<void> _testProfile(BuildContext context, ServerProfile profile) async {
    final sw = Stopwatch()..start();
    try {
      final api = BridgeApiClient(profile, timeout: const Duration(seconds: 8));
      final overview = await api.fetchOverview();
      sw.stop();
      if (context.mounted) {
        final roleTag = overview.auth != null ? ' · ${overview.auth!.role.labelZh}' : '';
        FlToast.success(
          context,
          '连接成功 (${sw.elapsedMilliseconds}ms) · ${overview.server.name}$roleTag · TPS ${overview.server.tps1m.toStringAsFixed(1)}',
        );
      }
    } on UntrustedCertificateException catch (challenge) {
      if (!context.mounted) return;
      final trusted = await showTlsTrustSheet(context, challenge: challenge);
      if (trusted && context.mounted) {
        await controller.pinCertificateForProfile(profile.id, challenge.sha256Fingerprint);
        final updated = profile.copyWith(certFingerprint: challenge.sha256Fingerprint);
        if (context.mounted) {
          await _testProfile(context, updated);
        }
      }
    } catch (e) {
      if (context.mounted) {
        FlToast.error(context, '测试失败: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = context.flStatus;
    final topPad = FlFloatingHeader.topClearance(context);
    final bottomPad = FlDockInsetScope.of(context);

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      padding: EdgeInsets.fromLTRB(16, topPad + 4, 16, bottomPad + 20),
      children: [
        // 1. Server Profiles Section (Simplified: Direct Add with Address + Port + Token)
        FlSectionHeader(
          title: '服务器节点',
          trailing: ElasticPress(
            onTap: () => showServerConnectSheet(context, controller: controller),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: ShapeDecoration(
                color: scheme.primary,
                shape: FlShape.full,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add_rounded, size: 16, color: scheme.onPrimary),
                  const SizedBox(width: 4),
                  Text(
                    '添加服务器',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: scheme.onPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        if (controller.profiles.isEmpty)
          FlDashboardCard(
            radius: FlCorner.listGroup,
            onTap: () => showServerConnectSheet(context, controller: controller),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  FlNotchedBadge(
                    size: 40,
                    backgroundColor: FlSurfaceLevel.block.colorOf(scheme),
                    child: Icon(Icons.add_circle_outline_rounded,
                        size: 20, color: scheme.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '点击添加 Paper 服务器',
                          style: FlText.subheadline(context, emphasized: true),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '仅需填写地址、端口号与 config.yml 认证密钥',
                          style: FlText.caption(context),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          )
        else
          FlGroupedCard(
            dividerIndent: 68,
            showShadow: true,
            children: controller.profiles.map((p) {
              final isSelected = controller.activeProfile?.id == p.id && !controller.isDemoMode;
              final isLive = isSelected && controller.isConnected;
              return FlPressSurface(
                borderRadius: 0,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                onTap: () => controller.selectProfile(p.id),
                child: Row(
                  children: [
                    FlNotchedBadge(
                      size: 42,
                      backgroundColor: isSelected
                          ? scheme.primaryContainer
                          : FlSurfaceLevel.block.colorOf(scheme),
                      statusDotColor: isLive
                          ? status.ok
                          : (isSelected ? scheme.primary : null),
                      child: Icon(
                        Icons.dns_rounded,
                        size: 20,
                        color: isSelected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: FlText.subheadline(context, emphasized: true),
                                ),
                              ),
                              if (p.useTls) ...[
                                const SizedBox(width: 6),
                                FlStatusPill(
                                  label: p.hasPinnedCert ? 'TLS · 已固定' : 'TLS',
                                  tone: FlPillTone.ok,
                                ),
                              ] else ...[
                                const SizedBox(width: 6),
                                const FlStatusPill(label: '明文', tone: FlPillTone.warn),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            p.endpointLabel,
                            style: FlText.caption(context).copyWith(fontFamily: 'monospace'),
                          ),
                        ],
                      ),
                    ),
                    if (isSelected)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(Icons.check_rounded, size: 20, color: scheme.primary),
                      ),
                    PopupMenuButton<String>(
                      icon: Icon(Icons.more_horiz_rounded, color: scheme.onSurfaceVariant),
                      onSelected: (action) async {
                        switch (action) {
                          case 'test':
                            await _testProfile(context, p);
                            break;
                          case 'edit':
                            await showServerConnectSheet(
                              context,
                              controller: controller,
                              existing: p,
                            );
                            break;
                          case 'unpin':
                            await controller.clearPinnedCertificate(p.id);
                            if (context.mounted) {
                              FlToast.info(context, '已清除 ${p.name} 的固定证书指纹，下次连接将重新核对');
                            }
                            break;
                          case 'delete':
                            await controller.deleteProfile(p.id);
                            break;
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'test', child: Text('测试连通性')),
                        const PopupMenuItem(value: 'edit', child: Text('编辑配置')),
                        if (p.hasPinnedCert)
                          const PopupMenuItem(value: 'unpin', child: Text('重置固定证书')),
                        const PopupMenuItem(value: 'delete', child: Text('删除节点')),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          ),

        const SizedBox(height: 14),
        FlGroupedCard(
          showShadow: true,
          children: [
            _SettingsSwitchRow(
              icon: Icons.science_outlined,
              title: '本地演示模式 (Demo)',
              subtitle: '无需部署服务端，完整预览热力图、实时曲线、经济与控制台',
              value: controller.isDemoMode,
              onChanged: (enabled) {
                if (enabled) {
                  controller.enterDemoMode();
                } else {
                  controller.exitDemoMode();
                }
              },
            ),
          ],
        ),

        const SizedBox(height: 20),

        // 2. Liquid Glass & Visual Appearance Section (FlClash v0.9.5 Theme Controls)
        const FlSectionHeader(title: '液态玻璃与外观'),
        FlGroupedCard(
          dividerIndent: 16,
          showShadow: true,
          children: [
            // Theme Mode Segmented Control
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('深浅色模式', style: FlText.subheadline(context, emphasized: true)),
                  const SizedBox(height: 10),
                  FlSegmentedControl<ThemeMode>(
                    items: const [
                      (ThemeMode.system, '跟随系统'),
                      (ThemeMode.light, '浅色'),
                      (ThemeMode.dark, '深色'),
                    ],
                    selected: controller.themeMode,
                    onChanged: controller.setThemeMode,
                  ),
                ],
              ),
            ),

            // Liquid Glass master toggle
            _SettingsSwitchRow(
              icon: Icons.auto_awesome_rounded,
              title: '液态玻璃效果 (Liquid Glass)',
              subtitle: '浮动导航栏、顶栏按钮与按压水滴折射光效',
              value: controller.liquidGlassEnabled,
              onChanged: controller.setLiquidGlassEnabled,
            ),

            // High-quality GLSL refraction toggle
            if (controller.liquidGlassEnabled)
              _SettingsSwitchRow(
                icon: Icons.blur_on_rounded,
                title: '极致光学折射 (GLSL Shader)',
                subtitle: '开启边缘折射与微弱色散，关闭可切换轻量化高斯模糊',
                value: controller.liquidGlassHighQuality,
                onChanged: controller.setLiquidGlassHighQuality,
              ),

            // Pure black AMOLED toggle
            _SettingsSwitchRow(
              icon: Icons.contrast_rounded,
              title: '纯黑暗色模式 (AMOLED)',
              subtitle: '深色模式下画布使用纯黑，保留清晰卡片阶梯层次',
              value: controller.pureBlack,
              onChanged: controller.setPureBlack,
            ),

            // Dynamic Material You color toggle
            _SettingsSwitchRow(
              icon: Icons.color_lens_outlined,
              title: '系统壁纸动态取色',
              subtitle: 'Android 12+ 自动提取壁纸强调色',
              value: controller.useDynamicColor,
              onChanged: controller.setUseDynamicColor,
            ),

            // Curated FlClash color swatches
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('强调色', style: FlText.subheadline(context, emphasized: true)),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 12,
                    children: List.generate(FlClashTheme.presets.length, (idx) {
                      final preset = FlClashTheme.presets[idx];
                      final selected =
                          controller.seedColorIndex == idx && !controller.useDynamicColor;
                      return ElasticPress(
                        maxScaleBoost: 0.14,
                        onTap: () async {
                          if (controller.useDynamicColor) {
                            await controller.setUseDynamicColor(false);
                          }
                          await controller.setSeedColorIndex(idx);
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: preset.color,
                                shape: BoxShape.circle,
                                boxShadow: selected
                                    ? [
                                        BoxShadow(
                                          color: preset.color.withValues(alpha: 0.45),
                                          blurRadius: 12,
                                          spreadRadius: 1,
                                        ),
                                      ]
                                    : null,
                              ),
                              child: selected
                                  ? const Icon(Icons.check_rounded, color: Colors.white, size: 19)
                                  : null,
                            ),
                            const SizedBox(height: 5),
                            Text(preset.name, style: FlText.caption(context)),
                          ],
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
          ],
        ),

        const SizedBox(height: 20),

        // 3. About Section
        const FlSectionHeader(title: '关于'),
        FlGroupedCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'HaiLanConnect v1.0.2 · Liquid Glass & Zero-Trust TLS\n配合 Paper 1.21.x 插件 HaiLanConnect 使用，内置端到端 TLS + TOFU 证书指纹固定、Android Keystore 硬件加密密钥存储与三级角色分级，实时监控 VPS CPU / 内存 / 负载热力图 / 运行时长与 TPS，并集成 Vault 经济、LuckPerms 权限组、多封禁插件联动、白名单管理、玩家控制与流式控制台。',
                style: FlText.footnote(context).copyWith(height: 1.55),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// FlClash `DashboardSwitchRow`-style setting row:
/// morphing 6-sided scalloped Cookie badge when ON -> calm neutral circle when OFF.
class _SettingsSwitchRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SettingsSwitchRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return FlPressSurface(
      borderRadius: 0,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      onTap: () => onChanged(!value),
      child: Row(
        children: [
          CookieBadge(active: value, icon: icon, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: FlText.subheadline(context, emphasized: true)),
                const SizedBox(height: 2),
                Text(subtitle, style: FlText.caption(context)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FlSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
