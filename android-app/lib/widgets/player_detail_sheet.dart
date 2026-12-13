import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/luckperms_models.dart';
import '../models/player_models.dart';
import '../services/bridge_controller.dart';
import '../theme/flclash_theme.dart';
import 'fl_card.dart';
import 'fl_toast.dart';
import 'fl_controls.dart';

class PlayerDetailSheet extends StatefulWidget {
  final BridgeController controller;
  final PlayerInfo initialPlayer;

  const PlayerDetailSheet({
    super.key,
    required this.controller,
    required this.initialPlayer,
  });

  static Future<void> show(
    BuildContext context, {
    required BridgeController controller,
    required PlayerInfo player,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PlayerDetailSheet(
        controller: controller,
        initialPlayer: player,
      ),
    );
  }

  @override
  State<PlayerDetailSheet> createState() => _PlayerDetailSheetState();
}

class _PlayerDetailSheetState extends State<PlayerDetailSheet> {
  late PlayerInfo _player;
  LpUserDetails? _lpUser;
  bool _loadingLp = false;
  String? _lpError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _player = widget.initialPlayer;
    _loadDetails();
  }

  Future<void> _loadDetails() async {
    final api = widget.controller.apiClient;
    if (api == null) return;

    // Refresh latest player info
    try {
      final latest = await api.lookupPlayer(_player.uuid.isNotEmpty ? _player.uuid : _player.name);
      if (mounted) {
        setState(() => _player = latest);
      }
    } catch (_) {}

    // Load LuckPerms user details if available
    if (widget.controller.overview?.integrations.luckPermsAvailable ?? true) {
      if (mounted) {
        setState(() {
          _loadingLp = true;
          _lpError = null;
        });
      }
      try {
        final lp = await api.fetchLuckPermsUser(
          _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        );
        if (widget.controller.luckPermsGroups.isEmpty) {
          await widget.controller.refreshLuckPermsGroups(silent: true);
        }
        if (mounted) {
          setState(() {
            _lpUser = lp;
            _loadingLp = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _lpError = e.toString();
            _loadingLp = false;
          });
        }
      }
    }
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      FlToast.error(context, msg);
    } else {
      FlToast.success(context, msg);
    }
  }

  Future<void> _runBusy(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } catch (e) {
      _snack(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openEconomyDialog(String operation, String title) async {
    final amountCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$title - ${_player.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前余额: ${_player.balanceFormatted.isNotEmpty ? _player.balanceFormatted : (_player.balance?.toStringAsFixed(2) ?? '未知')}',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: amountCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '金额',
                hintText: '输入正数金额，例如 1000',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: ['100', '500', '1000', '10000'].map((preset) {
                return ActionChip(
                  label: Text(preset),
                  onPressed: () => amountCtrl.text = preset,
                );
              }).toList(),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认')),
        ],
      ),
    );

    if (confirmed != true) return;
    final amount = double.tryParse(amountCtrl.text.trim());
    if (amount == null || amount < 0) {
      _snack('请输入有效的非负数字', isError: true);
      return;
    }

    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final res = await api.modifyEconomy(
        player: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        operation: operation,
        amount: amount,
      );
      _snack('已更新余额为 ${res['formatted'] ?? res['newBalance']}');
      await _loadDetails();
      await widget.controller.refreshPlayers(silent: true);
      await widget.controller.refreshEconomy(silent: true);
    });
  }

  Future<void> _changePrimaryGroup() async {
    final groups = widget.controller.luckPermsGroups;
    if (groups.isEmpty) {
      _snack('未获取到权限组列表', isError: true);
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('切换主权限组'),
        children: groups.map((g) {
          final current = _lpUser?.primaryGroup == g.name;
          return SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, g.name),
            child: Row(
              children: [
                Icon(
                  current ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 18,
                  color: current ? Theme.of(ctx).colorScheme.primary : null,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text('${g.name}  (权重 ${g.weight})')),
                if (g.prefix.isNotEmpty)
                  Text(
                    g.prefix,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
              ],
            ),
          );
        }).toList(),
      ),
    );
    if (selected == null) return;

    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final updated = await api.modifyLuckPermsUser(
        player: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        action: 'set_primary_group',
        target: selected,
      );
      if (mounted) setState(() => _lpUser = updated);
      _snack('主权限组已切换为 $selected');
      await widget.controller.refreshPlayers(silent: true);
    });
  }

  Future<void> _addUserGroupDialog() async {
    final groups = widget.controller.luckPermsGroups;
    String selectedGroup = groups.isNotEmpty ? groups.first.name : 'vip';
    final customGroupCtrl = TextEditingController(text: selectedGroup);
    final hoursCtrl = TextEditingController(text: '0');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) => AlertDialog(
          title: const Text('添加继承权限组'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (groups.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue: groups.any((g) => g.name == selectedGroup)
                      ? selectedGroup
                      : groups.first.name,
                  decoration: const InputDecoration(labelText: '选择权限组'),
                  items: groups
                      .map((g) => DropdownMenuItem(
                            value: g.name,
                            child: Text('${g.name} (权重 ${g.weight})'),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setInner(() {
                        selectedGroup = v;
                        customGroupCtrl.text = v;
                      });
                    }
                  },
                )
              else
                TextField(
                  controller: customGroupCtrl,
                  decoration: const InputDecoration(labelText: '权限组名称'),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: hoursCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '有效时长（小时，0 表示永久）',
                  hintText: '0 = 永久，例如 24 / 168 / 720',
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  ActionChip(label: const Text('永久'), onPressed: () => hoursCtrl.text = '0'),
                  ActionChip(label: const Text('1天'), onPressed: () => hoursCtrl.text = '24'),
                  ActionChip(label: const Text('7天'), onPressed: () => hoursCtrl.text = '168'),
                  ActionChip(label: const Text('30天'), onPressed: () => hoursCtrl.text = '720'),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final targetGroup = customGroupCtrl.text.trim();
    final hours = int.tryParse(hoursCtrl.text.trim()) ?? 0;

    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final updated = await api.modifyLuckPermsUser(
        player: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        action: 'add_group',
        target: targetGroup,
        durationSeconds: hours > 0 ? hours * 3600 : 0,
      );
      if (mounted) setState(() => _lpUser = updated);
      _snack('已为 ${_player.name} 添加权限组 $targetGroup');
      await widget.controller.refreshPlayers(silent: true);
    });
  }

  Future<void> _addUserPermDialog() async {
    final permCtrl = TextEditingController();
    bool allow = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) => AlertDialog(
          title: const Text('添加个人权限节点'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: permCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '权限节点',
                  hintText: '例如 essentials.fly',
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      allow ? '授予权限 (true)' : '拒绝权限 (false)',
                      style: FlText.subheadline(ctx, emphasized: true),
                    ),
                  ),
                  FlSwitch(
                    value: allow,
                    onChanged: (v) => setInner(() => allow = v),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('添加')),
          ],
        ),
      ),
    );
    if (ok != true || permCtrl.text.trim().isEmpty) return;

    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final updated = await api.modifyLuckPermsUser(
        player: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        action: 'add_perm',
        target: permCtrl.text.trim(),
        value: allow,
      );
      if (mounted) setState(() => _lpUser = updated);
      _snack('权限节点已保存');
    });
  }

  Future<void> _editMetaDialog(bool isPrefix) async {
    final ctrl = TextEditingController(
      text: isPrefix ? (_lpUser?.prefix ?? '') : (_lpUser?.suffix ?? ''),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isPrefix ? '修改玩家前缀' : '修改玩家后缀'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: isPrefix ? '前缀（留空则清除）' : '后缀（留空则清除）',
            hintText: '支持颜色代码，如 &6[VIP] ',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok != true) return;
    final text = ctrl.text;

    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final updated = await api.modifyLuckPermsUser(
        player: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        action: text.isEmpty
            ? (isPrefix ? 'clear_prefix' : 'clear_suffix')
            : (isPrefix ? 'set_prefix' : 'set_suffix'),
        target: text,
        priority: 120,
      );
      if (mounted) setState(() => _lpUser = updated);
      _snack(isPrefix ? '前缀已更新' : '后缀已更新');
      await widget.controller.refreshPlayers(silent: true);
    });
  }

  Future<void> _execPlayerAction({
    required String action,
    String reason = '',
    String value = '',
    int durationMinutes = 0,
  }) async {
    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final msg = await api.playerAction(
        target: _player.uuid.isNotEmpty ? _player.uuid : _player.name,
        action: action,
        reason: reason,
        value: value,
        durationMinutes: durationMinutes,
      );
      _snack(msg);
      await widget.controller.refreshPlayers(silent: true);
      if (action == 'kick' || action == 'ban') {
        if (mounted) Navigator.pop(context);
      } else {
        await _loadDetails();
      }
    });
  }

  Future<void> _promptInputAndAct({
    required String title,
    required String hint,
    required String action,
    bool isReasonField = false,
  }) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确定')),
        ],
      ),
    );
    if (ok != true) return;
    await _execPlayerAction(
      action: action,
      reason: isReasonField ? ctrl.text.trim() : '',
      value: isReasonField ? '' : ctrl.text.trim(),
    );
  }

  Future<void> _promptBanDialog() async {
    final reasonCtrl = TextEditingController(text: '违反服务器规则');
    final minCtrl = TextEditingController(text: '0');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('封禁玩家 - ${_player.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(labelText: '封禁原因'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: minCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '时长（分钟，0 为永久封禁）',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                ActionChip(label: const Text('永久'), onPressed: () => minCtrl.text = '0'),
                ActionChip(label: const Text('1小时'), onPressed: () => minCtrl.text = '60'),
                ActionChip(label: const Text('1天'), onPressed: () => minCtrl.text = '1440'),
                ActionChip(label: const Text('7天'), onPressed: () => minCtrl.text = '10080'),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认封禁'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _execPlayerAction(
      action: 'ban',
      reason: reasonCtrl.text.trim(),
      durationMinutes: int.tryParse(minCtrl.text.trim()) ?? 0,
    );
  }

  Future<void> _promptUnbanDialog() async {
    final reasonCtrl = TextEditingController(text: '管理员解封');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解封玩家 - ${_player.name}'),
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
    await _execPlayerAction(action: 'unban', reason: reason);
  }

  bool get _isPlayerWhitelisted {
    final wl = widget.controller.whitelistOverview;
    if (wl == null) return false;
    return wl.players.any(
      (e) =>
          (e.uuid.isNotEmpty && e.uuid.toLowerCase() == _player.uuid.toLowerCase()) ||
          e.name.toLowerCase() == _player.name.toLowerCase(),
    );
  }

  Future<void> _togglePlayerWhitelist() async {
    final wasIn = _isPlayerWhitelisted;
    await _runBusy(() async {
      final api = widget.controller.apiClient!;
      final target = _player.uuid.isNotEmpty ? _player.uuid : _player.name;
      final updated = wasIn
          ? await api.removeWhitelistPlayer(target)
          : await api.addWhitelistPlayer(target);
      widget.controller.applyWhitelistOverview(updated);
      _snack(wasIn ? '已将 ${_player.name} 移出白名单' : '已将 ${_player.name} 加入白名单');
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final vaultOk = widget.controller.overview?.integrations.vaultAvailable ?? false;
    final canModEco = widget.controller.canModifyEconomy;
    final canModLp = widget.controller.canModifyLuckPerms;
    final canModPlayers = widget.controller.canModeratePlayers;
    final canOp = widget.controller.canManageOp;

    return DraggableScrollableSheet(
      initialChildSize: 0.84,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (ctx, scrollCtrl) {
        return ListView(
          controller: scrollCtrl,
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            // Header
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: scheme.primaryContainer,
                    shape: FlShape.all(16),
                  ),
                  child: Text(
                    _player.name.isNotEmpty ? _player.name[0].toUpperCase() : '?',
                    style: FlText.title2(context, color: scheme.onPrimaryContainer),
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
                              _player.name,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          FlStatusPill(
                            label: _player.online ? '在线' : '离线',
                            tone: _player.online ? FlPillTone.ok : FlPillTone.idle,
                            pulsingDot: _player.online,
                          ),
                          if (_player.op) ...[
                            const SizedBox(width: 6),
                            const FlStatusPill(
                              label: 'OP',
                              tone: FlPillTone.warn,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      InkWell(
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: _player.uuid));
                          _snack('已复制 UUID');
                        },
                        child: Text(
                          _player.uuid,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_busy)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),

            if (_player.online) ...[
              const SizedBox(height: 14),
              FlCard(
                padding: const EdgeInsets.all(14),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  children: [
                    _miniMetric(Icons.favorite_outline_rounded, '${_player.health.toStringAsFixed(1)}/${_player.maxHealth.toStringAsFixed(0)}', scheme.onSurfaceVariant),
                    _miniMetric(Icons.restaurant_outlined, '${_player.foodLevel}/20', scheme.onSurfaceVariant),
                    _miniMetric(Icons.network_ping_rounded, '${_player.ping} ms', context.flStatus.ok),
                    _miniMetric(Icons.public_rounded, '${_player.world} (${_player.x.toInt()}, ${_player.y.toInt()}, ${_player.z.toInt()})', scheme.onSurfaceVariant),
                    if (_player.ip.isNotEmpty)
                      _miniMetric(Icons.lan_outlined, _player.ip, scheme.onSurfaceVariant),
                  ],
                ),
              ),
            ],

            // Economy section (Vault only)
            const SizedBox(height: 12),
            FlCard(
              title: '经济账户 (Vault)',
              icon: Icons.account_balance_wallet_outlined,
              trailing: FlStatusPill(
                label: vaultOk
                    ? (widget.controller.overview?.integrations.economyProvider ?? 'Vault')
                    : '未接入',
                tone: vaultOk ? FlPillTone.ok : FlPillTone.idle,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _player.balance != null
                        ? (_player.balanceFormatted.isNotEmpty
                            ? _player.balanceFormatted
                            : _player.balance!.toStringAsFixed(2))
                        : '服务端未启用 Vault 经济插件',
                    style: FlText.title1(context),
                  ),
                  if (vaultOk && canModEco) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: () => _openEconomyDialog('add', '增加余额'),
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('增加'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: () => _openEconomyDialog('remove', '扣除余额'),
                            icon: const Icon(Icons.remove, size: 18),
                            label: const Text('扣除'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _openEconomyDialog('set', '设定余额'),
                            icon: const Icon(Icons.edit, size: 16),
                            label: const Text('设定'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            // LuckPerms section
            const SizedBox(height: 12),
            FlCard(
              title: 'LuckPerms 权限组',
              icon: Icons.verified_user_outlined,
              trailing: _lpUser != null
                  ? FlStatusPill(label: _lpUser!.primaryGroup, color: scheme.primary)
                  : null,
              child: _loadingLp
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : _lpError != null
                      ? Text(
                          _lpError!,
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                        )
                      : _lpUser == null
                          ? Text(
                              '未检测到 LuckPerms 数据',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (canModLp) ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          onPressed: _changePrimaryGroup,
                                          icon: const Icon(Icons.swap_horiz, size: 18),
                                          label: Text('主组: ${_lpUser!.primaryGroup}'),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton.icon(
                                        onPressed: _addUserGroupDialog,
                                        icon: const Icon(Icons.group_add_outlined, size: 18),
                                        label: const Text('加组'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: _lpUser!.groups.map((g) {
                                    final expLabel = g.temporary ? ' (限时)' : '';
                                    return InputChip(
                                      label: Text('${g.group}$expLabel'),
                                      onDeleted: (!canModLp || g.group == 'default')
                                          ? null
                                          : () async {
                                              await _runBusy(() async {
                                                final updated = await widget.controller.apiClient!
                                                    .modifyLuckPermsUser(
                                                  player: _player.uuid.isNotEmpty
                                                      ? _player.uuid
                                                      : _player.name,
                                                  action: 'remove_group',
                                                  target: g.group,
                                                );
                                                if (mounted) setState(() => _lpUser = updated);
                                                _snack('已移除权限组 ${g.group}');
                                                await widget.controller.refreshPlayers(silent: true);
                                              });
                                            },
                                    );
                                  }).toList(),
                                ),
                                const SizedBox(height: 10),
                                if (canModLp) ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton(
                                          onPressed: () => _editMetaDialog(true),
                                          child: Text(
                                            '前缀: ${_lpUser!.prefix.isEmpty ? "无" : _lpUser!.prefix}',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: OutlinedButton(
                                          onPressed: () => _editMetaDialog(false),
                                          child: Text(
                                            '后缀: ${_lpUser!.suffix.isEmpty ? "无" : _lpUser!.suffix}',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                ],
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      '独立权限节点 (${_lpUser!.permissions.length})',
                                      style: theme.textTheme.labelMedium,
                                    ),
                                    if (canModLp)
                                      TextButton.icon(
                                        onPressed: _addUserPermDialog,
                                        icon: const Icon(Icons.add, size: 16),
                                        label: const Text('添加节点'),
                                      ),
                                  ],
                                ),
                                if (_lpUser!.permissions.isNotEmpty)
                                  Column(
                                    children: _lpUser!.permissions.take(40).map((p) {
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 6),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    p.key,
                                                    style: const TextStyle(
                                                      fontSize: 12.5,
                                                      fontFamily: 'monospace',
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                  Text(
                                                    p.value ? '允许 (true)' : '拒绝 (false)',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      fontWeight: FontWeight.w600,
                                                      color: p.value
                                                          ? context.flStatus.ok
                                                          : scheme.error,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            if (canModLp) ...[
                                              FlSwitch(
                                                value: p.value,
                                                onChanged: _busy
                                                    ? null
                                                    : (next) async {
                                                  await _runBusy(() async {
                                                    final updated = await widget.controller.apiClient!
                                                        .modifyLuckPermsUser(
                                                      player: _player.uuid.isNotEmpty
                                                          ? _player.uuid
                                                          : _player.name,
                                                      action: 'set_perm',
                                                      target: p.key,
                                                      value: next,
                                                    );
                                                    if (mounted) setState(() => _lpUser = updated);
                                                    _snack('${p.key} 已设为 ${next ? "true" : "false"}');
                                                  });
                                                },
                                              ),
                                              IconButton(
                                                tooltip: '移除权限节点',
                                                visualDensity: VisualDensity.compact,
                                                icon: Icon(
                                                  Icons.delete_outline_rounded,
                                                  size: 18,
                                                  color: scheme.onSurfaceVariant,
                                                ),
                                                onPressed: _busy
                                                    ? null
                                                    : () async {
                                                        await _runBusy(() async {
                                                          final updated = await widget.controller
                                                              .apiClient!
                                                              .modifyLuckPermsUser(
                                                            player: _player.uuid.isNotEmpty
                                                                ? _player.uuid
                                                                : _player.name,
                                                            action: 'remove_perm',
                                                            target: p.key,
                                                          );
                                                          if (mounted) {
                                                            setState(() => _lpUser = updated);
                                                          }
                                                          _snack('已移除权限 ${p.key}');
                                                        });
                                                      },
                                              ),
                                            ] else
                                              FlStatusPill(
                                                label: p.value ? 'true' : 'false',
                                                tone: p.value ? FlPillTone.ok : FlPillTone.error,
                                              ),
                                          ],
                                        ),
                                      );
                                    }).toList(),
                                  ),
                              ],
                            ),
            ),

            // Player Actions
            if (canModPlayers) ...[
              const SizedBox(height: 12),
              FlCard(
                title: '玩家控制',
                icon: Icons.tune_rounded,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_player.online) ...[
                      Text('游戏模式', style: FlText.caption(context, emphasized: true)),
                      const SizedBox(height: 8),
                      FlSegmentedControl<String>(
                        height: 38,
                        items: const [
                          ('SURVIVAL', '生存'),
                          ('CREATIVE', '创造'),
                          ('ADVENTURE', '冒险'),
                          ('SPECTATOR', '旁观'),
                        ],
                        selected: _player.gameMode,
                        onChanged: (gm) => _execPlayerAction(action: 'gamemode', value: gm),
                      ),
                      const SizedBox(height: 14),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (_player.online)
                          ActionChip(
                            avatar: const Icon(Icons.healing, size: 17),
                            label: const Text('回血饱食'),
                            onPressed: () => _execPlayerAction(action: 'heal'),
                          ),
                        if (_player.online)
                          ActionChip(
                            avatar: const Icon(Icons.chat_bubble_outline, size: 17),
                            label: const Text('发送私信'),
                            onPressed: () => _promptInputAndAct(
                              title: '发送私信给 ${_player.name}',
                              hint: '输入消息内容',
                              action: 'msg',
                            ),
                          ),
                        if (_player.online)
                          ActionChip(
                            avatar: const Icon(Icons.my_location, size: 17),
                            label: const Text('传送'),
                            onPressed: () => _promptInputAndAct(
                              title: '传送 ${_player.name}',
                              hint: '输入目标玩家名，或 world,x,y,z',
                              action: 'tp',
                            ),
                          ),
                        if (canOp)
                          ActionChip(
                            avatar: Icon(_player.op ? Icons.shield_outlined : Icons.admin_panel_settings_outlined, size: 17),
                            label: Text(_player.op ? '取消 OP' : '授予 OP'),
                            onPressed: () => _execPlayerAction(action: _player.op ? 'deop' : 'op'),
                          ),
                        if (_player.online)
                          ActionChip(
                            avatar: Icon(Icons.logout, size: 17, color: scheme.error),
                            label: Text('踢出', style: TextStyle(color: scheme.error)),
                            onPressed: () => _promptInputAndAct(
                              title: '踢出 ${_player.name}',
                              hint: '输入踢出原因（可选）',
                              action: 'kick',
                              isReasonField: true,
                            ),
                          ),
                        ActionChip(
                          avatar: Icon(
                            _isPlayerWhitelisted
                                ? Icons.verified_user_rounded
                                : Icons.person_add_alt_1_outlined,
                            size: 17,
                          ),
                          label: Text(_isPlayerWhitelisted ? '移出白名单' : '加入白名单'),
                          onPressed: _togglePlayerWhitelist,
                        ),
                        if (_player.banned)
                          ActionChip(
                            avatar: Icon(Icons.lock_open_rounded, size: 17, color: context.flStatus.ok),
                            label: Text('解封', style: TextStyle(color: context.flStatus.ok)),
                            onPressed: _promptUnbanDialog,
                          ),
                        ActionChip(
                          avatar: Icon(Icons.block, size: 17, color: scheme.error),
                          label: Text('封禁', style: TextStyle(color: scheme.error)),
                          onPressed: _promptBanDialog,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _miniMetric(IconData icon, String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Text(
          text,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
