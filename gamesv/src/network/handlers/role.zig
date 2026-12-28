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
const PlayerSettingsComponent = @import("../../logic/component/player/PlayerSettingsComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const PlayerSettingsInfo = @import("../../fs/PlayerSettingsInfo.zig");
const Account = @import("../../fs/Account.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Events = @import("../../logic/events.zig");
const RoleAttributeSync = @import("../helpers/role_attribute_sync.zig");
const RoleStats = @import("../../logic/helpers/role_stats.zig");
const RoleHelper = @import("../../logic/helpers/role.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const EchoShared = @import("echo/shared.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");
const energy_persist = @import("../../logic/helpers/energy_persist.zig");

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
) !void {
    var favor_list: std.ArrayList(pb.RoleFavor) = .empty;

    var iterator = role_comp.role_map.iterator();
    while (iterator.next()) |role_entry| {
        const role_id = role_entry.key_ptr.*;

        var role_favor: pb.RoleFavor = .{
            .RoleId = role_id,
            .Level = 5,
            .Exp = 16800,
        };

        for (assets.tables.favor_word.items) |word| {
            if (word.RoleId == role_id) {
                try role_favor.WordIds.append(alloc.arena, .{
                    .Id = word.Id,
                    .Status = .ItemUnLocked,
                });
            }
        }

        for (assets.tables.favor_story.items) |story| {
            if (story.RoleId == role_id) {
                try role_favor.StoryIds.append(alloc.arena, .{
                    .Id = story.Id,
                    .Status = .ItemUnLocked,
                });
            }
        }

        for (assets.tables.favor_goods.items) |goods| {
            if (goods.RoleId == role_id) {
                try role_favor.GoodsIds.append(alloc.arena, .{
                    .Id = goods.Id,
                    .Status = .ItemUnLocked,
                });
            }
        }

        try favor_list.append(alloc.arena, role_favor);
    }

    // RoleController updates the favor panel only on G9n === KRs and raises an
    // error tip otherwise; an omitted Optional decodes client-side as undefined.
    txn.respond(.{ .ErrorCode = .Success, .FavorList = favor_list });
}

pub fn onRoleFavorUnlockRequest(
    txn: *Transaction(pb.RoleFavorUnlockRequest),
    role_comp: *PlayerRoleComponent,
) !void {
    if (role_comp.role_map.get(txn.message.RoleId) == null) {
        txn.respond(.{
            .RoleId = txn.message.RoleId,
            .UnlockId = txn.message.UnlockId,
            .Param = txn.message.Param,
            .ErrorCode = .ErrFavorRoleNotFound,
        });
        return;
    }
    txn.respond(.{
        .RoleId = txn.message.RoleId,
        .UnlockId = txn.message.UnlockId,
        .Param = txn.message.Param,
        .ErrorCode = .Success,
    });
}

pub fn onRoleOperateSelfBgmRequest(
    txn: *Transaction(pb.RoleOperateSelfBgmRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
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
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/role/{}", .{
        role_comp.player_id,
        txn.message.RoleId,
    });
    comp_util.saveStruct(fs, role.*, path, alloc.arena) catch |err| {
        std.log.scoped(.role).err("failed to save role self bgm {d}: {t}", .{ txn.message.RoleId, err });
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = txn.message.RoleId,
        .IsOpen = txn.message.IsOpen,
    });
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
    role_comp: *PlayerRoleComponent,
    events: *EventQueue,
    io: std.Io,
) !void {
    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const request: pb.SwitchRoleRequest = txn.payload;
    if (scene.plot_party) |party| {
        if (party.active != 0) {
            txn.respond(.{ .ErrorCode = .Success, .RoleId = party.active });
            return;
        }
    }
    const formation = &scene.formation_info.formations[@intCast(scene.formation_info.cur_formation)];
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

    // Persist the outgoing role's liberation energy before the swap, otherwise
    // only the characters created at scene load would ever have it stored.
    persistRoleEnergy(role_comp, scene, previous_role);
    try events.enqueue(.role_info_modified, .{ .role_id = previous_role });

    try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
    buff_timers.syncAllLeftDurations(scene, now_ms);
    try scene.save(fs, alloc.gpa);
    txn.respond(.{ .ErrorCode = .Success, .RoleId = request.RoleId });
}

