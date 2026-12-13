import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/economy_models.dart';
import '../models/luckperms_models.dart';
import '../models/player_models.dart';
import '../services/bridge_controller.dart';
import '../theme/flclash_theme.dart';
import '../widgets/elastic_motion.dart';
import '../widgets/fl_card.dart';
import '../widgets/fl_controls.dart';
import '../widgets/fl_navigation_dock.dart';
import '../widgets/fl_toast.dart';
import '../widgets/group_detail_sheet.dart';
import '../widgets/player_detail_sheet.dart';

class PlayersPage extends StatefulWidget {
  final BridgeController controller;

  const PlayersPage({super.key, required this.controller});

  @override
  State<PlayersPage> createState() => _PlayersPageState();
}

class _PlayersPageState extends State<PlayersPage> {
  int _section = 0; // 0: Players, 1: Economy, 2: LuckPerms, 3: Bans, 4: Whitelist
  int _prevSection = 0;
  String _searchQuery = '';
  String _whitelistQuery = '';
  bool _whitelistBusy = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _whitelistSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _refreshCurrentSection(silent: true);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _whitelistSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshCurrentSection({bool silent = false}) async {
    switch (_section) {
      case 0:
      case 3:
        await widget.controller.refreshPlayers(silent: silent);
        break;
      case 1:
        await widget.controller.refreshEconomy(silent: silent);
        break;
      case 2:
        await widget.controller.refreshLuckPermsGroups(silent: silent);
        break;
      case 4:
        await widget.controller.refreshWhitelist(silent: silent);
        break;
    }
  }

