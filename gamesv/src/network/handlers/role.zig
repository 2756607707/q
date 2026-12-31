const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const dispatch = @import("combat.zig");
const Assets = @import("../../data/Assets.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const Scene = @import("../../logic/Scene.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const RoleFavor = @import("../../logic/helpers/role_favor.zig");
const quest_runner = @import("../../logic/quest_runner.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerSettingsComponent = @import("../../logic/component/player/PlayerSettingsComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const log_capture = @import("../../log_capture.zig");
const PlayerSettingsInfo = @import("../../fs/PlayerSettingsInfo.zig");
const Account = @import("../../fs/Account.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Events = @import("../../logic/events.zig");
const RoleAttributeSync = @import("../helpers/role_attribute_sync.zig");
const RoleStats = @import("../../logic/helpers/role_stats.zig");
const RoleHelper = @import("../../logic/helpers/role.zig");
const EchoShared = @import("echo/shared.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");

fn pushWeaponEquipNotify(txn: anytype, alloc: mem.Alloc, role_id: i32, weapon_id: i32, io: std.Io) !void {
    if (weapon_id == 0) return;

    var data_list: std.ArrayList(pb.RoleLoadEquipData) = .empty;
    defer data_list.deinit(alloc.arena);
    try data_list.append(alloc.arena, .{
        .RoleId = role_id,
        .Pos = .Weapon,
        .EquipIncId = weapon_id,
    });

    try txn.conn.push(alloc.gpa, io, pb.EquipTakeOnNotify{ .DataList = data_list });
}

fn pushPhantomEquipNotify(
    txn: anytype,
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    role_id: i32,
    io: std.Io,
) !void {
    var changed_roles: std.array_hash_map.Auto(i32, void) = .empty;
    defer changed_roles.deinit(alloc.gpa);
    try changed_roles.put(alloc.gpa, role_id, {});

    try EchoShared.pushRolePropUpdate(txn, alloc, assets, role_comp, echo_comp, weapon_comp, changed_roles, io);
    try txn.conn.push(alloc.gpa, io, pb.PhantomPutOnNotify{
        .EquipInfoList = try EchoShared.changedEquipInfoList(echo_comp, changed_roles, alloc.arena),
    });
}

pub fn onRoleFavorListRequest(
    txn: *Transaction(pb.RoleFavorListRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    const favor_list = try RoleFavor.buildList(
        alloc.arena,
        assets,
        role_comp,
        quest_comp,
        side_quest_comp,
    );
    txn.respond(.{ .ErrorCode = .Success, .FavorList = favor_list });
}

// The client only sends this when it has shown the entry as ItemCanUnLock
// (RoleFavorInfoView.HandleLockItemData).  The unlock lives in the quest save
// so a reconnect keeps it; the response echoes the three ids, and RoleFavorActive
// plus RoleFavorNewCanUnLock tell the client what to repaint.
pub fn onRoleFavorUnLockRequest(
    txn: *Transaction(pb.RoleFavorUnLockRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    fs: *FileSystem,
    role_comp: *PlayerRoleComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    io: std.Io,
) !void {
    const item_type = txn.message.ItemType orelse .Word;
    const role_id = txn.message.RoleId;
    const item_id = txn.message.UnLockId;
    const reply = pb.RoleFavorUnLockResponse{
        .ErrCode = .Success,
        .ItemType = item_type,
        .RoleId = role_id,
        .UnLockId = item_id,
    };

    const info_ptr: *RoleInfo = role_comp.role_map.getPtr(role_id) orelse {
        var reply_not_found = reply;
        reply_not_found.ErrCode = .ErrFavorRoleNotFound;
        txn.respond(reply_not_found);
        return;
    };

    // Only existence matters: a missing row is the only conf error, and the
    // unlock state itself is derived from the row's condition group below.
    switch (item_type) {
        .Word => if (assets.tables.favor_word.getDataById(item_id) == null) {
            var bad = reply;
            bad.ErrCode = .ErrFavorConfNotFound;
            txn.respond(bad);
            return;
        },
        .Story => if (assets.tables.favor_story.getDataById(item_id) == null) {
            var bad = reply;
            bad.ErrCode = .ErrFavorConfNotFound;
            txn.respond(bad);
            return;
        },
        .Goods => if (assets.tables.favor_goods.getDataById(item_id) == null) {
            var bad = reply;
            bad.ErrCode = .ErrFavorConfNotFound;
            txn.respond(bad);
            return;
        },
    }

    const key = try RoleFavor.unlockKey(alloc.arena, role_id, item_type);
    if (quest_comp.info.findVar(RoleFavor.unlock_scope, key, item_id) != null) {
        var done = reply;
        done.ErrCode = .ErrFavorItemHasUnLocked;
        txn.respond(done);
        return;
    }

    const status = try RoleFavor.buildOneWithUnlocked(
        alloc.arena,
        assets,
        role_id,
        info_ptr,
        quest_comp,
        side_quest_comp,
        .{},
    );
    const current = switch (item_type) {
        .Word => itemInList(status.WordIds.items, item_id),
        .Story => itemInList(status.StoryIds.items, item_id),
        .Goods => itemInList(status.GoodsIds.items, item_id),
    };
    // Baseline rows (no condition group) are already owned, so the only thing
    // the client can still be asking for is an ItemCanUnLock entry.
    if (current != @as(?pb.FavorItemStatus, .ItemCanUnLock)) {
        var locked = reply;
        locked.ErrCode = .ErrFavorItemLocked;
        txn.respond(locked);
        return;
    }

    try quest_comp.info.setVar(alloc.gpa, RoleFavor.unlock_scope, key, item_id, 1, 1, true, "");
    quest_runner.saveQuestInfo(fs, alloc, quest_comp) catch |err| {
        log_capture.err(.role, "failed to save favour unlock {d}/{d}: {t}", .{ role_id, item_id, err });
    };

    txn.respond(reply);

    // RoleFavorActiveNotify carries a whole RoleFavor row and the client
    // replaces its copy with it, so it must list every stored unlock (typed
    // per bucket, so a Story unlock never leaks into a same-id Goods row).
    const rebuilt = try RoleFavor.buildOnePersisted(
        alloc.arena,
        assets,
        role_id,
        info_ptr,
        quest_comp,
        side_quest_comp,
    );
    try txn.conn.push(alloc.gpa, io, pb.RoleFavorActiveNotify{ .RoleFavorInfo = rebuilt });
    // 3.8's 24807 (RoleFavorNewCanUnLock) means "this other entry just became
    // unlockable", not "this one was unlocked"; 0 when there is none.
    var next_id: i32 = 0;
    const pending = switch (item_type) {
        .Word => rebuilt.WordIds.items,
        .Story => rebuilt.StoryIds.items,
        .Goods => rebuilt.GoodsIds.items,
    };
    for (pending) |entry| {
        if (entry.Status == .ItemCanUnLock) {
            next_id = entry.Id;
            break;
        }
    }
    try txn.conn.push(alloc.gpa, io, pb.RoleFavorNewCanUnLockNotify{
        .ItemType = item_type,
        .RoleId = role_id,
        .CanUnLockId = next_id,
    });
}

fn itemInList(list: []const pb.FavorItem, item_id: i32) ?pb.FavorItemStatus {
    for (list) |entry| {
        if (entry.Id == item_id) return entry.Status;
    }
    return null;
}

pub fn onRoleSexChangeRequest(
    txn: *Transaction(pb.RoleSexChangeRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    buff_timers: *BuffTimerScheduler,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.ConfigComponent, *Scene.Entity.PlayerIDComponent }),
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const target_gender = txn.message.Sex;
    const current_gender = basic_comp.info.attributes.sex;

    if (target_gender == current_gender) {
        txn.respond(.{
            .ErrorCode = .Success,
            .Sex = current_gender,
        });
        return;
    }

    const source_role_id = RoleHelper.currentFormationMainRoleId(assets, scene, current_gender) orelse
        RoleHelper.selectedMainRoleId(assets, role_comp, current_gender, basic_comp.info.selected_main_role_id) orelse {
        txn.respond(.{
            .ErrorCode = .ErrRoleSexFuncNotOpen,
            .Sex = current_gender,
        });
        return;
    };
    const source_role_config = assets.tables.role_info.getDataById(source_role_id) orelse {
        txn.respond(.{
            .ErrorCode = .RequestParamError,
            .Sex = current_gender,
        });
        return;
    };
    const target_role_id = RoleHelper.mainRoleIdForElement(assets, target_gender, source_role_config.ElementId) orelse {
        txn.respond(.{
            .ErrorCode = .ErrRoleSexFuncNotOpen,
            .Sex = current_gender,
        });
        return;
    };

    const transfer = try RoleHelper.transferMainRoleState(
        alloc,
        fs,
        assets,
        scene,
        basic_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        source_role_id,
        target_role_id,
    );
    try events.enqueue(.role_info_modified, .{ .role_id = target_role_id });

    basic_comp.info.attributes.sex = target_gender;
    try RoleHelper.saveBasicInfo(fs, alloc.arena, basic_comp);
    try Account.syncLoginSexForPlayer(alloc.arena, fs, basic_comp.player_id, target_gender);

    if (transfer.formation_changed) {
        try RoleHelper.resetRoles(
            scene,
            fs,
            assets,
            role_comp,
            weapon_comp,
            echo_comp,
            txn.conn,
            alloc,
            &.{target_role_id},
            buff_timers,
            now_ms,
            mechas,
            io,
        );
        try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
        buff_timers.syncAllLeftDurations(scene, now_ms);
        try scene.save(fs, alloc.gpa);
        try events.enqueue(.update_formations, .{});
    }

    const target_role = role_comp.role_map.getPtr(target_role_id) orelse {
        txn.respond(.{
            .ErrorCode = .RequestParamError,
            .Sex = current_gender,
        });
        return;
    };

    try txn.conn.push(alloc.gpa, io, pb.RoleChangeNotify{
        .SourceRoleId = source_role_id,
        .RoleInfo = try RoleStats.toClientRoleInfo(
            alloc.gpa,
            alloc.arena,
            assets,
            role_comp,
            target_role_id,
            target_role,
            weapon_comp,
            echo_comp,
        ),
    });
    try txn.conn.push(alloc.gpa, io, pb.RoleChangeUnlockNotify{
        .UnlockRoleIds = try RoleHelper.mainRoleUnlockList(assets, target_gender, alloc.arena),
    });

    txn.respond(.{
        .ErrorCode = .Success,
        .Sex = target_gender,
    });
    try txn.conn.push(alloc.gpa, io, pb.LogoutNotify{
        .ErrorCode = .ErrSexChangeLogout,
    });
}

pub fn onRoleElementChangeRequest(
    txn: *Transaction(pb.RoleElementChangeRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    buff_timers: *BuffTimerScheduler,
    mechas: Scene.Query(&.{ Scene.Entity, *Scene.Entity.MechaComponent, *Scene.Entity.ConfigComponent, *Scene.Entity.PlayerIDComponent }),
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const gender = basic_comp.info.attributes.sex;
    const target_role_id = RoleHelper.mainRoleIdForElement(assets, gender, txn.message.ElementType) orelse {
        txn.respond(.{ .ErrorCode = .ErrRoleChangeElementFunc });
        return;
    };
    const source_role_id = RoleHelper.currentFormationMainRoleId(assets, scene, gender) orelse
        RoleHelper.selectedMainRoleId(assets, role_comp, gender, basic_comp.info.selected_main_role_id) orelse target_role_id;

    const transfer = try RoleHelper.transferMainRoleState(
        alloc,
        fs,
        assets,
        scene,
        basic_comp,
        role_comp,
        weapon_comp,
        echo_comp,
        source_role_id,
        target_role_id,
    );
    if (transfer.basic_changed) try RoleHelper.saveBasicInfo(fs, alloc.arena, basic_comp);
    try events.enqueue(.role_info_modified, .{ .role_id = target_role_id });

    if (transfer.formation_changed) {
        try RoleHelper.resetRoles(
            scene,
            fs,
            assets,
            role_comp,
            weapon_comp,
            echo_comp,
            txn.conn,
            alloc,
            &.{target_role_id},
            buff_timers,
            now_ms,
            mechas,
            io,
        );
        try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
        buff_timers.syncAllLeftDurations(scene, now_ms);
        try scene.save(fs, alloc.gpa);
        try events.enqueue(.update_formations, .{});
    }

    const target_role = role_comp.role_map.getPtr(target_role_id) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    try pushWeaponEquipNotify(txn, alloc, target_role_id, target_role.weapon, io);
    try txn.conn.push(alloc.gpa, io, pb.RoleChangeNotify{
        .SourceRoleId = source_role_id,
        .RoleInfo = try RoleStats.toClientRoleInfo(
            alloc.gpa,
            alloc.arena,
            assets,
            role_comp,
            target_role_id,
            target_role,
            weapon_comp,
            echo_comp,
        ),
    });
    try pushPhantomEquipNotify(txn, alloc, assets, role_comp, weapon_comp, echo_comp, target_role_id, io);

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn SwitchRoleRequest(
    txn: *dispatch.CombatRequestTxn(.SwitchRoleRequest),
    scene: *Scene,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const request: pb.SwitchRoleRequest = txn.payload;
    const cur_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse {
        txn.respond(.{ .ErrorCode = .ErrFormationIdOutOfRange });
        return;
    };
    if (cur_idx >= scene.formation_info.formations.len) {
        txn.respond(.{ .ErrorCode = .ErrFormationIdOutOfRange });
        return;
    }
    const formation = &scene.formation_info.formations[cur_idx];
    const previous_role = formation.cur_role;
    formation.cur_role = request.RoleId;

    const slice = scene.entities.slice();
    for (slice.items(.config), 0..) |config, i| {
        if (config.config_id == previous_role) {
            slice.items(.visible)[i] = null;
        } else if (config.config_id == request.RoleId) {
            slice.items(.visible)[i] = .{};
        }
    }

    try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
    buff_timers.syncAllLeftDurations(scene, now_ms);
    try scene.save(fs, alloc.gpa);
    txn.respond(.{ .ErrorCode = .Success, .RoleId = request.RoleId });
}

fn setSkillLevel(role: *RoleInfo, gpa: std.mem.Allocator, skill_id: i32, level: i32) !void {
    for (role.skills) |*entry| {
        if (entry[0] == skill_id) {
            entry[1] = level;
            return;
        }
    }

    const new_skills = try gpa.alloc(@typeInfo(@TypeOf(role.skills)).pointer.child, role.skills.len + 1);
    @memcpy(new_skills[0..role.skills.len], role.skills);
    new_skills[role.skills.len] = .{ skill_id, level };

    if (role.skills.len != 0) gpa.free(role.skills);
    role.skills = new_skills;
}

fn getSkillLevel(role: *const RoleInfo, skill_id: i32) i32 {
    for (role.skills) |entry| {
        if (entry[0] == skill_id) return entry[1];
    }
    return 0;
}

fn setSkillNodeState(role: *RoleInfo, gpa: std.mem.Allocator, node_id: i32, active: bool, skill_id: i32) !void {
    for (role.skill_node_state) |*entry| {
        if (entry.node_id == node_id) {
            entry.active = active;
            entry.skill_id = skill_id;
            return;
        }
    }

    const new_nodes = try gpa.alloc(@typeInfo(@TypeOf(role.skill_node_state)).pointer.child, role.skill_node_state.len + 1);
    @memcpy(new_nodes[0..role.skill_node_state.len], role.skill_node_state);
    new_nodes[role.skill_node_state.len] = .{ .node_id = node_id, .active = active, .skill_id = skill_id };

    if (role.skill_node_state.len != 0) gpa.free(role.skill_node_state);
    role.skill_node_state = new_nodes;
}

fn getMaxResonantChainIndex(assets: *const Assets, group_id: i32) i32 {
    var max_index: i32 = 0;
    for (assets.tables.resonant_chain.items) |chain| {
        if (chain.GroupId == group_id and chain.GroupIndex > max_index) max_index = chain.GroupIndex;
    }
    return max_index;
}

fn getResonantChainByIndex(assets: *const Assets, group_id: i32, index: i32) ?Assets.DataTables.ResonantChain {
    for (assets.tables.resonant_chain.items) |chain| {
        if (chain.GroupId == group_id and chain.GroupIndex == index) return chain;
    }
    return null;
}

fn hasActivateConsumeItems(info: InventoryInfo, chain: Assets.DataTables.ResonantChain) bool {
    var iterator = chain.ActivateConsume.map.iterator();
    while (iterator.next()) |entry| {
        if (info.normalItemCount(entry.key_ptr.*) < entry.value_ptr.*) return false;
    }
    return true;
}

fn skillCurrencyValue(basic_comp: *PlayerBasicComponent, item_id: i32) ?*i32 {
    return switch (item_id) {
        1 => &basic_comp.info.attributes.exp,
        2 => &basic_comp.info.attributes.coin,
        3 => &basic_comp.info.attributes.cash_coin,
        4 => &basic_comp.info.attributes.rare_coin,
        else => null,
    };
}

pub fn canConsumeCosts(
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    costs: *const std.AutoHashMapUnmanaged(i32, i32),
) bool {
    var iterator = costs.iterator();
    while (iterator.next()) |cost| {
        if (cost.value_ptr.* <= 0) continue;
        if (skillCurrencyValue(basic_comp, cost.key_ptr.*)) |value| {
            if (value.* < cost.value_ptr.*) return false;
        } else if (inventory_comp.info.normalItemCount(cost.key_ptr.*) < cost.value_ptr.*) {
            return false;
        }
    }
    return true;
}

// Shared cost path for weapon growth: currencies live on basic_info, materials
// on the inventory. Callers stage a copy first so a failed save leaves both
// stores as they were.
pub fn consumeCosts(
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    alloc: mem.Alloc,
    costs: *const std.AutoHashMapUnmanaged(i32, i32),
    item_map: *std.ArrayList(pb.MapEntry(i32, i32)),
    basic_spent: *bool,
) !void {
    var iterator = costs.iterator();
    while (iterator.next()) |cost| {
        if (cost.value_ptr.* <= 0) continue;
        var remaining: i32 = undefined;
        if (skillCurrencyValue(basic_comp, cost.key_ptr.*)) |value| {
            if (value.* < cost.value_ptr.*) return error.ConsumeNotEnough;
            value.* -= cost.value_ptr.*;
            basic_spent.* = true;
            remaining = value.*;
        } else {
            if (!try InventoryInfo.consumeNormalItem(
                &inventory_comp.info,
                alloc.gpa,
                cost.key_ptr.*,
                cost.value_ptr.*,
            )) {
                return error.ConsumeNotEnough;
            }
            remaining = inventory_comp.info.normalItemCount(cost.key_ptr.*);
        }
        try item_map.append(alloc.arena, .{
            .key = cost.key_ptr.*,
            .value = remaining,
        });
    }
}

pub fn notifyItemBalances(conn: *@import("../Connection.zig"), alloc: mem.Alloc, io: std.Io, updates: []const pb.MapEntry(i32, i32)) !void {
    var items: std.ArrayList(pb.NormalItem) = .empty;
    for (updates) |entry| {
        try items.append(alloc.arena, .{ .Id = entry.key, .Count = entry.value, .ExpireTime = 0 });
    }
    try conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{ .NormalItemList = items, .NoTips = true });
}


fn consumeActivateItems(
    info: *InventoryInfo,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    chain: Assets.DataTables.ResonantChain,
) !std.ArrayList(pb.NormalItem) {
    var updated_items: std.ArrayList(pb.NormalItem) = .empty;
    var iterator = chain.ActivateConsume.map.iterator();
    while (iterator.next()) |entry| {
        _ = try InventoryInfo.consumeNormalItem(info, gpa, entry.key_ptr.*, entry.value_ptr.*);
        try updated_items.append(arena, .{
            .Id = entry.key_ptr.*,
            .Count = info.normalItemCount(entry.key_ptr.*),
            .ExpireTime = 0,
        });
    }
    return updated_items;
}

fn toClientRoleInfo(info: *const RoleInfo, arena: std.mem.Allocator, id: i32) !pb.RoleInfo {
    var proto: pb.RoleInfo = .{
        .RoleId = id,
        .Name = "",
        .Level = info.level,
        .Exp = info.exp,
        .Breakthrough = info.breakthrough,
        .Star = info.star,
        .Favor = info.favor,
        .CurModel = info.cur_model,
        .CreateTime = info.create_time,
        .ResonantChainGroupIndex = info.resonant_chain_group_index,
        .SkinId = info.role_skin_id,
        .EnableSelfBgm = info.enable_self_bgm,
    };

    try proto.Skills.ensureTotalCapacity(arena, info.skills.len);
    for (info.skills) |entry| proto.Skills.appendAssumeCapacity(.{ .Key = entry[0], .Value = entry[1] });

    try proto.Phantom.ensureTotalCapacity(arena, info.phantom.len);
    for (info.phantom) |entry| proto.Phantom.appendAssumeCapacity(.{ .Key = entry[0], .Value = entry[1] });

    try proto.BaseProp.ensureTotalCapacity(arena, info.base_prop.len);
    for (info.base_prop, 0..) |value, key| proto.BaseProp.appendAssumeCapacity(.{ .Key = @intCast(key), .Value = value });

    try proto.AddProp.ensureTotalCapacity(arena, info.add_prop.len);
    for (info.add_prop, 0..) |value, key| proto.AddProp.appendAssumeCapacity(.{ .Key = @intCast(key), .Value = value });

    try proto.Reson.ensureTotalCapacity(arena, info.reson.len);
    for (info.reson) |entry| proto.Reson.appendAssumeCapacity(.{ .ResonId = entry.id, .IsOpen = entry.open, .Increase = entry.increase });

    try proto.Models.appendSlice(arena, info.models);

    try proto.SkillNodeState.ensureTotalCapacity(arena, info.skill_node_state.len);
    for (info.skill_node_state) |node| {
        proto.SkillNodeState.appendAssumeCapacity(.{ .SkillNodeId = node.node_id, .IsActive = node.active, .SkillId = node.skill_id });
    }

    return proto;
}

pub fn onRobotRolePropRequest(
    txn: *Transaction(pb.RobotRolePropRequest),
    alloc: mem.Alloc,
    role_comp: *PlayerRoleComponent,
) !void {
    var prop_list: std.ArrayList(pb.RobotRoleInfo) = .empty;

    for (txn.message.RoleIds.items) |role_id| {
        const role = role_comp.role_map.get(role_id) orelse continue;
        var prop: pb.RobotRoleInfo = .{ .RoleId = role_id };

        try prop.BaseProp.ensureTotalCapacity(alloc.arena, role.base_prop.len);
        for (role.base_prop, 0..) |value, key| {
            prop.BaseProp.appendAssumeCapacity(.{ .Key = @intCast(key), .Value = value });
        }

        try prop.AddProp.ensureTotalCapacity(alloc.arena, role.add_prop.len);
        for (role.add_prop, 0..) |value, key| {
            prop.AddProp.appendAssumeCapacity(.{ .Key = @intCast(key), .Value = value });
        }

        try prop_list.append(alloc.arena, prop);
    }

    txn.respond(.{
        .Error = .Success,
        .RobotRoleInfo = prop_list,
    });
}

fn upgradeSkill(
    alloc: mem.Alloc,
    conn: *@import("../Connection.zig"),
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    role: *RoleInfo,
    role_id: i32,
    skill_id: i32,
    target: ?i32,
    inventory: *PlayerInventoryComponent,
    basic: *PlayerBasicComponent,
    updates: *std.ArrayList(pb.MapEntry(i32, i32)),
) !pb.ErrorCode {
    const skill = assets.tables.skill.getDataById(skill_id) orelse return .ErrSkillInfoParamError;
    const config = assets.tables.role_info.getDataById(role_id) orelse return .RequestParamError;
    const current = getSkillLevel(role, skill_id);
    if (current <= 0 or skill.SkillGroupId != config.SkillTreeGroupId) return .ErrSkillInfoParamError;
    if (current >= skill.MaxSkillLevel) return .ErrRoleSkillLevel;
    const next = target orelse current + 1;
    if (next <= current or next > skill.MaxSkillLevel) return .ErrRoleSkillLevel;

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    var level = current;
    while (level < next) {
        level += 1;
        const row = for (assets.tables.skill_level.items) |entry| {
            if (entry.SkillLevelGroupId == skill.SkillLevelGroupId and entry.SkillId == level) break entry;
        } else return .ErrSkillInfoParamError;
        const breach = switch (row.Condition) {
            0 => 0,
            500005...500009 => row.Condition - 500003,
            else => return .ErrSkillInfoParamError,
        };
        if (role.breakthrough < breach) return .ErrRoleSkillLevel;
        if (row.Consume.map.count() == 0) return .ErrSkillInfoParamError;
        var it = row.Consume.map.iterator();
        while (it.next()) |cost| {
            if (cost.value_ptr.* <= 0) return .ErrSkillInfoParamError;
            const sum = try costs.getOrPut(alloc.arena, cost.key_ptr.*);
            if (!sum.found_existing) sum.value_ptr.* = 0;
            sum.value_ptr.* = std.math.add(i32, sum.value_ptr.*, cost.value_ptr.*) catch return .ErrSkillInfoParamError;
        }
    }
    if (!canConsumeCosts(basic, inventory, &costs)) return .ErrConsumeNotEnough;

    var consumes: std.ArrayList(item_txn.Item) = .empty;
    {
        var it = costs.iterator();
        while (it.next()) |cost| {
            if (cost.value_ptr.* <= 0) continue;
            try consumes.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
        }
    }

    try setSkillLevel(role, alloc.gpa, skill_id, next);
    var committed = false;
    defer if (!committed) setSkillLevel(role, alloc.gpa, skill_id, current) catch {};

    const role_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ inventory.player_id, role_id });
    const role_save: FileSystem.Save = .{
        .path = role_path,
        .content = try file_util.serializeZon(alloc.arena, role.*),
    };
    const extra_saves = [_]FileSystem.Save{role_save};
    const result = item_txn.transact(
        alloc,
        fs,
        conn,
        io,
        assets,
        inventory,
        basic,
        consumes.items,
        &.{},
        &extra_saves,
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .ErrConsumeNotEnough;
        log_capture.err(.role, "failed to commit skill upgrade for role {d} skill {d}: {t}", .{ role_id, skill_id, err });
        return .InternalError;
    };
    committed = true;
    try updates.appendSlice(alloc.arena, result.item_map.items);
    return .Success;
}

fn breachConditionSatisfied(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    cond_id: i32,
) bool {
    if (cond_id <= 0) return true;
    if (assets.tables.condition.getDataById(cond_id) == null) return true;
    const eval_ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
    };
    return condition_eval.evaluateCondition(eval_ctx, cond_id, 0);
}

fn addNodeCosts(
    node: Assets.DataTables.SkillTree,
    costs: *std.AutoHashMapUnmanaged(i32, i32),
    gpa: std.mem.Allocator,
) !void {
    var iterator = node.Consume.map.iterator();
    while (iterator.next()) |cost| {
        const gop = try costs.getOrPut(gpa, cost.key_ptr.*);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* = std.math.add(i32, gop.value_ptr.*, cost.value_ptr.*) catch return error.InvalidSkillCost;
    }
}

pub fn onPbUpLevelSkillRequest(
    txn: *Transaction(pb.PbUpLevelSkillRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    fs: *FileSystem,
    inventory: *PlayerInventoryComponent,
    basic: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    var updates: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    const result = try upgradeSkill(alloc, txn.conn, io, fs, assets, role, request.RoleId, request.SkillId, null, inventory, basic, &updates);
    if (result != .Success) {
        txn.respond(.{ .ErrorCode = result });
        return;
    }
    if (updates.items.len != 0) try notifyItemBalances(txn.conn, alloc, io, updates.items);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .SkillInfo = .{ .Key = request.SkillId, .Value = getSkillLevel(role, request.SkillId) },
    });
}

pub fn onRoleActivateSkillRequest(
    txn: *Transaction(pb.RoleActivateSkillRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene_opt: *?Scene,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const role_config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    const node = assets.tables.skill_tree.getDataById(request.SkillNodeId) orelse {
        txn.respond(.{ .ErrorCode = .ErrRolSkillNodeTypeUlock });
        return;
    };
    if (node.NodeGroup != role_config.SkillTreeGroupId) {
        txn.respond(.{ .ErrorCode = .ErrRolSkillNodeTypeUlock });
        return;
    }

    for (role.skill_node_state) |entry| {
        if (entry.node_id == request.SkillNodeId and entry.active) {
            txn.respond(.{
                .ErrorCode = .Success,
                .RoleId = request.RoleId,
                .SkillInfo = .{ .Key = node.SkillId, .Value = if (node.SkillId != 0) getSkillLevel(role, node.SkillId) else 0 },
            });
            return;
        }
    }

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);
    addNodeCosts(node, &costs, alloc.gpa) catch {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (!canConsumeCosts(basic_comp, inventory_comp, &costs)) {
        txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough });
        return;
    }
    var consumes: std.ArrayList(item_txn.Item) = .empty;
    {
        var cost_iterator = costs.iterator();
        while (cost_iterator.next()) |cost| {
            if (cost.value_ptr.* <= 0) continue;
            try consumes.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
        }
    }

    var staged = role.*;
    staged.skills = try alloc.gpa.dupe(@typeInfo(@TypeOf(role.skills)).pointer.child, role.skills);
    staged.skill_node_state = alloc.gpa.dupe(@typeInfo(@TypeOf(role.skill_node_state)).pointer.child, role.skill_node_state) catch |err| {
        alloc.gpa.free(staged.skills);
        return err;
    };
    var staged_owned = true;
    defer if (staged_owned) {
        alloc.gpa.free(staged.skills);
        alloc.gpa.free(staged.skill_node_state);
    };

    try setSkillNodeState(&staged, alloc.gpa, request.SkillNodeId, true, node.SkillId);
    if (node.SkillId != 0 and getSkillLevel(&staged, node.SkillId) == 0) {
        try setSkillLevel(&staged, alloc.gpa, node.SkillId, 1);
    }
    const role_save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ role_comp.player_id, request.RoleId }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };
    const extra_saves = [_]FileSystem.Save{role_save};
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        consumes.items,
        &.{},
        &extra_saves,
    ) catch |err| {
        if (err == error.ConsumeNotEnough) {
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough });
            return;
        }
        log_capture.err(.role, "failed to commit skill node activation for role {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    alloc.gpa.free(role.skills);
    alloc.gpa.free(role.skill_node_state);
    role.* = staged;
    staged_owned = false;
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    var node_states: std.ArrayList(pb.ArraySkillNode) = .empty;
    try node_states.ensureTotalCapacity(alloc.arena, role.skill_node_state.len);
    for (role.skill_node_state) |entry| {
        node_states.appendAssumeCapacity(.{
            .SkillNodeId = entry.node_id,
            .IsActive = entry.active,
            .SkillId = entry.skill_id,
        });
    }

    try txn.conn.push(alloc.gpa, io, pb.RoleSkillNodeNotify{
        .RoleId = request.RoleId,
        .SkillNodeState = node_states,
    });
    if (scene_opt.*) |*scene| {
        const stat_query: Scene.Query(&.{
            Scene.Entity,
            *Scene.Entity.ConfigComponent,
            *Scene.Entity.AttributeComponent,
        }) = .{ .iterator = .{ .entities = &scene.entities } };
        try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, request.RoleId, io);
    }

    const skill_info: ?pb.ArrayIntInt = if (node.SkillId != 0)
        .{ .Key = node.SkillId, .Value = @max(getSkillLevel(role, node.SkillId), 1) }
    else
        null;
    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .SkillInfo = skill_info,
    });
}

