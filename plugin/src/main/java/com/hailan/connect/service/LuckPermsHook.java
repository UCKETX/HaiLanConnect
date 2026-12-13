package com.hailan.connect.service;

import net.luckperms.api.LuckPerms;
import net.luckperms.api.cacheddata.CachedMetaData;
import net.luckperms.api.model.group.Group;
import net.luckperms.api.model.group.GroupManager;
import net.luckperms.api.model.user.User;
import net.luckperms.api.model.user.UserManager;
import net.luckperms.api.node.Node;
import net.luckperms.api.node.types.InheritanceNode;
import net.luckperms.api.node.types.PermissionNode;
import net.luckperms.api.node.types.PrefixNode;
import net.luckperms.api.node.types.SuffixNode;
import net.luckperms.api.node.types.WeightNode;
import org.bukkit.Bukkit;
import org.bukkit.plugin.RegisteredServiceProvider;
import org.bukkit.plugin.java.JavaPlugin;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;

final class LuckPermsHook {

    private final JavaPlugin plugin;
    private final LuckPerms luckPerms;

    LuckPermsHook(JavaPlugin plugin) {
        this.plugin = plugin;
        RegisteredServiceProvider<LuckPerms> rsp = Bukkit.getServicesManager().getRegistration(LuckPerms.class);
        this.luckPerms = rsp != null ? rsp.getProvider() : null;
    }

    LuckPermsHook(JavaPlugin plugin, LuckPerms luckPerms) {
        this.plugin = plugin;
        this.luckPerms = luckPerms;
    }

    boolean isHooked() {
        return luckPerms != null;
    }

    LuckPermsService.PlayerMeta getPlayerMetaQuietly(UUID uuid) {
        try {
            User user = luckPerms.getUserManager().getUser(uuid);
            if (user == null) {
                return LuckPermsService.PlayerMeta.EMPTY;
            }
            CachedMetaData meta = user.getCachedData().getMetaData();
            return new LuckPermsService.PlayerMeta(
                    safe(user.getPrimaryGroup()),
                    safe(meta.getPrefix()),
                    safe(meta.getSuffix())
            );
        } catch (Throwable t) {
            return LuckPermsService.PlayerMeta.EMPTY;
        }
    }

    List<Map<String, Object>> listGroups() {
        GroupManager gm = luckPerms.getGroupManager();
        gm.loadAllGroups().join();
        List<Group> groups = new ArrayList<>(gm.getLoadedGroups());
        groups.sort(Comparator.comparingInt((Group g) -> g.getWeight().orElse(0)).reversed()
                .thenComparing(Group::getName));

        List<Map<String, Object>> result = new ArrayList<>(groups.size());
        for (Group group : groups) {
            result.add(serializeGroup(group));
        }
        return result;
    }

    Map<String, Object> createGroup(String rawName, int weight, boolean auditLog) {
        String name = normalizeGroupName(rawName);
        GroupManager gm = luckPerms.getGroupManager();
        if (gm.getGroup(name) != null) {
            throw new IllegalArgumentException("权限组已存在: " + name);
        }
        Group group = gm.createAndLoadGroup(name).join();
        if (weight != 0) {
            group.data().clear(n -> n instanceof WeightNode);
            group.data().add(WeightNode.builder(weight).build());
            gm.saveGroup(group).join();
        }
        luckPerms.getMessagingService().ifPresent(ms -> ms.pushUpdate());
        if (auditLog) {
            plugin.getLogger().info("[App LuckPerms] 创建权限组: " + name + " (weight=" + weight + ")");
        }
        return serializeGroup(group);
    }

    void deleteGroup(String rawName, boolean auditLog) {
        String name = normalizeGroupName(rawName);
        if ("default".equalsIgnoreCase(name)) {
            throw new IllegalArgumentException("禁止删除 default 默认权限组");
        }
        GroupManager gm = luckPerms.getGroupManager();
        Group group = gm.loadGroup(name).join().orElse(null);
        if (group == null) {
            throw new IllegalArgumentException("权限组不存在: " + name);
        }
        gm.deleteGroup(group).join();
        luckPerms.getMessagingService().ifPresent(ms -> ms.pushUpdate());
        if (auditLog) {
            plugin.getLogger().info("[App LuckPerms] 删除权限组: " + name);
        }
    }