/// Copies the live Energy value of the role's scene entity into its RoleInfo so
/// it survives relogs. Called on role switch and scene leave; a missing entity
/// (role never spawned in this scene) leaves the stored value untouched.
fn persistRoleEnergy(
    role_comp: *PlayerRoleComponent,
    scene: *Scene,
    role_id: i32,
) void {
    _ = energy_persist.persistRoleEnergy(role_comp, scene, role_id);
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

fn skillCurrencyValue(basic_comp: *PlayerBasicComponent, item_id: i32) ?*i32 {
    return switch (item_id) {
        1 => &basic_comp.info.attributes.exp,
        2 => &basic_comp.info.attributes.coin,
        3 => &basic_comp.info.attributes.cash_coin,
        4 => &basic_comp.info.attributes.rare_coin,
        else => null,
    };
}

fn roleLevelExp(assets: *const Assets, group_id: i32, level: i32) i32 {
    for (assets.tables.role_level_consume.items) |entry| {
        if (entry.ConsumeGroupId == group_id and entry.Level == level) return entry.ExpCount;
    }
    return 0;
}

fn roleBreachConfig(assets: *const Assets, group_id: i32, breach_level: i32) ?Assets.DataTables.RoleBreach {
    for (assets.tables.role_breach.items) |entry| {
        if (entry.BreachGroupId == group_id and entry.BreachLevel == breach_level) return entry;
    }
    return null;
}

fn roleLevelLimit(assets: *const Assets, config: Assets.DataTables.RoleInfo, breakthrough: i32) i32 {
    if (roleBreachConfig(assets, config.BreachId, breakthrough)) |breach| return breach.MaxLevel;
    return config.MaxLevel;
}

fn addExpItemCosts(
    assets: *const Assets,
    items: []const pb.ArrayIntInt,
    costs: *std.AutoHashMapUnmanaged(i32, i32),
    gpa: std.mem.Allocator,
) !i64 {
    var gained_exp: i64 = 0;
    for (items) |item| {
        if (item.Value <= 0) continue;
        const exp_item = assets.tables.role_exp_item.getDataById(item.Key) orelse return error.InvalidExpItem;
        const added_exp = std.math.mul(i64, @as(i64, exp_item.BasicExp), @as(i64, item.Value)) catch return error.InvalidExpItem;
        gained_exp = std.math.add(i64, gained_exp, added_exp) catch return error.InvalidExpItem;
        if (gained_exp > std.math.maxInt(i32)) return error.InvalidExpItem;

        const gop = try costs.getOrPut(gpa, item.Key);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* = std.math.add(i32, gop.value_ptr.*, item.Value) catch return error.InvalidExpItem;
    }
    return gained_exp;
}

fn canConsumeCosts(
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

fn saveSkillConsumption(
    alloc: mem.Alloc,
    fs: *FileSystem,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    basic_changed: bool,
) !void {
    const inventory_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    });
    comp_util.saveStruct(fs, inventory_comp.info, inventory_path, alloc.arena) catch |err| {
        std.log.scoped(.role).err("failed to save inventory after role upgrade: {t}", .{err});
    };

    if (basic_changed) {
        RoleHelper.saveBasicInfo(fs, alloc.arena, basic_comp) catch |err| {
            std.log.scoped(.role).err("failed to save basic info after role upgrade: {t}", .{err});
        };
    }
}

fn saveRoleSync(alloc: mem.Alloc, fs: *FileSystem, role_comp: *PlayerRoleComponent, role_id: i32) void {
    const role = role_comp.role_map.getPtr(role_id) orelse return;
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/role/{}", .{ role_comp.player_id, role_id }) catch return;
    comp_util.saveStruct(fs, role.*, path, alloc.arena) catch |err| {
        std.log.scoped(.role).err("failed to save role {d} after upgrade: {t}", .{ role_id, err });
    };
}

fn applyRoleExp(
    assets: *const Assets,
    config: Assets.DataTables.RoleInfo,
    role: *RoleInfo,
    gained_exp: i64,
    limit: i32,
) void {
    var total_exp = std.math.add(i64, @as(i64, role.exp), gained_exp) catch std.math.maxInt(i32);
    while (role.level < limit) {
        const needed_exp = roleLevelExp(assets, config.LevelConsumeId, role.level + 1);
        if (needed_exp <= 0 or total_exp < needed_exp) break;
        total_exp -= needed_exp;
        role.level += 1;
    }
    role.exp = if (role.level >= limit) 0 else @intCast(@min(total_exp, std.math.maxInt(i32)));
}

pub fn notifyItemBalances(conn: *@import("../Connection.zig"), alloc: mem.Alloc, io: std.Io, updates: []const pb.MapEntry(i32, i32)) !void {
    var items: std.ArrayList(pb.NormalItem) = .empty;
    for (updates) |entry| {
        try items.append(alloc.arena, .{ .Id = entry.key, .Count = entry.value, .ExpireTime = 0 });
    }
    try conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{ .NormalItemList = items, .NoTips = true });
}