  Future<void> _lookupOfflinePlayerDialog() async {
    final api = widget.controller.apiClient;
    if (api == null) return;
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('查询任意玩家（支持离线）'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '玩家名称或 UUID',
            hintText: '输入曾登录过服务器的玩家名',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('查询')),
        ],
      ),
    );
    if (ok != true || ctrl.text.trim().isEmpty) return;

    try {
      final player = await api.lookupPlayer(ctrl.text.trim());
      if (!mounted) return;
      await PlayerDetailSheet.show(
        context,
        controller: widget.controller,
        player: player,
      );
    } catch (e) {
      if (!mounted) return;
      FlToast.error(context, e.toString());
    }
  }

  Future<void> _createGroupDialog() async {
    final api = widget.controller.apiClient;
    if (api == null) return;
    final nameCtrl = TextEditingController();
    final weightCtrl = TextEditingController(text: '10');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建 LuckPerms 权限组'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '权限组名称',
                hintText: '如 vip / mvp / helper',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: weightCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '权重 (数字越大优先级越高)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('创建')),
        ],
      ),
    );
    if (ok != true || nameCtrl.text.trim().isEmpty) return;

    try {
      await api.createLuckPermsGroup(
        name: nameCtrl.text.trim(),
        weight: int.tryParse(weightCtrl.text.trim()) ?? 0,
      );
      await widget.controller.refreshLuckPermsGroups(silent: true);
      if (mounted) {
        FlToast.success(context, '已创建权限组 ${nameCtrl.text.trim()}');
      }
    } catch (e) {
      if (mounted) {
        FlToast.error(context, e.toString());
      }
    }
  }

  Future<void> _unbanPlayer(BannedPlayerInfo banned) async {
    final api = widget.controller.apiClient;
    if (api == null) return;
    final reasonCtrl = TextEditingController(text: '管理员解封');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解封玩家 - ${banned.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: reasonCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '解封理由',
                hintText: 'LiteBans 等插件开启理由校验时必填',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: ['管理员解封', '申诉通过', '误封解除'].map((preset) {
                return ActionChip(
                  label: Text(preset),
                  onPressed: () => reasonCtrl.text = preset,
                );
              }).toList(),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认解封')),
        ],
      ),
    );
    if (ok != true) return;

    final reason = reasonCtrl.text.trim().isEmpty ? '管理员解封' : reasonCtrl.text.trim();
    try {
      final msg = await api.playerAction(
        action: 'unban',
        target: banned.uuid.isNotEmpty ? banned.uuid : banned.name,
        reason: reason,
      );
      await widget.controller.refreshPlayers(silent: true);
      if (mounted) {
        FlToast.success(context, msg);
      }
    } catch (e) {
      if (mounted) {
        FlToast.error(context, e.toString());
      }
    }
  }

  Future<void> _updateWhitelistSettings({bool? enabled, bool? enforced}) async {
    final api = widget.controller.apiClient;
    if (api == null || _whitelistBusy) return;
    setState(() => _whitelistBusy = true);
    try {
      final updated = await api.updateWhitelistSettings(
        enabled: enabled,
        enforced: enforced,
      );
      widget.controller.applyWhitelistOverview(updated);
      if (mounted) {
        if (enabled != null) {
          FlToast.success(context, enabled ? '已开启服务器白名单' : '已关闭服务器白名单');
        } else if (enforced != null) {
          FlToast.success(context, enforced ? '已开启严格强制白名单' : '已关闭严格强制白名单');
        }
      }
    } catch (e) {
      if (mounted) {
        FlToast.error(context, e.toString());
      }
    } finally {
      if (mounted) setState(() => _whitelistBusy = false);
    }
  }

  Future<void> _addWhitelistDialog() async {
    final api = widget.controller.apiClient;
    if (api == null) return;
    final ctrl = TextEditingController();
    final existingNames = (widget.controller.whitelistOverview?.players ?? const <WhitelistEntry>[])
        .map((e) => e.name.toLowerCase())
        .toSet();
    final quickCandidates = (widget.controller.playersOverview?.online ?? const <PlayerInfo>[])
        .where((p) => !existingNames.contains(p.name.toLowerCase()))
        .take(8)
        .toList();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加白名单玩家'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '玩家名称或 UUID',
                hintText: '支持逗号/空格分隔批量添加',
              ),
            ),
            if (quickCandidates.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                '当前在线未加白玩家',
                style: FlText.caption(ctx, emphasized: true),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: quickCandidates.map((p) {
                  return ActionChip(
                    label: Text(p.name),
                    onPressed: () {
                      final cur = ctrl.text.trim();
                      ctrl.text = cur.isEmpty ? p.name : '$cur, ${p.name}';
                    },
                  );
                }).toList(),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
        ],
      ),
    );
    if (ok != true || ctrl.text.trim().isEmpty) return;

    final tokens = ctrl.text
        .split(RegExp(r'[\s,，;；]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    if (tokens.isEmpty) return;

    setState(() => _whitelistBusy = true);
    int added = 0;
    String? lastErr;
    try {
      for (final token in tokens) {
        try {
          final updated = await api.addWhitelistPlayer(token);
          widget.controller.applyWhitelistOverview(updated);
          added++;
        } catch (e) {
          lastErr = e.toString();
        }
      }
      if (mounted) {
        if (added > 0 && lastErr == null) {
          FlToast.success(context, added == 1 ? '已将 ${tokens.first} 加入白名单' : '已添加 $added 名玩家到白名单');
        } else if (added > 0 && lastErr != null) {
          FlToast.error(context, '成功 $added 名，部分失败: $lastErr');
        } else if (lastErr != null) {
          FlToast.error(context, lastErr);
        }
      }
    } finally {
      if (mounted) setState(() => _whitelistBusy = false);
    }
  }

  Future<void> _removeWhitelistPlayer(WhitelistEntry entry) async {
    final api = widget.controller.apiClient;
    if (api == null || _whitelistBusy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('移出白名单 - ${entry.name}'),
        content: const Text('移出后，当服务器开启白名单时该玩家将无法加入。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _whitelistBusy = true);
    try {
      final updated = await api.removeWhitelistPlayer(
        entry.uuid.isNotEmpty ? entry.uuid : entry.name,
      );
      widget.controller.applyWhitelistOverview(updated);
      if (mounted) {
        FlToast.success(context, '已将 ${entry.name} 移出白名单');
      }
    } catch (e) {
      if (mounted) {
        FlToast.error(context, e.toString());
      }
    } finally {
      if (mounted) setState(() => _whitelistBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topPad = FlFloatingHeader.topClearance(context);
    final bottomPad = FlDockInsetScope.of(context);
    final viewBottom = MediaQuery.viewInsetsOf(context).bottom;

    return RefreshIndicator(
      edgeOffset: topPad,
      onRefresh: () => _refreshCurrentSection(silent: false),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
        padding: EdgeInsets.fromLTRB(
          16,
          topPad + 4,
          16,
          math.max(bottomPad + 16, viewBottom + 16),
        ),
        children: [
          // Physics-driven sliding pill SegmentedControl
          FlSegmentedControl<int>(
            items: const [
              (0, '玩家'),
              (1, '经济'),
              (2, '权限组'),
              (3, '封禁'),
              (4, '白名单'),
            ],
            selected: _section,
            onChanged: (next) {
              setState(() {
                _prevSection = _section;
                _section = next;
              });
              _refreshCurrentSection(silent: false);
            },
          ),
          const SizedBox(height: 14),

          // Context toolbar per section
          if (_section == 0) ...[
            Row(
              children: [
                Expanded(
                  child: Container(
                    height: 44,
                    decoration: ShapeDecoration(
                      color: FlSurfaceLevel.card.colorOf(scheme),
                      shape: FlShape.full,
                    ),
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        hintText: '搜索在线玩家 / 权限组...',
                        hintStyle: FlText.subheadline(context, color: scheme.onSurfaceVariant),
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                      onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ElasticPress(
                  onTap: _lookupOfflinePlayerDialog,
                  child: Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: ShapeDecoration(
                      color: FlSurfaceLevel.card.colorOf(scheme),
                      shape: FlShape.full,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.person_search_rounded, size: 19, color: scheme.primary),
                        const SizedBox(width: 6),
                        Text(
                          '离线查',
                          style: FlText.footnote(context, emphasized: true, color: scheme.onSurface),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ] else if (_section == 2) ...[
            FlSectionHeader(
              title: 'LuckPerms 权限组 (${widget.controller.luckPermsGroups.length})',
              trailing: widget.controller.canModifyLuckPerms
                  ? ElasticPress(
                      onTap: _createGroupDialog,
                      child: Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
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
                              '新建权限组',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : null,
            ),
          ],

          // OriginOS 7 directional Atomic Spring section transition
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            switchInCurve: AtomicSpringCurve.standard,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) {
              final dir = _section >= _prevSection ? 1.0 : -1.0;
              final isIncoming = child.key == ValueKey<int>(_section);
              final slideDir = isIncoming ? dir : -dir;
              return FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: Offset(slideDir * 0.045, 0),
                    end: Offset.zero,
                  ).animate(anim),
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.982, end: 1.0).animate(anim),
                    child: child,
                  ),
                ),
              );
            },
            child: KeyedSubtree(
              key: ValueKey<int>(_section),
              child: switch (_section) {
                0 => _buildOnlinePlayersSection(context),
                1 => _buildEconomySection(context),
                2 => _buildGroupsSection(context),
                3 => _buildBannedSection(context),
                _ => _buildWhitelistSection(context),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOnlinePlayersSection(BuildContext context) {
    final ctrl = widget.controller;
    final scheme = Theme.of(context).colorScheme;

    if (ctrl.activeProfile == null) {
      return _emptyCard('请先配置并连接服务器');
    }
    if (ctrl.loadingPlayers && ctrl.playersOverview == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 64),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (ctrl.playersError != null && ctrl.playersOverview == null) {
      return _emptyCard(ctrl.playersError!, isError: true);
    }

    final all = ctrl.playersOverview?.online ?? const <PlayerInfo>[];
    final filtered = _searchQuery.isEmpty
        ? all
        : all.where((p) {
            return p.name.toLowerCase().contains(_searchQuery) ||
                p.primaryGroup.toLowerCase().contains(_searchQuery) ||
                p.world.toLowerCase().contains(_searchQuery);
          }).toList();

    if (filtered.isEmpty) {
      return _emptyCard(
        all.isEmpty ? '当前没有在线玩家\n可点击右上角“离线查”管理离线玩家' : '未找到匹配的在线玩家',
      );
    }

    return FlGroupedCard(
      dividerIndent: 68,
      showShadow: true,
      children: filtered.map((p) {
        final status = context.flStatus;
        final pingTone = p.ping < 80
            ? FlPillTone.ok
            : (p.ping < 180 ? FlPillTone.warn : FlPillTone.error);
        final pingDotColor = p.ping < 80
            ? status.ok
            : (p.ping < 180 ? status.warn : scheme.error);

        return FlPressSurface(
          borderRadius: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          onTap: () => PlayerDetailSheet.show(
            context,
            controller: widget.controller,
            player: p,
          ),
          child: Row(
            children: [
              FlNotchedBadge(
                size: 42,
                radius: 14,
                backgroundColor: FlSurfaceLevel.block.colorOf(scheme),
                statusDotColor: pingDotColor,
                child: Text(
                  p.name.isNotEmpty ? p.name[0].toUpperCase() : '?',
                  style: FlText.headline(context, color: scheme.primary),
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
                        if (p.primaryGroup.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          FlStatusPill(label: p.primaryGroup, tone: FlPillTone.primary),
                        ],
                        if (p.op) ...[
                          const SizedBox(width: 6),
                          const FlStatusPill(label: 'OP', tone: FlPillTone.warn),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 10,
                      runSpacing: 2,
                      children: [
                        Text('${p.world} · ${p.gameMode}', style: FlText.caption(context)),
                        Text(
                          'HP ${p.health.toStringAsFixed(0)}/${p.maxHealth.toStringAsFixed(0)}',
                          style: FlText.caption(context),
                        ),
                        if (p.balance != null)
                          Text(
                            p.balanceFormatted.isNotEmpty
                                ? p.balanceFormatted
                                : p.balance!.toStringAsFixed(2),
                            style: FlText.caption(
                              context,
                              emphasized: true,
                              color: scheme.primary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FlStatusPill(label: '${p.ping}ms', tone: pingTone),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildEconomySection(BuildContext context) {
    final ctrl = widget.controller;
    final scheme = Theme.of(context).colorScheme;

    if (ctrl.loadingEconomy && ctrl.economyTop == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 64),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (ctrl.economyError != null && ctrl.economyTop == null) {
      return _emptyCard(ctrl.economyError!, isError: true);
    }

    final top = ctrl.economyTop;
    if (top == null || !top.status.available) {
      return _emptyCard('服务端未检测到 Vault 经济插件\n（支持 EssentialsX / XConomy / CMI 等）');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FlDashboardCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          radius: FlCorner.listGroup,
          child: Row(
            children: [
              CookieBadge(
                active: true,
                icon: Icons.account_balance_wallet_outlined,
                size: 40,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Vault · ${top.status.provider}',
                      style: FlText.subheadline(context, emphasized: true),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '点击任意玩家可直接增减或设定余额',
                      style: FlText.caption(context),
                    ),
                  ],
                ),
              ),
              ElasticPress(
                onTap: _lookupOfflinePlayerDialog,
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: ShapeDecoration(
                    color: FlSurfaceLevel.block.colorOf(scheme),
                    shape: FlShape.full,
                  ),
                  child: Icon(Icons.person_search_rounded, size: 19, color: scheme.primary),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (top.entries.isEmpty)
          _emptyCard('暂无玩家经济记录')
        else
          FlGroupedCard(
            dividerIndent: 62,
            showShadow: true,
            children: top.entries.map((EconomyRankEntry entry) {
              final isTop3 = entry.rank <= 3;
              return FlPressSurface(
                borderRadius: 0,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                onTap: () => PlayerDetailSheet.show(
                  context,
                  controller: widget.controller,
                  player: PlayerInfo(
                    uuid: entry.uuid,
                    name: entry.name,
                    displayName: entry.name,
                    online: entry.online,
                    balance: entry.balance,
                    balanceFormatted: entry.formatted,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        color: isTop3
                            ? scheme.primaryContainer
                            : FlSurfaceLevel.block.colorOf(scheme),
                        shape: FlShape.all(11),
                      ),
                      child: Text(
                        '#${entry.rank}',
                        style: FlText.caption(
                          context,
                          emphasized: true,
                          color: isTop3 ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                entry.name,
                                style: FlText.subheadline(context, emphasized: true),
                              ),
                              if (entry.online) ...[
                                const SizedBox(width: 6),
                                Container(
                                  width: 6.5,
                                  height: 6.5,
                                  decoration: BoxDecoration(
                                    color: context.flStatus.ok,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            entry.online ? '在线' : '离线',
                            style: FlText.caption(context),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      entry.formatted.isNotEmpty
                          ? entry.formatted
                          : entry.balance.toStringAsFixed(2),
                      style: FlText.subheadline(
                        context,
                        emphasized: true,
                        color: scheme.onSurface,
                      ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildGroupsSection(BuildContext context) {
    final ctrl = widget.controller;
    final scheme = Theme.of(context).colorScheme;

    if (ctrl.loadingGroups && ctrl.luckPermsGroups.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 64),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (ctrl.groupsError != null && ctrl.luckPermsGroups.isEmpty) {
      return _emptyCard(ctrl.groupsError!, isError: true);
    }
    if (ctrl.luckPermsGroups.isEmpty) {
      return _emptyCard('暂无 LuckPerms 权限组数据');
    }

    return FlGroupedCard(
      dividerIndent: 68,
      showShadow: true,
      children: ctrl.luckPermsGroups.map((LpGroupInfo g) {
        return FlPressSurface(
          borderRadius: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          onTap: () => GroupDetailSheet.show(
            context,
            controller: widget.controller,
            group: g,
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: FlSurfaceLevel.block.colorOf(scheme),
                  shape: FlShape.all(14),
                ),
                child: Icon(Icons.shield_outlined, size: 20, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(g.name, style: FlText.subheadline(context, emphasized: true)),
                        const SizedBox(width: 8),
                        FlStatusPill(label: '权重 ${g.weight}', tone: FlPillTone.idle),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${g.permissionCount} 节点'
                      '${g.prefix.isNotEmpty ? ' · 前缀 ${g.prefix}' : ''}'
                      '${g.parents.isNotEmpty ? ' · 继承 ${g.parents.join(", ")}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FlText.caption(context),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildBannedSection(BuildContext context) {
    final banned = widget.controller.playersOverview?.banned ?? const <BannedPlayerInfo>[];
    final scheme = Theme.of(context).colorScheme;

    if (banned.isEmpty) {
      return _emptyCard('当前没有被封禁的玩家');
    }

    return FlGroupedCard(
      dividerIndent: 16,
      showShadow: true,
      children: banned.map((b) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Icon(Icons.block_rounded, size: 20, color: scheme.error),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            b.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FlText.subheadline(context, emphasized: true),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FlStatusPill(
                          label: b.isPermanent ? '永久' : '限时',
                          tone: FlPillTone.error,
                        ),
                        if (b.provider.isNotEmpty && b.provider != 'Vanilla') ...[
                          const SizedBox(width: 6),
                          FlStatusPill(
                            label: b.provider,
                            tone: FlPillTone.idle,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '原因: ${b.reason.isEmpty ? "无" : b.reason} · 来源: ${b.source}',
                      style: FlText.caption(context),
                    ),
                  ],
                ),
              ),
              if (widget.controller.canModeratePlayers)
                ElasticPress(
                  onTap: () => _unbanPlayer(b),
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: FlSurfaceLevel.block.colorOf(scheme),
                      shape: FlShape.full,
                    ),
                    child: Text(
                      '解封',
                      style: FlText.footnote(context, emphasized: true, color: scheme.primary),
                    ),
                  ),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildWhitelistSection(BuildContext context) {
    final ctrl = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final canMod = ctrl.canModeratePlayers;

    if (ctrl.activeProfile == null) {
      return _emptyCard('请先配置并连接服务器');
    }
    if (ctrl.loadingWhitelist && ctrl.whitelistOverview == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 64),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (ctrl.whitelistError != null && ctrl.whitelistOverview == null) {
      return _emptyCard(ctrl.whitelistError!, isError: true);
    }

    final wl = ctrl.whitelistOverview;
    if (wl == null) {
      return _emptyCard('正在同步白名单数据...');
    }

    final filtered = _whitelistQuery.isEmpty
        ? wl.players
        : wl.players.where((p) {
            return p.name.toLowerCase().contains(_whitelistQuery) ||
                p.uuid.toLowerCase().contains(_whitelistQuery);
          }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FlDashboardCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          radius: FlCorner.listGroup,
          child: Column(
            children: [
              Row(
                children: [
                  CookieBadge(
                    active: wl.enabled,
                    icon: Icons.verified_user_outlined,
                    size: 40,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '服务器白名单',
                              style: FlText.subheadline(context, emphasized: true),
                            ),
                            const SizedBox(width: 8),
                            FlStatusPill(
                              label: wl.enabled ? '已开启 · ${wl.count} 人' : '已关闭 · ${wl.count} 人',
                              tone: wl.enabled ? FlPillTone.ok : FlPillTone.idle,
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '开启后仅白名单内的玩家与 OP 可进入服务器',
                          style: FlText.caption(context),
                        ),
                      ],
                    ),
                  ),
                  FlSwitch(
                    value: wl.enabled,
                    onChanged: (canMod && !_whitelistBusy)
                        ? (v) => _updateWhitelistSettings(enabled: v)
                        : null,
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Divider(
                  height: 1,
                  thickness: 0.6,
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '严格强制模式 (enforce-whitelist)',
                          style: FlText.footnote(context, emphasized: true),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '开启白名单或移出玩家时立即踢出未在名单内的在线玩家',
                          style: FlText.caption(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  FlSwitch(
                    value: wl.enforced,
                    onChanged: (canMod && !_whitelistBusy)
                        ? (v) => _updateWhitelistSettings(enforced: v)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 44,
                decoration: ShapeDecoration(
                  color: FlSurfaceLevel.card.colorOf(scheme),
                  shape: FlShape.full,
                ),
                child: TextField(
                  controller: _whitelistSearchCtrl,
                  decoration: InputDecoration(
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    hintText: '搜索白名单玩家名 / UUID...',
                    hintStyle: FlText.subheadline(context, color: scheme.onSurfaceVariant),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                    suffixIcon: _whitelistQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _whitelistSearchCtrl.clear();
                              setState(() => _whitelistQuery = '');
                            },
                          )
                        : null,
                    contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                  onChanged: (v) => setState(() => _whitelistQuery = v.trim().toLowerCase()),
                ),
              ),
            ),
            if (canMod) ...[
              const SizedBox(width: 10),
              ElasticPress(
                onTap: _whitelistBusy ? null : _addWhitelistDialog,
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: ShapeDecoration(
                    color: scheme.primary,
                    shape: FlShape.full,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.person_add_alt_1_rounded, size: 18, color: scheme.onPrimary),
                      const SizedBox(width: 6),
                      Text(
                        '添加',
                        style: FlText.footnote(context, emphasized: true, color: scheme.onPrimary),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          _emptyCard(
            wl.players.isEmpty
                ? '白名单暂无玩家\n点击右上角“添加”录入玩家名称或 UUID'
                : '未找到匹配的白名单玩家',
          )
        else
          FlGroupedCard(
            dividerIndent: 64,
            showShadow: true,
            children: filtered.map((entry) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    FlNotchedBadge(
                      size: 38,
                      radius: 13,
                      backgroundColor: FlSurfaceLevel.block.colorOf(scheme),
                      statusDotColor: entry.online ? context.flStatus.ok : null,
                      child: Text(
                        entry.name.isNotEmpty ? entry.name[0].toUpperCase() : '?',
                        style: FlText.subheadline(context, emphasized: true, color: scheme.primary),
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
                                  entry.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: FlText.subheadline(context, emphasized: true),
                                ),
                              ),
                              if (entry.online) ...[
                                const SizedBox(width: 6),
                                const FlStatusPill(label: '在线', tone: FlPillTone.ok),
                              ],
                              if (entry.op) ...[
                                const SizedBox(width: 6),
                                const FlStatusPill(label: 'OP', tone: FlPillTone.warn),
                              ],
                            ],
                          ),
                          if (entry.uuid.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              entry.uuid,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: FlText.caption(context).copyWith(fontFamily: 'monospace'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (canMod) ...[
                      const SizedBox(width: 8),
                      ElasticPress(
                        onTap: _whitelistBusy ? null : () => _removeWhitelistPlayer(entry),
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: ShapeDecoration(
                            color: FlSurfaceLevel.block.colorOf(scheme),
                            shape: FlShape.full,
                          ),
                          child: Text(
                            '移出',
                            style: FlText.footnote(context, emphasized: true, color: scheme.error),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _emptyCard(String text, {bool isError = false}) {
    final scheme = Theme.of(context).colorScheme;
    return FlDashboardCard(
      radius: FlCorner.listGroup,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
        child: Center(
          child: Column(
            children: [
              Icon(
                isError ? Icons.error_outline_rounded : Icons.inbox_outlined,
                size: 38,
                color: isError ? scheme.error : scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                text,
                textAlign: TextAlign.center,
                style: FlText.footnote(
                  context,
                  color: isError ? scheme.error : scheme.onSurfaceVariant,
                ).copyWith(height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
