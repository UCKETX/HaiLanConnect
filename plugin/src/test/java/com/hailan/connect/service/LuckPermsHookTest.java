package com.hailan.connect.service;

import net.luckperms.api.LuckPerms;
import net.luckperms.api.LuckPermsProvider;
import net.luckperms.api.cacheddata.CachedDataManager;
import net.luckperms.api.cacheddata.CachedMetaData;
import net.luckperms.api.messaging.MessagingService;
import net.luckperms.api.model.data.NodeMap;
import net.luckperms.api.model.group.Group;
import net.luckperms.api.model.group.GroupManager;
import net.luckperms.api.model.user.User;
import net.luckperms.api.model.user.UserManager;
import net.luckperms.api.node.NodeBuilderRegistry;
import net.luckperms.api.node.types.InheritanceNode;
import net.luckperms.api.node.types.PermissionNode;
import org.bukkit.plugin.java.JavaPlugin;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.MockedStatic;

import java.util.List;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.function.Predicate;
import java.util.logging.Logger;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

class LuckPermsHookTest {

    private LuckPerms luckPerms;
    private GroupManager groupManager;
    private UserManager userManager;
    private MessagingService messagingService;
    private LuckPermsHook hook;

    @BeforeEach
    void setUp() {
        JavaPlugin plugin = mock(JavaPlugin.class);
        when(plugin.getLogger()).thenReturn(Logger.getAnonymousLogger());

        luckPerms = mock(LuckPerms.class);
        groupManager = mock(GroupManager.class);
        userManager = mock(UserManager.class);
        messagingService = mock(MessagingService.class);

        when(luckPerms.getGroupManager()).thenReturn(groupManager);
        when(luckPerms.getUserManager()).thenReturn(userManager);
        when(luckPerms.getMessagingService()).thenReturn(Optional.of(messagingService));

        hook = new LuckPermsHook(plugin, luckPerms);
    }

    @Test
    void blocksDeletingDefaultGroupAndSelfParentInheritanceCycle() {
        IllegalArgumentException delEx = assertThrows(
                IllegalArgumentException.class,
                () -> hook.deleteGroup("default", false)
        );
        assertTrue(delEx.getMessage().contains("default"));

        Group vip = mock(Group.class);
        when(vip.getName()).thenReturn("vip");
        when(groupManager.loadGroup("vip")).thenReturn(CompletableFuture.completedFuture(Optional.of(vip)));

        IllegalArgumentException cycleEx = assertThrows(
                IllegalArgumentException.class,
                () -> hook.modifyGroup("vip", "add_parent", "vip", true, 100, 0, false)
        );
        assertTrue(cycleEx.getMessage().contains("自身"));
    }

    @Test
    void setPrimaryGroupAddsMissingInheritanceNodeAndPushesUpdate() {
        UUID uuid = UUID.fromString("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee");
        Group vip = mock(Group.class);
        when(vip.getName()).thenReturn("vip");
        when(vip.getWeight()).thenReturn(OptionalInt.of(20));
        when(groupManager.getGroup("vip")).thenReturn(vip);

        User user = mock(User.class);
        NodeMap nodeMap = mock(NodeMap.class);
        CachedDataManager cachedData = mock(CachedDataManager.class);
        CachedMetaData meta = mock(CachedMetaData.class);

        when(user.getUniqueId()).thenReturn(uuid);
        when(user.getUsername()).thenReturn("Alex");
        when(user.getPrimaryGroup()).thenReturn("vip");
        when(user.getNodes()).thenReturn(List.of());
        when(user.data()).thenReturn(nodeMap);
        when(user.getCachedData()).thenReturn(cachedData);
        when(cachedData.getMetaData()).thenReturn(meta);

        when(userManager.loadUser(uuid, "Alex")).thenReturn(CompletableFuture.completedFuture(user));
        when(userManager.saveUser(user)).thenReturn(CompletableFuture.completedFuture(null));

        NodeBuilderRegistry registry = mock(NodeBuilderRegistry.class);
        InheritanceNode.Builder builder = mock(InheritanceNode.Builder.class);
        InheritanceNode builtNode = mock(InheritanceNode.class);
        when(luckPerms.getNodeBuilderRegistry()).thenReturn(registry);
        when(registry.forInheritance()).thenReturn(builder);
        when(builder.group("vip")).thenReturn(builder);
        when(builder.value(true)).thenReturn(builder);
        when(builder.build()).thenReturn(builtNode);

        try (MockedStatic<LuckPermsProvider> provider = mockStatic(LuckPermsProvider.class)) {
            provider.when(LuckPermsProvider::get).thenReturn(luckPerms);
            hook.modifyUser(uuid, "Alex", "set_primary_group", "vip", true, 100, 0, false);
        }

        verify(nodeMap).add(builtNode);
        verify(user).setPrimaryGroup("vip");
        verify(userManager).saveUser(user);
        verify(messagingService).pushUserUpdate(user);
    }

    @Test
    void setPermReplacesExistingGroupPermissionValueAndPushesUpdate() {
        Group vip = mock(Group.class);
        NodeMap nodeMap = mock(NodeMap.class);
        CachedDataManager cachedData = mock(CachedDataManager.class);
        CachedMetaData meta = mock(CachedMetaData.class);
        PermissionNode existing = mock(PermissionNode.class);

        when(existing.getPermission()).thenReturn("essentials.fly");
        when(existing.getValue()).thenReturn(true);
        when(existing.getExpiry()).thenReturn(null);

        when(vip.getName()).thenReturn("vip");
        when(vip.getDisplayName()).thenReturn("vip");
        when(vip.getWeight()).thenReturn(OptionalInt.of(20));
        when(vip.getNodes()).thenReturn(List.of(existing));
        when(vip.data()).thenReturn(nodeMap);
        when(vip.getCachedData()).thenReturn(cachedData);
        when(cachedData.getMetaData()).thenReturn(meta);

        when(groupManager.loadGroup("vip")).thenReturn(CompletableFuture.completedFuture(Optional.of(vip)));
        when(groupManager.saveGroup(vip)).thenReturn(CompletableFuture.completedFuture(null));

        NodeBuilderRegistry registry = mock(NodeBuilderRegistry.class);
        PermissionNode.Builder permBuilder = mock(PermissionNode.Builder.class);
        PermissionNode flippedNode = mock(PermissionNode.class);
        when(luckPerms.getNodeBuilderRegistry()).thenReturn(registry);
        when(registry.forPermission()).thenReturn(permBuilder);
        when(permBuilder.permission("essentials.fly")).thenReturn(permBuilder);
        when(permBuilder.value(false)).thenReturn(permBuilder);
        when(permBuilder.build()).thenReturn(flippedNode);

        try (MockedStatic<LuckPermsProvider> provider = mockStatic(LuckPermsProvider.class)) {
            provider.when(LuckPermsProvider::get).thenReturn(luckPerms);
            hook.modifyGroup("vip", "set_perm", "essentials.fly", false, 100, 0, false);
        }

        verify(nodeMap).clear(any(Predicate.class));
        verify(permBuilder).value(false);
        verify(nodeMap).add(flippedNode);
        verify(groupManager).saveGroup(vip);
        verify(messagingService).pushUpdate();
    }
}
