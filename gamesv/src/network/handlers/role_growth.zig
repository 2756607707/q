const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const EventQueue = @import("../../logic/EventQueue.zig");
const PlayerRoleComponent = @import("../../logic/component/player/PlayerRoleComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const Scene = @import("../../logic/Scene.zig");
const RoleAttributeSync = @import("../helpers/role_attribute_sync.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const item_txn = @import("../../logic/helpers/item_txn.zig");
const log_capture = @import("../../log_capture.zig");

// 4.0 keeps PbUpLevelRole / PbOverRole / RoleLevelUpView / RoleBreakThroughView
// with the same shapes as 3.8, but the upstream server had no handler for any
// of them, so an awaited call never settled. These are the 3.8 implementations
// against 4.0's tables (role_exp_item / role_level_consume / role_breach all
// present with identical schemas).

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

fn consumeCosts(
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

pub fn onPbUpLevelRoleRequest(
    txn: *Transaction(pb.PbUpLevelRoleRequest),
    events: *EventQueue,
    alloc: mem.Alloc,
    io: std.Io,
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
    const level_before = role.level;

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

    var consumes: std.ArrayList(item_txn.Item) = .empty;
    {
        var cost_iterator = costs.iterator();
        while (cost_iterator.next()) |cost| {
            if (cost.value_ptr.* <= 0) continue;
            try consumes.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
        }
    }

    var staged = role.*;
    staged.base_prop = try alloc.gpa.dupe(i32, role.base_prop);
    var staged_owned = true;
    defer if (staged_owned) alloc.gpa.free(staged.base_prop);

    applyRoleExp(assets, config, &staged, gained_exp, limit);
    staged.resetProperties(alloc.gpa, assets, request.RoleId) catch |err| {
        log_capture.err(.role, "failed to reset properties for role {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RoleId = request.RoleId });
        return;
    };

    const role_save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ role_comp.player_id, request.RoleId }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };
    const extra_saves = [_]FileSystem.Save{role_save};
    const result = item_txn.transact(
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
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
            return;
        }
        log_capture.err(.role, "failed to commit role level up for {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RoleId = request.RoleId });
        return;
    };

    alloc.gpa.free(role.base_prop);
    role.* = staged;
    staged_owned = false;

    try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, request.RoleId, io);
    try events.enqueue(.role_info_modified, .{ .role_id = request.RoleId });
    if (role.level > level_before) {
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
        .ItemMap = result.item_map,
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
    io: std.Io,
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

    var consumes: std.ArrayList(item_txn.Item) = .empty;
    {
        var cost_iterator = costs.iterator();
        while (cost_iterator.next()) |cost| {
            if (cost.value_ptr.* <= 0) continue;
            try consumes.append(alloc.arena, .{ .id = cost.key_ptr.*, .count = cost.value_ptr.* });
        }
    }

    var staged = role.*;
    staged.base_prop = try alloc.gpa.dupe(i32, role.base_prop);
    var staged_owned = true;
    defer if (staged_owned) alloc.gpa.free(staged.base_prop);

    staged.breakthrough = next_breach_level;
    staged.resetProperties(alloc.gpa, assets, request.RoleId) catch |err| {
        log_capture.err(.role, "failed to reset properties for role {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RoleId = request.RoleId });
        return;
    };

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
            txn.respond(.{ .ErrorCode = .ErrConsumeNotEnough, .RoleId = request.RoleId });
            return;
        }
        log_capture.err(.role, "failed to commit role breakthrough for {d}: {t}", .{ request.RoleId, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RoleId = request.RoleId });
        return;
    };

    alloc.gpa.free(role.base_prop);
    role.* = staged;
    staged_owned = false;

    try RoleAttributeSync.refreshRole(txn, alloc, fs, scene, assets, role_comp, weapon_comp, echo_comp, stat_query, request.RoleId, io);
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