fn findSkillLevelRow(assets: *const Assets, group_id: i32, level: i32) ?*const Assets.DataTables.SkillLevel {
    for (assets.tables.skill_level.items) |*row| {
        if (row.SkillLevelGroupId == group_id and row.SkillId == level) return row;
    }
    return null;
}

fn skillUpgradeConditionSatisfied(role: *const RoleInfo, condition: i32) bool {
    return switch (condition) {
        0 => true,
        500005...500009 => role.breakthrough >= condition - 500003,
        else => false,
    };
}

fn buildSkillEffect(
    assets: *const Assets,
    alloc: mem.Alloc,
    skill: Assets.DataTables.Skill,
    level: i32,
) !pb.SkillEffect {
    const effective_level = @max(level, 1);
    var rows: std.ArrayList(*const Assets.DataTables.SkillDescription) = .empty;
    defer rows.deinit(alloc.arena);
    for (assets.tables.skill_description.items) |*row| {
        if (row.SkillLevelGroupId != skill.SkillLevelGroupId) continue;
        try rows.append(alloc.arena, row);
    }
    var index: usize = 1;
    while (index < rows.items.len) : (index += 1) {
        const current_row = rows.items[index];
        var insert: usize = index;
        while (insert > 0 and rows.items[insert - 1].Order > current_row.Order) : (insert -= 1) {
            rows.items[insert] = rows.items[insert - 1];
        }
        rows.items[insert] = current_row;
    }
    var effects: std.ArrayList(pb.OneSkillEffect) = .empty;
    try effects.ensureTotalCapacity(alloc.arena, rows.items.len);
    for (rows.items) |row| {
        var effect: pb.OneSkillEffect = .{ .Id = row.Id, .Desc = .empty };
        for (row.SkillDetailNum) |detail| {
            const values = detail.ArrayString;
            if (values.len == 0) continue;
            if (effective_level <= 0 or effective_level > @as(i32, @intCast(values.len))) continue;
            try effect.Desc.append(alloc.arena, values[@intCast(effective_level - 1)]);
        }
        effects.appendAssumeCapacity(effect);
    }
    return .{ .Level = effective_level, .EffectDescList = effects };
}