fn upgradeSkill(
    alloc: mem.Alloc,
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
        // SkillLevel.SkillId is the destination level within the cost group.
        const row = for (assets.tables.skill_level.items) |entry| {
            if (entry.SkillLevelGroupId == skill.SkillLevelGroupId and entry.SkillId == level) break entry;
        } else return .ErrSkillInfoParamError;
        // Condition.json RoleBreach entries for the deployed data set.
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

    var staged = inventory.*;
    staged.info.normal_items = try alloc.gpa.dupe(InventoryInfo.NormalItem, inventory.info.normal_items);
    errdefer alloc.gpa.free(staged.info.normal_items);
    var balance = basic.*;
    var spent = false;
    try consumeCosts(&balance, &staged, alloc, &costs, updates, &spent);
    const inv_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory.player_id, InventoryInfo.data_path });
    const role_path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ inventory.player_id, role_id });
    const log = std.log.scoped(.role);
    errdefer comp_util.saveStruct(fs, inventory.info, inv_path, alloc.arena) catch |e| log.err("skill inventory rollback failed: {t}", .{e});
    try comp_util.saveStruct(fs, staged.info, inv_path, alloc.arena);
    errdefer if (spent) {
        RoleHelper.saveBasicInfo(fs, alloc.arena, basic) catch |e| log.err("skill balance rollback failed: {t}", .{e});
    };
    if (spent) try RoleHelper.saveBasicInfo(fs, alloc.arena, &balance);
    try setSkillLevel(role, alloc.gpa, skill_id, next);
    errdefer {
        setSkillLevel(role, alloc.gpa, skill_id, current) catch unreachable;
        comp_util.saveStruct(fs, role, role_path, alloc.arena) catch |e| log.err("skill role rollback failed: {t}", .{e});
    }
    try comp_util.saveStruct(fs, role, role_path, alloc.arena);
    alloc.gpa.free(inventory.info.normal_items);
    inventory.* = staged;
    basic.* = balance;
    return .Success;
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
    const result = try upgradeSkill(alloc, fs, assets, role, request.RoleId, request.SkillId, null, inventory, basic, &updates);
    if (result != .Success) {
        txn.respond(.{ .ErrorCode = result });
        return;
    }
    try notifyItemBalances(txn.conn, alloc, io, updates.items);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .SkillInfo = .{ .Key = request.SkillId, .Value = getSkillLevel(role, request.SkillId) },
    });
}

pub fn onPbUpLevelRoleRequest(
    txn: *Transaction(pb.PbUpLevelRoleRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    };
    const config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    };

    const limit = roleLevelLimit(assets, config, role.breakthrough);
    if (role.level >= limit) {
        txn.respond(.{
            .ErrorCode = .Success,
            .RoleId = request.RoleId,
            .Exp = role.exp,
            .Level = role.level,
        });
        return;
    }
    const limit_before = role.level;

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);

    const gained_exp = addExpItemCosts(assets, request.ItemList.items, &costs, alloc.gpa) catch {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    };
    if (gained_exp <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    }

    if (!canConsumeCosts(basic_comp, inventory_comp, &costs)) {
        txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
        return;
    }

    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    var basic_spent = false;
    consumeCosts(basic_comp, inventory_comp, alloc, &costs, &item_map, &basic_spent) catch {
        txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
        return;
    };
    try saveSkillConsumption(alloc, fs, inventory_comp, basic_comp, basic_spent);

    applyRoleExp(assets, config, role, gained_exp, limit);
    role.resetProperties(alloc.gpa, assets, request.RoleId) catch |err| {
        std.log.scoped(.role).err("failed to reset properties for role {d}: {t}", .{ request.RoleId, err });
    };
    saveRoleSync(alloc, fs, role_comp, request.RoleId);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });
    if (role.level > limit_before) {
        daily_progress.bump(.{
            .gpa = alloc.gpa,
            .arena = alloc.arena,
            .fs = fs,
            .player_id = role_comp.player_id,
        }, .role_levelup, 1);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .Exp = role.exp,
        .Level = role.level,
        .ItemMap = item_map,
    });
}

