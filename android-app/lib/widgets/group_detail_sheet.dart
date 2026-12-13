import 'package:flutter/material.dart';

import '../models/luckperms_models.dart';
import '../services/bridge_controller.dart';
import '../theme/flclash_theme.dart';
import 'fl_card.dart';
import 'fl_toast.dart';
import 'fl_controls.dart';

class GroupDetailSheet extends StatefulWidget {
  final BridgeController controller;
  final LpGroupInfo initialGroup;

  const GroupDetailSheet({
    super.key,
    required this.controller,
    required this.initialGroup,
  });

  static Future<void> show(
    BuildContext context, {
    required BridgeController controller,
    required LpGroupInfo group,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => GroupDetailSheet(
        controller: controller,
        initialGroup: group,
      ),
    );
  }

  @override
  State<GroupDetailSheet> createState() => _GroupDetailSheetState();
}

class _GroupDetailSheetState extends State<GroupDetailSheet> {
  late LpGroupInfo _group;
  bool _busy = false;
  String _permQuery = '';
  final TextEditingController _permSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _group = widget.initialGroup;
  }

  @override
  void dispose() {
    _permSearchCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      FlToast.error(context, msg);
    } else {
      FlToast.success(context, msg);
    }
  }

  Future<void> _modify({
    required String action,
    String node = '',
    bool value = true,
    int priority = 100,
    int durationSeconds = 0,
    String successText = '权限组已更新',
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.controller.apiClient!.modifyLuckPermsGroup(
        group: _group.name,
        action: action,
        node: node,
        value: value,
        priority: priority,
        durationSeconds: durationSeconds,
      );
      if (mounted) setState(() => _group = updated);
      _snack(successText);
      await widget.controller.refreshLuckPermsGroups(silent: true);
    } catch (e) {
      _snack(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editMeta(String title, String action, String initial, {bool numeric = false}) async {
    final ctrl = TextEditingController(text: initial);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: numeric ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(
            hintText: numeric ? '输入整数权重' : '支持颜色代码，留空可清除',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok != true) return;
    final txt = ctrl.text;
    await _modify(
      action: action,
      node: txt,
      priority: numeric ? (int.tryParse(txt.trim()) ?? _group.weight) : 100,
    );
  }

  Future<void> _addPermDialog() async {
    final permCtrl = TextEditingController();
    bool allow = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) => AlertDialog(
          title: Text('为组 ${_group.name} 添加权限'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: permCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '权限节点',
                  hintText: '如 essentials.home',
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      allow ? '授予 (true)' : '拒绝 (false)',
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
    await _modify(
      action: 'add_perm',
      node: permCtrl.text.trim(),
      value: allow,
      successText: '已添加权限节点',
    );
  }

  Future<void> _togglePerm(LpPermissionNode perm, bool nextValue) async {
    await _modify(
      action: 'set_perm',
      node: perm.key,
      value: nextValue,
      successText: '${perm.key} 已设为 ${nextValue ? "true" : "false"}',
    );
  }

  Future<void> _addParentDialog() async {
    final candidates = widget.controller.luckPermsGroups
        .where((g) => g.name != _group.name && !_group.parents.contains(g.name))
        .toList();
    if (candidates.isEmpty) {
      _snack('没有可添加的其他父权限组');
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择继承父权限组'),
        children: candidates
            .map((g) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, g.name),
                  child: Text('${g.name} (权重 ${g.weight})'),
                ))
            .toList(),
      ),
    );
    if (picked == null) return;
    await _modify(action: 'add_parent', node: picked, successText: '已继承父组 $picked');
  }

  Future<void> _confirmDeleteGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除权限组 ${_group.name}？'),
        content: const Text('此操作不可恢复，将从 LuckPerms 中永久删除该权限组。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await widget.controller.apiClient!.deleteLuckPermsGroup(_group.name);
      await widget.controller.refreshLuckPermsGroups(silent: true);
      if (mounted) {
        Navigator.pop(context);
        _snack('已删除权限组 ${_group.name}');
      }
    } catch (e) {
      _snack(e.toString(), isError: true);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canMod = widget.controller.canModifyLuckPerms;

    return DraggableScrollableSheet(
      initialChildSize: 0.8,
      minChildSize: 0.48,
      maxChildSize: 0.95,
      expand: false,
      builder: (ctx, scrollCtrl) {
        return ListView(
          controller: scrollCtrl,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _group.name,
                        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '权重 ${_group.weight} · ${_group.permissions.length} 个权限节点',
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                if (_busy)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (canMod && _group.name != 'default')
                  IconButton(
                    tooltip: '删除权限组',
                    onPressed: _confirmDeleteGroup,
                    icon: Icon(Icons.delete_outline, color: scheme.error),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            FlCard(
              title: '基础元数据',
              icon: Icons.badge_outlined,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.sort, size: 17),
                    label: Text('权重: ${_group.weight}'),
                    onPressed: canMod
                        ? () => _editMeta('修改权重', 'set_weight', _group.weight.toString(), numeric: true)
                        : null,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.short_text, size: 17),
                    label: Text('前缀: ${_group.prefix.isEmpty ? "无" : _group.prefix}'),
                    onPressed: canMod
                        ? () => _editMeta('修改前缀', 'set_prefix', _group.prefix)
                        : null,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.text_fields, size: 17),
                    label: Text('后缀: ${_group.suffix.isEmpty ? "无" : _group.suffix}'),
                    onPressed: canMod
                        ? () => _editMeta('修改后缀', 'set_suffix', _group.suffix)
                        : null,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FlCard(
              title: '继承的父权限组',
              icon: Icons.account_tree_outlined,
              trailing: canMod
                  ? TextButton.icon(
                      onPressed: _addParentDialog,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('继承'),
                    )
                  : null,
              child: _group.parents.isEmpty
                  ? Text('无继承父组', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13))
                  : Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: _group.parents
                          .map((p) => InputChip(
                                label: Text(p),
                                onDeleted: canMod
                                    ? () => _modify(
                                          action: 'remove_parent',
                                          node: p,
                                          successText: '已取消继承 $p',
                                        )
                                    : null,
                              ))
                          .toList(),
                    ),
            ),
            const SizedBox(height: 12),
            FlCard(
              title: '权限节点 (${_group.permissions.length})',
              icon: Icons.key_outlined,
              trailing: canMod
                  ? FilledButton.tonalIcon(
                      onPressed: _addPermDialog,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('添加'),
                    )
                  : null,
              child: _group.permissions.isEmpty
                  ? Text('暂无直接权限节点', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13))
                  : Builder(
                      builder: (context) {
                        final filtered = _permQuery.isEmpty
                            ? _group.permissions
                            : _group.permissions
                                .where((p) => p.key.toLowerCase().contains(_permQuery))
                                .toList();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_group.permissions.length >= 6) ...[
                              TextField(
                                controller: _permSearchCtrl,
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: '筛选权限节点...',
                                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                                  suffixIcon: _permQuery.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(Icons.close_rounded, size: 16),
                                          onPressed: () {
                                            _permSearchCtrl.clear();
                                            setState(() => _permQuery = '');
                                          },
                                        )
                                      : null,
                                ),
                                onChanged: (v) => setState(() => _permQuery = v.trim().toLowerCase()),
                              ),
                              const SizedBox(height: 10),
                            ],
                            if (filtered.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Text(
                                  '没有匹配的权限节点',
                                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                                ),
                              )
                            else
                              for (int i = 0; i < filtered.length; i++) ...[
                                if (i > 0)
                                  Divider(
                                    height: 1,
                                    thickness: 0.5,
                                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                                  ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 9),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              filtered[i].key,
                                              style: const TextStyle(
                                                fontSize: 13,
                                                fontFamily: 'monospace',
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${filtered[i].value ? "允许 (true)" : "拒绝 (false)"}'
                                              '${filtered[i].temporary ? " · 限时" : ""}',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                                color: filtered[i].value
                                                    ? context.flStatus.ok
                                                    : scheme.error,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (canMod) ...[
                                        FlSwitch(
                                          value: filtered[i].value,
                                          onChanged: _busy
                                              ? null
                                              : (next) => _togglePerm(filtered[i], next),
                                        ),
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: '移除权限节点',
                                          visualDensity: VisualDensity.compact,
                                          icon: Icon(
                                            Icons.delete_outline_rounded,
                                            size: 19,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : () => _modify(
                                                    action: 'remove_perm',
                                                    node: filtered[i].key,
                                                    successText: '已移除 ${filtered[i].key}',
                                                  ),
                                        ),
                                      ] else
                                        FlStatusPill(
                                          label: filtered[i].value ? 'true' : 'false',
                                          tone: filtered[i].value ? FlPillTone.ok : FlPillTone.error,
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                          ],
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