    Map<String, Object> modifyGroup(
            String rawGroupName,
            String rawAction,
            String nodeText,
            boolean value,
            int priority,
            long durationSeconds,
            boolean auditLog
    ) {
        String groupName = normalizeGroupName(rawGroupName);
        if (rawAction == null || rawAction.isBlank()) {
            throw new IllegalArgumentException("action 不能为空");
        }
        String action = rawAction.trim().toLowerCase(Locale.ROOT);

        GroupManager gm = luckPerms.getGroupManager();
        Group group = gm.loadGroup(groupName).join().orElse(null);
        if (group == null) {
            throw new IllegalArgumentException("权限组不存在: " + groupName);
        }

        switch (action) {
            case "add_perm", "set_perm" -> {
                requireText(nodeText, "权限节点不能为空");
                String key = nodeText.trim();
                Instant preservedExpiry = null;
                if ("set_perm".equals(action) && durationSeconds <= 0) {
                    for (Node existing : group.getNodes()) {
                        if (existing instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key)) {
                            preservedExpiry = pn.getExpiry();
                            break;
                        }
                    }
                }
                group.data().clear(n -> n instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key));
                PermissionNode.Builder builder = PermissionNode.builder(key).value(value);
                if (durationSeconds > 0) {
                    builder.expiry(durationSeconds, TimeUnit.SECONDS);
                } else if (preservedExpiry != null && preservedExpiry.isAfter(Instant.now())) {
                    builder.expiry(preservedExpiry);
                }
                group.data().add(builder.build());
            }
            case "remove_perm" -> {
                requireText(nodeText, "权限节点不能为空");
                String key = nodeText.trim();
                group.data().clear(n -> n instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key));
            }
            case "set_prefix" -> {
                group.data().clear(n -> n instanceof PrefixNode);
                if (nodeText != null && !nodeText.isEmpty()) {
                    group.data().add(PrefixNode.builder(nodeText, Math.max(0, priority)).build());
                }
            }
            case "set_suffix" -> {
                group.data().clear(n -> n instanceof SuffixNode);
                if (nodeText != null && !nodeText.isEmpty()) {
                    group.data().add(SuffixNode.builder(nodeText, Math.max(0, priority)).build());
                }
            }
            case "set_weight" -> {
                int w = priority;
                if (nodeText != null && !nodeText.isBlank()) {
                    try {
                        w = Integer.parseInt(nodeText.trim());
                    } catch (NumberFormatException ignored) {
                        // Use priority param
                    }
                }
                group.data().clear(n -> n instanceof WeightNode);
                group.data().add(WeightNode.builder(w).build());
            }
            case "add_parent" -> {
                String parent = normalizeGroupName(nodeText);
                if (parent.equalsIgnoreCase(groupName)) {
                    throw new IllegalArgumentException("不能将权限组自身设为父级");
                }
                if (gm.getGroup(parent) == null && gm.loadGroup(parent).join().isEmpty()) {
                    throw new IllegalArgumentException("父级权限组不存在: " + parent);
                }
                InheritanceNode.Builder builder = InheritanceNode.builder(parent).value(true);
                if (durationSeconds > 0) {
                    builder.expiry(durationSeconds, TimeUnit.SECONDS);
                }
                group.data().add(builder.build());
            }
            case "remove_parent" -> {
                String parent = normalizeGroupName(nodeText);
                group.data().clear(n -> n instanceof InheritanceNode in && in.getGroupName().equalsIgnoreCase(parent));
            }
            default -> throw new IllegalArgumentException("不支持的权限组操作: " + action);
        }

        gm.saveGroup(group).join();
        luckPerms.getMessagingService().ifPresent(ms -> ms.pushUpdate());
        if (auditLog) {
            plugin.getLogger().info("[App LuckPerms] 修改权限组 " + groupName + ": " + action + " -> " + safe(nodeText));
        }
        return serializeGroup(group);
    }

    Map<String, Object> getUserDetails(UUID uuid, String fallbackName) {
        UserManager um = luckPerms.getUserManager();
        User user = um.loadUser(uuid, fallbackName).join();
        return serializeUser(user, fallbackName);
    }

    Map<String, Object> modifyUser(
            UUID uuid,
            String fallbackName,
            String rawAction,
            String target,
            boolean value,
            int priority,
            long durationSeconds,
            boolean auditLog
    ) {
        if (rawAction == null || rawAction.isBlank()) {
            throw new IllegalArgumentException("action 不能为空");
        }
        String action = rawAction.trim().toLowerCase(Locale.ROOT);

        UserManager um = luckPerms.getUserManager();
        GroupManager gm = luckPerms.getGroupManager();
        User user = um.loadUser(uuid, fallbackName).join();

        switch (action) {
            case "set_primary_group" -> {
                String groupName = normalizeGroupName(target);
                if (gm.getGroup(groupName) == null && gm.loadGroup(groupName).join().isEmpty()) {
                    throw new IllegalArgumentException("目标权限组不存在: " + groupName);
                }
                // Ensure the user inherits the target group before switching primaryGroup
                boolean alreadyInherits = user.getNodes().stream()
                        .anyMatch(n -> n instanceof InheritanceNode in
                                && in.getGroupName().equalsIgnoreCase(groupName)
                                && in.getValue()
                                && !in.hasExpiry());
                if (!alreadyInherits) {
                    user.data().add(InheritanceNode.builder(groupName).value(true).build());
                }
                user.setPrimaryGroup(groupName);
            }
            case "add_group" -> {
                String groupName = normalizeGroupName(target);
                if (gm.getGroup(groupName) == null && gm.loadGroup(groupName).join().isEmpty()) {
                    throw new IllegalArgumentException("目标权限组不存在: " + groupName);
                }
                InheritanceNode.Builder builder = InheritanceNode.builder(groupName).value(true);
                if (durationSeconds > 0) {
                    builder.expiry(durationSeconds, TimeUnit.SECONDS);
                }
                user.data().add(builder.build());
            }
            case "remove_group" -> {
                String groupName = normalizeGroupName(target);
                if (groupName.equalsIgnoreCase(user.getPrimaryGroup())) {
                    // Demote primary group to default if removing current primary group
                    if (!"default".equalsIgnoreCase(groupName)) {
                        user.data().add(InheritanceNode.builder("default").value(true).build());
                        user.setPrimaryGroup("default");
                    } else {
                        throw new IllegalArgumentException("无法直接移除玩家的 default 主权限组");
                    }
                }
                user.data().clear(n -> n instanceof InheritanceNode in && in.getGroupName().equalsIgnoreCase(groupName));
            }
            case "add_perm", "set_perm" -> {
                requireText(target, "权限节点不能为空");
                String key = target.trim();
                Instant preservedExpiry = null;
                if ("set_perm".equals(action) && durationSeconds <= 0) {
                    for (Node existing : user.getNodes()) {
                        if (existing instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key)) {
                            preservedExpiry = pn.getExpiry();
                            break;
                        }
                    }
                }
                user.data().clear(n -> n instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key));
                PermissionNode.Builder builder = PermissionNode.builder(key).value(value);
                if (durationSeconds > 0) {
                    builder.expiry(durationSeconds, TimeUnit.SECONDS);
                } else if (preservedExpiry != null && preservedExpiry.isAfter(Instant.now())) {
                    builder.expiry(preservedExpiry);
                }
                user.data().add(builder.build());
            }
            case "remove_perm" -> {
                requireText(target, "权限节点不能为空");
                String key = target.trim();
                user.data().clear(n -> n instanceof PermissionNode pn && pn.getPermission().equalsIgnoreCase(key));
            }
            case "set_prefix" -> {
                user.data().clear(n -> n instanceof PrefixNode);
                if (target != null && !target.isEmpty()) {
                    user.data().add(PrefixNode.builder(target, Math.max(0, priority)).build());
                }
            }
            case "set_suffix" -> {
                user.data().clear(n -> n instanceof SuffixNode);
                if (target != null && !target.isEmpty()) {
                    user.data().add(SuffixNode.builder(target, Math.max(0, priority)).build());
                }
            }
            case "clear_prefix" -> user.data().clear(n -> n instanceof PrefixNode);
            case "clear_suffix" -> user.data().clear(n -> n instanceof SuffixNode);
            default -> throw new IllegalArgumentException("不支持的玩家权限操作: " + action);
        }

        um.saveUser(user).join();
        luckPerms.getMessagingService().ifPresent(ms -> ms.pushUserUpdate(user));

        if (auditLog) {
            plugin.getLogger().info("[App LuckPerms] 修改玩家 " + (user.getUsername() != null ? user.getUsername() : uuid)
                    + ": " + action + " -> " + safe(target));
        }
        return serializeUser(user, fallbackName);
    }

    private Map<String, Object> serializeGroup(Group group) {
        CachedMetaData meta = group.getCachedData().getMetaData();
        List<String> parents = new ArrayList<>();
        List<Map<String, Object>> permissions = new ArrayList<>();

        for (Node node : group.getNodes()) {
            if (node instanceof InheritanceNode in && in.getValue()) {
                parents.add(in.getGroupName());
            } else if (node instanceof PermissionNode pn) {
                permissions.add(serializePermissionNode(pn));
            }
        }
        permissions.sort(Comparator.comparing(m -> String.valueOf(m.get("key"))));

        Map<String, Object> map = new LinkedHashMap<>();
        map.put("name", group.getName());
        map.put("displayName", group.getDisplayName() != null ? group.getDisplayName() : group.getName());
        map.put("weight", group.getWeight().orElse(0));
        map.put("prefix", safe(meta.getPrefix()));
        map.put("suffix", safe(meta.getSuffix()));
        map.put("parents", parents);
        map.put("permissionCount", permissions.size());
        map.put("permissions", permissions);
        return map;
    }

    private Map<String, Object> serializeUser(User user, String fallbackName) {
        CachedMetaData meta = user.getCachedData().getMetaData();
        List<Map<String, Object>> groups = new ArrayList<>();
        List<Map<String, Object>> permissions = new ArrayList<>();

        for (Node node : user.getNodes()) {
            if (node instanceof InheritanceNode in && in.getValue()) {
                Map<String, Object> g = new LinkedHashMap<>();
                g.put("group", in.getGroupName());
                g.put("temporary", in.hasExpiry());
                Instant expiry = in.getExpiry();
                g.put("expiryEpochSec", expiry != null ? expiry.getEpochSecond() : 0L);
                groups.add(g);
            } else if (node instanceof PermissionNode pn) {
                permissions.add(serializePermissionNode(pn));
            }
        }
        permissions.sort(Comparator.comparing(m -> String.valueOf(m.get("key"))));

        Map<String, Object> map = new LinkedHashMap<>();
        map.put("uuid", user.getUniqueId().toString());
        map.put("username", user.getUsername() != null ? user.getUsername() : safe(fallbackName));
        map.put("primaryGroup", safe(user.getPrimaryGroup()));
        map.put("prefix", safe(meta.getPrefix()));
        map.put("suffix", safe(meta.getSuffix()));
        map.put("groups", groups);
        map.put("permissions", permissions);
        return map;
    }

    private Map<String, Object> serializePermissionNode(PermissionNode pn) {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("key", pn.getPermission());
        map.put("value", pn.getValue());
        map.put("temporary", pn.hasExpiry());
        Instant expiry = pn.getExpiry();
        map.put("expiryEpochSec", expiry != null ? expiry.getEpochSecond() : 0L);
        return map;
    }

    private static String normalizeGroupName(String raw) {
        requireText(raw, "权限组名称不能为空");
        String cleaned = raw.trim().toLowerCase(Locale.ROOT);
        if (!cleaned.matches("[a-z0-9_\\-.]+")) {
            throw new IllegalArgumentException("权限组名称仅允许字母、数字、下划线、连字符与点号");
        }
        return cleaned;
    }

    private static void requireText(String s, String error) {
        if (s == null || s.isBlank()) {
            throw new IllegalArgumentException(error);
        }
    }

    private static String safe(String s) {
        return s == null ? "" : s;
    }
}