pub fn onRoleSkillLevelUpViewRequest(
    txn: *Transaction(pb.RoleSkillLevelUpViewRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
) !void {
    const role = role_comp.role_map.getPtr(txn.message.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const skill = assets.tables.skill.getDataById(txn.message.SkillId) orelse {
        txn.respond(.{ .ErrorCode = .ErrSkillInfoParamError });
        return;
    };
    const current = @min(@max(getSkillLevel(role, skill.Id), 1), skill.MaxSkillLevel);
    const next = if (current < skill.MaxSkillLevel) current + 1 else skill.MaxSkillLevel;

    var effects: std.ArrayList(pb.SkillEffect) = .empty;
    try effects.append(alloc.arena, try buildSkillEffect(assets, alloc, skill, next));
    var costs: std.ArrayList(pb.ArrayIntInt) = .empty;
    if (next > current) {
        const row = findSkillLevelRow(assets, skill.SkillLevelGroupId, next) orelse {
            txn.respond(.{ .ErrorCode = .ErrSkillInfoParamError });
            return;
        };
        var iterator = row.Consume.map.iterator();
        while (iterator.next()) |cost| {
            if (cost.value_ptr.* <= 0) continue;
            try costs.append(alloc.arena, .{ .Key = cost.key_ptr.*, .Value = cost.value_ptr.* });
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SkillEffectList = effects,
        .CostList = costs,
    });
}

pub fn onRoleSkillViewRequest(
    txn: *Transaction(pb.RoleSkillViewRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
) !void {
    const role = role_comp.role_map.getPtr(txn.message.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const skill = assets.tables.skill.getDataById(txn.message.SkillId) orelse {
        txn.respond(.{ .ErrorCode = .ErrSkillInfoParamError });
        return;
    };
    const current = @min(@max(getSkillLevel(role, skill.Id), 1), skill.MaxSkillLevel);
    const next = if (current < skill.MaxSkillLevel) current + 1 else skill.MaxSkillLevel;

    var current_effects: std.ArrayList(pb.SkillEffect) = .empty;
    try current_effects.append(alloc.arena, try buildSkillEffect(assets, alloc, skill, current));
    var next_effects: std.ArrayList(pb.SkillEffect) = .empty;
    try next_effects.append(alloc.arena, try buildSkillEffect(assets, alloc, skill, next));

    const condition_finish = if (current >= skill.MaxSkillLevel) true else blk: {
        const row = findSkillLevelRow(assets, skill.SkillLevelGroupId, current + 1) orelse break :blk false;
        break :blk skillUpgradeConditionSatisfied(role, row.Condition);
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .SkillEffectList = next_effects,
        .PreSkillEffectList = current_effects,
        .IsConditionFinish = condition_finish,
    });
}

pub fn onRoleSkillQuickLevelUpRequest(
    txn: *Transaction(pb.RoleSkillQuickLevelUpRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    fs: *FileSystem,
    inventory: *PlayerInventoryComponent,
    basic: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    var updates: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    const result = try upgradeSkill(alloc, txn.conn, io, fs, assets, role, request.RoleId, request.SkillId, request.TargetLevel, inventory, basic, &updates);
    if (result != .Success) {
        txn.respond(.{ .ErrorCode = result });
        return;
    }
    if (updates.items.len != 0) try notifyItemBalances(txn.conn, alloc, io, updates.items);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleInfo = try RoleStats.toClientRoleInfo(
            alloc.gpa,
            alloc.arena,
            assets,
            role_comp,
            request.RoleId,
            role,
            weapon_comp,
            echo_comp,
        ),
    });
}

pub fn onPlayerVoiceLanguageRequest(
    txn: *Transaction(pb.PlayerVoiceLanguageRequest),
    settings_comp: *PlayerSettingsComponent,
    alloc: mem.Alloc,
) !void {
    if (settings_comp.info.role_voices.len == 0) {
        txn.respond(.{ .ErrorCode = .NoRoleVoiceDataSet });
        return;
    }

    var role_voices: std.ArrayList(pb.RoleVoice) = .empty;
    try role_voices.ensureTotalCapacity(alloc.arena, settings_comp.info.role_voices.len);
    for (settings_comp.info.role_voices) |entry| {
        role_voices.appendAssumeCapacity(.{
            .RoleId = entry.RoleId,
            .VoiceId = entry.VoiceLanguage,
        });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleVoices = role_voices,
    });
}

pub fn onPlayerRoleVoiceSetRequest(
    txn: *Transaction(pb.PlayerRoleVoiceSetRequest),
    settings_comp: *PlayerSettingsComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var entries: std.ArrayList(PlayerSettingsInfo.RoleVoiceEntry) = .empty;
    if (txn.message.RoleVoices.items.len != 0) {
        try entries.appendSlice(scratch, settings_comp.info.role_voices);
        for (txn.message.RoleVoices.items) |voice| {
            if (voice.RoleId < 0) continue;
            var replaced = false;
            for (entries.items) |*entry| {
                if (entry.RoleId == voice.RoleId) {
                    entry.VoiceLanguage = voice.VoiceLanguage;
                    replaced = true;
                    break;
                }
            }
            if (!replaced) {
                try entries.append(scratch, .{
                    .RoleId = voice.RoleId,
                    .VoiceLanguage = voice.VoiceLanguage,
                });
            }
        }
    }

    var next = settings_comp.info;
    next.role_voices = entries.items;
    settings_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        std.log.scoped(.settings).err("failed to save role voice setting for {d}: {t}", .{ settings_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
}

/// 4.0 kept the exact RoleOperateSelfBgm request; the flag round-trips into
/// RoleInfo.EnableSelfBgm on every role push, so the toggle has to persist or
/// the client's toggle reverts on the next relog.
pub fn onRoleOperateSelfBgmRequest(
    txn: *Transaction(pb.RoleOperateSelfBgmRequest),
    events: *EventQueue,
    role_comp: *PlayerRoleComponent,
) !void {
    const role = role_comp.role_map.getPtr(txn.message.RoleId) orelse {
        txn.respond(.{
            .ErrorCode = .ErrRoleNoConfig,
            .RoleId = txn.message.RoleId,
            .IsOpen = txn.message.IsOpen,
        });
        return;
    };
    role.enable_self_bgm = txn.message.IsOpen;
    try events.enqueue(.role_info_modified, .{ .role_id = txn.message.RoleId });
    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = txn.message.RoleId,
        .IsOpen = txn.message.IsOpen,
    });
}

pub fn onResonantChainUnlockRequest(
    txn: *Transaction(pb.ResonantChainUnlockRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
    }),
    stat_query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
        *Scene.Entity.AttributeComponent,
    }),
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    io: std.Io,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const role_config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    const max_index = getMaxResonantChainIndex(assets, role_config.ResonantChainGroupId);
    if (max_index == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    if (role.resonant_chain_group_index >= max_index) {
        txn.respond(.{
            .ErrorCode = .Success,
            .RoleId = request.RoleId,
            .ResonantChainGroupIndex = role.resonant_chain_group_index,
        });
        return;
    }

    const next_index = role.resonant_chain_group_index + 1;
    const chain = getResonantChainByIndex(assets, role_config.ResonantChainGroupId, next_index) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    if (!hasActivateConsumeItems(inventory_comp.info, chain)) {
        txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
        return;
    }

    var consumes: std.ArrayList(item_txn.Item) = .empty;
    {
        var consume_iterator = chain.ActivateConsume.map.iterator();
        while (consume_iterator.next()) |entry| {
            if (entry.value_ptr.* <= 0) continue;
            try consumes.append(alloc.arena, .{ .id = entry.key_ptr.*, .count = entry.value_ptr.* });
        }
    }
    var staged = role.*;
    staged.resonant_chain_group_index = @min(role.resonant_chain_group_index + 1, max_index);
    const role_save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ role_comp.player_id, request.RoleId }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };
    const extra_saves = [_]FileSystem.Save{role_save};
    _ = item_txn.transact(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        consumes.items,
        &.{},
        &extra_saves,
    ) catch |err| {
        if (err == error.ConsumeNotEnough) {
            txn.respond(.{ .ErrorCode = .ErrRoleItemListNoEnough });
            return;
        }
        log_capture.err(.role, "failed to commit resonant chain unlock for role {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    role.resonant_chain_group_index = staged.resonant_chain_group_index;
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    if (getResonantChainByIndex(assets, role_config.ResonantChainGroupId, role.resonant_chain_group_index)) |new_chain| {
        if (new_chain.BuffIds.len > 0) {
            var entity_handle: ?Scene.Entity = null;
            var it = query.iterator;
            while (it.next()) |item| {
                const entity, const config_item = item;
                if (config_item.config_id == request.RoleId) {
                    entity_handle = entity;
                    break;
                }
            }

            if (entity_handle) |handle| {
                var buffs = try std.ArrayList(Events.BuffAdditionEntry).initCapacity(alloc.arena, new_chain.BuffIds.len);
                for (new_chain.BuffIds) |buff_id| {
                    buffs.appendAssumeCapacity(.{
                        .id = buff_id,
                        .is_active = true,
                        .stack_count = 1,
                    });
                }
                try events.enqueue(.buff_addition, .{
                    .target = handle,
                    .instigator = handle,
                    .buffs = buffs.items,
                });
            }
        }
    }

    try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, request.RoleId, io);

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .ResonantChainGroupIndex = role.resonant_chain_group_index,
    });
}