pub fn onRoleLevelUpViewRequest(
    txn: *Transaction(pb.RoleLevelUpViewRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.get(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);
    const gained_exp = addExpItemCosts(assets, request.ItemList.items, &costs, alloc.gpa) catch {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    var cost_list: std.ArrayList(pb.ArrayIntInt) = .empty;
    var iterator = costs.iterator();
    while (iterator.next()) |cost| {
        try cost_list.append(alloc.arena, .{ .Key = cost.key_ptr.*, .Value = cost.value_ptr.* });
    }

    const limit = roleLevelLimit(assets, config, role.breakthrough);
    var preview_level = role.level;
    var preview_exp: i64 = @as(i64, role.exp) + gained_exp;
    while (preview_level < limit) {
        const needed_exp = roleLevelExp(assets, config.LevelConsumeId, preview_level + 1);
        if (needed_exp <= 0 or preview_exp < needed_exp) break;
        preview_exp -= needed_exp;
        preview_level += 1;
    }
    if (preview_level >= limit) preview_exp = 0;

    txn.respond(.{
        .ErrorCode = .Success,
        .Level = preview_level,
        .Exp = @intCast(@min(preview_exp, std.math.maxInt(i32))),
        .AddExp = @intCast(gained_exp),
        .CostList = cost_list,
        .ItemList = cost_list,
    });
}

pub fn onPbOverRoleRequest(
    txn: *Transaction(pb.PbOverRoleRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.getPtr(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    };
    const config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
        return;
    };

    const current_limit = roleLevelLimit(assets, config, role.breakthrough);
    const next_breach_level = role.breakthrough + 1;
    const breach = roleBreachConfig(assets, config.BreachId, next_breach_level) orelse {
        txn.respond(.{
            .ErrorCode = .Success,
            .RoleId = request.RoleId,
            .Breakthrough = role.breakthrough,
        });
        return;
    };
    if (role.level < current_limit) {
        txn.respond(.{ .ErrorCode = .ErrRoleLevelNotEnough, .RoleId = request.RoleId });
        return;
    }
    if (!breachConditionSatisfied(assets, basic_comp, breach.ConditionId)) {
        txn.respond(.{ .ErrorCode = .ErrRoleConditionNoEnough, .RoleId = request.RoleId });
        return;
    }

    var costs: std.AutoHashMapUnmanaged(i32, i32) = .empty;
    defer costs.deinit(alloc.gpa);
    var iterator = breach.BreachConsume.map.iterator();
    while (iterator.next()) |cost| {
        const gop = try costs.getOrPut(alloc.gpa, cost.key_ptr.*);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* = std.math.add(i32, gop.value_ptr.*, cost.value_ptr.*) catch {
            txn.respond(.{ .ErrorCode = .RequestParamError, .RoleId = request.RoleId });
            return;
        };
    }

    if (!canConsumeCosts(basic_comp, inventory_comp, &costs)) {
        txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
        return;
    }

    var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    var basic_spent = false;
    consumeCosts(basic_comp, inventory_comp, alloc, &costs, &item_map, &basic_spent) catch {
        txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
        return;
    };
    try saveSkillConsumption(alloc, fs, inventory_comp, basic_comp, basic_spent);

    role.breakthrough = next_breach_level;
    role.resetProperties(alloc.gpa, assets, request.RoleId) catch |err| {
        std.log.scoped(.role).err("failed to reset properties for role {d}: {t}", .{ request.RoleId, err });
    };
    saveRoleSync(alloc, fs, role_comp, request.RoleId);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });

    txn.respond(.{
        .ErrorCode = .Success,
        .RoleId = request.RoleId,
        .Breakthrough = role.breakthrough,
    });
}