pub fn onRoleSkillBranchModifyRequest(
    txn: *Transaction(pb.RoleSkillBranchModifyRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    events: *EventQueue,
    io: std.Io,
    role_comp: *PlayerRoleComponent,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
    }),
) !void {
    const role = role_comp.role_map.getPtr(txn.message.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .ErrSkillBranchRoleValid });
        return;
    };
    const new_branch_id = txn.message.SkillBranch;
    const new_branch_data = assets.tables.skill_branch_buff.getDataById(new_branch_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrSkillBranchNotValid });
        return;
    };
    const branch_belongs = blk: {
        if (assets.tables.role_info.getDataById(txn.message.RoleId)) |role_config| {
            if (role_config.SkillBranchIds.len != 0) {
                break :blk std.mem.indexOfScalar(i32, role_config.SkillBranchIds, new_branch_id) != null;
            }
        }
        break :blk new_branch_data.RoleId == txn.message.RoleId;
    };
    if (!branch_belongs) {
        txn.respond(.{ .ErrorCode = .ErrSkillBranchNotValid });
        return;
    }
    if (role.skill_branch == new_branch_id) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    var entity_handle: ?Scene.Entity = null;
    var it = query.iterator;
    while (it.next()) |item| {
        const entity, const config = item;
        if (config.config_id == txn.message.RoleId) {
            entity_handle = entity;
            break;
        }
    }
    if (entity_handle) |handle| {
        if (assets.tables.skill_branch_buff.getDataById(role.skill_branch)) |prev_branch_data| {
            for (prev_branch_data.Buffs) |buff_id| {
                try events.enqueue(.buff_removal_by_id, .{
                    .entity = handle,
                    .buff_id = buff_id,
                });
            }
        }
        if (new_branch_data.Buffs.len > 0) {
            var add_buffs: std.ArrayList(Events.BuffAdditionEntry) = .empty;
            for (new_branch_data.Buffs) |buff_id| {
                try add_buffs.append(alloc.arena, .{
                    .id = buff_id,
                    .is_active = true,
                    .stack_count = 1,
                });
            }
            try events.enqueue(.buff_addition, .{
                .target = handle,
                .instigator = handle,
                .buffs = add_buffs.items,
            });
        }
    }

    role.skill_branch = new_branch_id;
    var configs: std.ArrayList(pb.RoleConfigInfo) = .empty;
    try configs.append(alloc.arena, .{ .RoleId = txn.message.RoleId, .SkillBranch = new_branch_id });
    try txn.conn.push(alloc.gpa, io, pb.RoleConfigInfoUpdateNotify{ .RoleConfigs = configs });
    try events.enqueue(.role_info_modified, .{ .role_id = txn.message.RoleId });
    try events.enqueue(.update_formations, .{});

    txn.respond(.{ .ErrorCode = .Success });
}