pub fn onRoleBreakThroughViewRequest(
    txn: *Transaction(pb.RoleBreakThroughViewRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    basic_comp: *PlayerBasicComponent,
) !void {
    const request = txn.message;
    const role = role_comp.role_map.get(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const config = assets.tables.role_info.getDataById(request.RoleId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    const current_limit = roleLevelLimit(assets, config, role.breakthrough);
    var cost_list: std.ArrayList(pb.ArrayIntInt) = .empty;
    var level_limit = current_limit;

    if (roleBreachConfig(assets, config.BreachId, role.breakthrough + 1)) |breach| {
        level_limit = breach.MaxLevel;
        var iterator = breach.BreachConsume.map.iterator();
        while (iterator.next()) |cost| {
            try cost_list.append(alloc.arena, .{ .Key = cost.key_ptr.*, .Value = cost.value_ptr.* });
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .LevelLimit = level_limit,
        .CostList = cost_list,
        .IsConditionFinish = role.level >= current_limit and
            breachConditionSatisfied(
                assets,
                basic_comp,
                if (roleBreachConfig(assets, config.BreachId, role.breakthrough + 1)) |breach| breach.ConditionId else 0,
            ),
    });
}

/// RoleBreach rows carry a ConditionId (504001..504007 = CheckOriginWorldLevel
/// >= 1..7). Nothing used to read it, so a role could breach straight past
/// its world-level gate. ConditionId 0 means no gate.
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

pub fn onRoleActivateSkillRequest(
    txn: *Transaction(pb.RoleActivateSkillRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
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
    if (costs.count() != 0) {
        var item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        var basic_spent = false;
        consumeCosts(basic_comp, inventory_comp, alloc, &costs, &item_map, &basic_spent) catch {
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough });
            return;
        };
        try saveSkillConsumption(alloc, fs, inventory_comp, basic_comp, basic_spent);
    }

    try setSkillNodeState(role, alloc.gpa, request.SkillNodeId, true, node.SkillId);
    if (node.SkillId != 0 and getSkillLevel(role, node.SkillId) == 0) {
        try setSkillLevel(role, alloc.gpa, node.SkillId, 1);
    }
    saveRoleSync(alloc, fs, role_comp, request.RoleId);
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
    try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, request.RoleId, io);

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

pub fn onRoleSkillLevelUpViewRequest(
    txn: *Transaction(pb.RoleSkillLevelUpViewRequest),
    assets: *const Assets,
) !void {
    if (assets.tables.skill.getDataById(txn.message.SkillId) == null) {
        txn.respond(.{ .ErrorCode = .ErrSkillInfoParamError });
        return;
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRoleSkillViewRequest(
    txn: *Transaction(pb.RoleSkillViewRequest),
    assets: *const Assets,
) !void {
    if (assets.tables.skill.getDataById(txn.message.SkillId) == null) {
        txn.respond(.{ .ErrorCode = .ErrSkillInfoParamError });
        return;
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .IsConditionFinish = true,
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
    const result = try upgradeSkill(alloc, fs, assets, role, request.RoleId, request.SkillId, request.TargetLevel, inventory, basic, &updates);
    if (result != .Success) {
        txn.respond(.{ .ErrorCode = result });
        return;
    }
    try notifyItemBalances(txn.conn, alloc, io, updates.items);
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
    // The client treats NoRoleVoiceDataSet as "nothing stored yet" and
    // uploads its local role-voice map; without this code the local map is
    // never uploaded because the client treats an empty success as in sync.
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
            // Main-role voice keys are the gender ids 0/1 sent by the client,
            // other entries use real role ids; keep them as-is.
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
    };

    txn.respond(.{ .ErrorCode = .Success });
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
    const updated_items = try consumeActivateItems(&inventory_comp.info, alloc.gpa, alloc.arena, chain);

    role.resonant_chain_group_index = @min(role.resonant_chain_group_index + 1, max_index);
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
                var buffs = try std.ArrayList(Events.BuffAdditionEntry).initCapacity(alloc.gpa, new_chain.BuffIds.len);
                defer buffs.deinit(alloc.gpa);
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
                    .buffs = try buffs.toOwnedSlice(alloc.gpa),
                });
            }
        }
    }

    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{ inventory_comp.player_id, InventoryInfo.data_path });
    try comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena);
    try txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
        .NormalItemList = updated_items,
        .NoTips = true,
    });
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
    role_comp: *PlayerRoleComponent,
    query: Scene.Query(&.{
        Scene.Entity,
        *Scene.Entity.ConfigComponent,
    }),
) !void {
    if (role_comp.role_map.getPtr(txn.message.RoleId)) |role| {
        const prev_skill_branch = role.skill_branch;

        if (assets.tables.skill_branch_buff.getDataById(prev_skill_branch)) |prev_branch_data| {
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
                for (prev_branch_data.Buffs) |buff_id| {
                    try events.enqueue(.buff_removal_by_id, .{
                        .entity = handle,
                        .buff_id = buff_id,
                    });
                }

                if (assets.tables.skill_branch_buff.getDataById(txn.message.SkillBranch)) |new_branch_data| {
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
                } else {
                    txn.respond(.{ .ErrorCode = .ErrSkillBranchNotValid });
                    return;
                }
            }
        } else {
            txn.respond(.{ .ErrorCode = .ErrSkillBranchNotValid });
            return;
        }

        role.*.skill_branch = txn.message.SkillBranch;
        try events.enqueue(.role_info_modified, .{ .role_id = txn.message.RoleId });
        try events.enqueue(.update_formations, .{});
    } else {
        txn.respond(.{ .ErrorCode = .ErrSkillBranchRoleValid });
        return;
    }

    txn.respond(.{ .ErrorCode = .Success });
}
