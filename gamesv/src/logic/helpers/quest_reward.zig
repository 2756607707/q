const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const file_util = @import("../../fs/file_util.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const comp_util = @import("../component/comp_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const RoleHelper = @import("role.zig");
const RoleStats = @import("role_stats.zig");
const player_level = @import("player_level.zig");
const EventQueue = @import("../EventQueue.zig");
const achievement = @import("achievement.zig");
const achievement_families = @import("achievement_families.zig");
const world_reward = @import("world_reward.zig");

const FileSystem = @import("common").FileSystem;
const log = std.log.scoped(.quest_reward);

pub const PendingRole = struct {
    id: i32,
    info: RoleInfo,
};

pub const PendingWeapon = struct {
    incr_id: i32,
    item: WeaponItem,
};

pub const Outcome = struct {
    updates: std.ArrayList(pb.NormalItem) = .empty,
    adds: std.ArrayList(pb.NormalItem) = .empty,
    weapons: std.ArrayList(pb.WeaponItem) = .empty,
    new_roles: std.ArrayList(i32) = .empty,
    staged: bool = false,
    pending_roles: std.ArrayList(PendingRole) = .empty,
    pending_weapons: std.ArrayList(PendingWeapon) = .empty,
    progress: std.ArrayList(pb.NormalItem) = .empty,
    mutated: bool = false,
    basic_mutated: bool = false,
    exp_changed: bool = false,
    world_changed: bool = false,

    pub fn deinitPending(out: *Outcome, gpa: std.mem.Allocator) void {
        for (out.pending_roles.items) |role| role.info.deinit(gpa);
        out.pending_roles.items.len = 0;
        out.pending_weapons.items.len = 0;
    }
};

pub const Stage = struct {
    inv: PlayerInventoryComponent,
    basic: PlayerBasicComponent,
    out: Outcome = .{ .staged = true },
    inv_owned_items: bool = false,
};

fn addCurrency(basic_comp: *PlayerBasicComponent, item_id: i32, count: i32) bool {
    switch (item_id) {
        1 => basic_comp.info.attributes.exp = basic_comp.info.attributes.exp +| count,
        2 => basic_comp.info.attributes.coin = basic_comp.info.attributes.coin +| count,
        3 => basic_comp.info.attributes.cash_coin = basic_comp.info.attributes.cash_coin +| count,
        4 => basic_comp.info.attributes.rare_coin = basic_comp.info.attributes.rare_coin +| count,
        else => return false,
    }
    return true;
}

// Role unlocks have their own equipment and roster writes. None of the
// shipped 4.0 story payouts contains a role. Keep that separate path intact.
pub fn includesRole(assets: *const Assets, id: i32) bool {
    const package = assets.tables.drop_package.getDataById(id) orelse return false;
    var it = package.DropPreview.map.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* > 0 and assets.tables.role_info.getDataById(entry.key_ptr.*) != null) return true;
    }
    return false;
}

pub fn initStaged(
    gpa: std.mem.Allocator,
    invent: *const PlayerInventoryComponent,
    basic: *const PlayerBasicComponent,
) !Stage {
    var stage: Stage = .{
        .inv = invent.*,
        .basic = basic.*,
        .out = .{ .staged = true },
    };
    if (invent.info.normal_items.len != 0) {
        stage.inv.info.normal_items = try gpa.dupe(InventoryInfo.NormalItem, invent.info.normal_items);
        stage.inv_owned_items = true;
    } else {
        stage.inv.info.normal_items = &.{};
    }
    return stage;
}

pub fn deinitStage(stage: *Stage, gpa: std.mem.Allocator) void {
    if (stage.inv_owned_items) {
        gpa.free(stage.inv.info.normal_items);
        stage.inv_owned_items = false;
    }
    stage.out.deinitPending(gpa);
}

fn hasPendingRole(out: *const Outcome, role_id: i32) bool {
    for (out.pending_roles.items) |role| {
        if (role.id == role_id) return true;
    }
    return false;
}

fn ownedWeaponForRole(
    out: *const Outcome,
    weapon_comp: *const PlayerWeaponComponent,
    role_id: i32,
) ?i32 {
    var iterator = weapon_comp.weapon_map.iterator();
    while (iterator.next()) |kv| {
        if (kv.value_ptr.role_id == null or kv.value_ptr.role_id.? != role_id) continue;
        return kv.key_ptr.*;
    }
    for (out.pending_weapons.items) |pending| {
        if (pending.item.role_id == null or pending.item.role_id.? != role_id) continue;
        return pending.incr_id;
    }
    return null;
}

pub fn grantTracked(
    alloc: mem.Alloc, fs: *FileSystem, assets: *const Assets, events: *EventQueue,
    inv: *PlayerInventoryComponent, basic: *PlayerBasicComponent, roles: *PlayerRoleComponent,
    weapons: *PlayerWeaponComponent, ledger: *PlayerQuestComponent, quest_id: i32, reward_id: i32,
) !Outcome {
    const uid = ledger.player_id;
    if (uid != inv.player_id or uid != basic.player_id or uid != weapons.player_id) return error.PlayerMismatch;
    var stage = try initStaged(alloc.gpa, inv, basic);
    defer deinitStage(&stage, alloc.gpa);

    if (!try grantStaged(alloc, fs, assets, events, roles, weapons, &stage, reward_id))
        return error.EmptyQuestReward;

    var next_ledger = ledger.info;
    var new_rewarded: []i32 = &.{};
    var ledger_committed = false;
    var ledger_allocated = false;
    defer if (ledger_allocated and !ledger_committed) alloc.gpa.free(new_rewarded);
    if (!ledger.info.hasRewarded(quest_id)) {
        new_rewarded = try alloc.gpa.alloc(i32, ledger.info.rewarded.len + 1);
        ledger_allocated = true;
        @memcpy(new_rewarded[0..ledger.info.rewarded.len], ledger.info.rewarded);
        new_rewarded[ledger.info.rewarded.len] = quest_id;
        next_ledger.rewarded = new_rewarded;
    }
    const ledger_save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ uid, ledger.data_path }),
        .content = try file_util.serializeZon(alloc.arena, next_ledger),
    };
    try commitStage(alloc, fs, assets, events, inv, basic, roles, weapons, &stage, &.{ledger_save});
    if (ledger_allocated) {
        if (ledger.info.rewarded.len != 0) alloc.gpa.free(ledger.info.rewarded);
        ledger.info.rewarded = new_rewarded;
        ledger_committed = true;
    }
    return stage.out;
}

pub fn grantStaged(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    stage: *Stage,
    reward_id: i32,
) !bool {
    return grant(
        alloc,
        fs,
        assets,
        events,
        &stage.inv,
        &stage.basic,
        role_comp,
        weapon_comp,
        reward_id,
        &stage.out,
    );
}

pub fn grantStagedItem(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    stage: *Stage,
    item_id: i32,
    count: i32,
) !void {
    try grantItem(
        alloc,
        fs,
        assets,
        events,
        &stage.inv,
        &stage.basic,
        role_comp,
        weapon_comp,
        item_id,
        count,
        &stage.out,
    );
}

pub fn commitStage(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    inv: *PlayerInventoryComponent,
    basic: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    stage: *Stage,
    extra_saves: []const FileSystem.Save,
) !void {
    const uid = inv.player_id;
    if (uid != basic.player_id or uid != role_comp.player_id or uid != weapon_comp.player_id)
        return error.PlayerMismatch;
    const out = &stage.out;

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    if (out.mutated) {
        try saves.append(alloc.arena, .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ uid, InventoryInfo.data_path }),
            .content = try file_util.serializeZon(alloc.arena, stage.inv.info),
        });
        if (out.basic_mutated) try saves.append(alloc.arena, .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{uid}),
            .content = try file_util.serializeZon(alloc.arena, stage.basic.info),
        });
    }
    for (out.pending_roles.items) |role| {
        try saves.append(alloc.arena, .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/role/{d}", .{ uid, role.id }),
            .content = try file_util.serializeZon(alloc.arena, role.info),
        });
    }
    for (out.pending_weapons.items) |weapon| {
        try saves.append(alloc.arena, .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/weapon/{d}", .{ uid, weapon.incr_id }),
            .content = try file_util.serializeZon(alloc.arena, weapon.item),
        });
    }
    if (out.progress.items.len != 0 or out.pending_roles.items.len != 0) {
        var updates: std.ArrayList(achievement.SilentUpdate) = .empty;
        for (out.progress.items) |item| {
            if (item.Count <= 0) continue;
            const pairs = achievement_families.itemAchievements(item.Id);
            for (pairs) |pair| try updates.append(alloc.arena, .{
                .id = pair.achievement_id,
                .value = item.Count,
            });
        }
        if (out.pending_roles.items.len != 0) {
            const role_count: i32 = @intCast(role_comp.role_map.count() + out.pending_roles.items.len);
            for (achievement_families.roleCountIds()) |id| try updates.append(alloc.arena, .{
                .id = id,
                .value = role_count,
                .absolute = true,
            });
        }
        if (updates.items.len != 0) {
            if (try achievement.stageSilentUpdates(
                alloc.gpa,
                fs,
                assets,
                uid,
                updates.items,
                alloc.arena,
            )) |save| try saves.append(alloc.arena, save);
        }
    }
    try saves.appendSlice(alloc.arena, extra_saves);
    if (saves.items.len == 0) return;

    if (out.pending_roles.items.len != 0)
        try role_comp.role_map.ensureUnusedCapacity(alloc.gpa, out.pending_roles.items.len);
    if (out.pending_weapons.items.len != 0)
        try weapon_comp.weapon_map.ensureUnusedCapacity(alloc.gpa, out.pending_weapons.items.len);

    try fs.writeRewards(saves.items);

    if (out.mutated) {
        const old_items = inv.info.normal_items;
        inv.info = stage.inv.info;
        stage.inv.info.normal_items = &.{};
        stage.inv_owned_items = false;
        if (old_items.len != 0) alloc.gpa.free(old_items);
        if (out.basic_mutated) basic.info.attributes = stage.basic.info.attributes;
    }
    for (out.pending_roles.items) |role| {
        role_comp.role_map.putAssumeCapacity(role.id, role.info);
        events.enqueue(.role_info_modified, .{ .role_id = role.id }) catch |err| {
            log.err("failed to enqueue role event for {d}: {t}", .{ role.id, err });
        };
    }
    for (out.pending_weapons.items) |weapon| {
        weapon_comp.weapon_map.putAssumeCapacity(weapon.incr_id, weapon.item);
    }
    out.pending_roles.items.len = 0;
    out.pending_weapons.items.len = 0;
}

pub fn grant(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    reward_id: i32,
    out: *Outcome,
) !bool {
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return false;

    var granted = false;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        granted = true;
        out.mutated = true;
        try grantItem(alloc, fs, assets, events, inventory_comp, basic_comp, role_comp, weapon_comp, item_id, count, out);
    }
    if (!granted) {
        // Authored packages with an empty preview still owe their band fallback;
        // without it a quest turn-in handed out nothing.
        for (world_reward.emptyPackageFallback(reward_id)) |item| {
            granted = true;
            out.mutated = true;
            try grantItem(alloc, fs, assets, events, inventory_comp, basic_comp, role_comp, weapon_comp, item.id, item.count, out);
        }
    }
    return granted;
}

pub fn grantItem(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    events: *EventQueue,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    item_id: i32,
    count: i32,
    out: *Outcome,
) !void {
    if (item_id <= 0 or count <= 0) return;
    out.mutated = true;
    // Ids 1..4 are wallet currencies; they live in basic_info, not inventory.
    if (addCurrency(basic_comp, item_id, count)) {
        out.basic_mutated = true;
        if (item_id == 1) {
            out.exp_changed = true;
            const old_world = basic_comp.info.attributes.cur_world_level;
            const old_origin_world = basic_comp.info.attributes.origin_world_level;
            _ = player_level.applyExp(assets, basic_comp);
            if (basic_comp.info.attributes.cur_world_level != old_world or
                basic_comp.info.attributes.origin_world_level != old_origin_world) out.world_changed = true;
        }
        try out.adds.append(alloc.arena, .{ .Id = item_id, .Count = count, .ExpireTime = 0 });
        return;
    }

    if (assets.tables.role_info.getDataById(item_id)) |role_config| {
        if (role_comp.role_map.get(item_id) != null or hasPendingRole(out, item_id)) {
            var iterator = role_config.SpilloverItem.map.iterator();
            while (iterator.next()) |entry| {
                const spill_id = entry.key_ptr.*;
                const spill_count = entry.value_ptr.*;
                if (spill_count <= 0) continue;
                try addNormalItem(out, &inventory_comp.info, alloc.gpa, alloc.arena, spill_id, spill_count);
            }
            return;
        }

        if (out.staged) {
            var role = try RoleInfo.createDefault(alloc.gpa, assets, item_id);
            errdefer role.deinit(alloc.gpa);
            if (ownedWeaponForRole(out, weapon_comp, item_id)) |incr_id| {
                role.weapon = incr_id;
            } else {
                const weapon_incr = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
                const weapon: WeaponItem = .{
                    .id = role_config.InitWeaponItemId,
                    .func_value = WeaponItem.defaultFuncValue(assets, role_config.InitWeaponItemId),
                    .role_id = item_id,
                };
                try out.pending_weapons.append(alloc.arena, .{ .incr_id = weapon_incr, .item = weapon });
                role.weapon = weapon_incr;
            }
            try out.pending_roles.append(alloc.arena, .{ .id = item_id, .info = role });
            try out.new_roles.append(alloc.arena, item_id);
            return;
        }

        var role = try RoleInfo.createDefault(alloc.gpa, assets, item_id);
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/role/{}", .{ role_comp.player_id, item_id });
        comp_util.saveStruct(fs, role, path, alloc.arena) catch |err| {
            role.deinit(alloc.gpa);
            return err;
        };
        role_comp.role_map.put(alloc.gpa, item_id, role) catch |err| {
            role.deinit(alloc.gpa);
            return err;
        };
        _ = RoleHelper.ensureRoleWeapon(alloc, fs, assets, role_comp, weapon_comp, item_id) catch |err| {
            log.err("failed to create default weapon for role {d}: {t}", .{ item_id, err });
        };
        try events.enqueue(.role_info_modified, .{ .role_id = item_id });
        try out.new_roles.append(alloc.arena, item_id);
        return;
    }

    if (assets.tables.weapon_conf.getDataById(item_id) != null) {
        if (count > 1000) return error.UnsupportedWeaponBatch;
        if (out.staged) {
            var i: i32 = 0;
            while (i < count) : (i += 1) {
                const incr_id = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
                if (weapon_comp.weapon_map.contains(incr_id)) return error.DuplicateWeaponId;
                for (out.pending_weapons.items) |pending| {
                    if (pending.incr_id == incr_id) return error.DuplicateWeaponId;
                }
                const weapon: WeaponItem = .{
                    .id = item_id,
                    .func_value = WeaponItem.defaultFuncValue(assets, item_id),
                };
                try out.pending_weapons.append(alloc.arena, .{ .incr_id = incr_id, .item = weapon });
                try out.weapons.append(alloc.arena, weapon.toProto(incr_id));
            }
            return;
        }
        var i: i32 = 0;
        while (i < count) : (i += 1) {
            const incr_id = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
            const weapon: WeaponItem = .{
                .id = item_id,
                .func_value = WeaponItem.defaultFuncValue(assets, item_id),
            };
            try weapon_comp.weapon_map.put(alloc.gpa, incr_id, weapon);
            const path = try std.fmt.allocPrint(alloc.arena, "player/{}/weapon/{}", .{ weapon_comp.player_id, incr_id });
            try comp_util.saveStruct(fs, weapon, path, alloc.arena);
            try out.weapons.append(alloc.arena, weapon.toProto(incr_id));
        }
        return;
    }

    try addNormalItem(out, &inventory_comp.info, alloc.gpa, alloc.arena, item_id, count);
    if (out.staged) {
        try out.progress.append(alloc.arena, .{ .Id = item_id, .Count = count });
    }
}

fn addNormalItem(
    out: *Outcome,
    info: *InventoryInfo,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    item_id: i32,
    count: i32,
) !void {
    if (count <= 0) return;
    const was_present = info.normalItemCount(item_id) > 0;
    try InventoryInfo.addNormalItem(info, gpa, item_id, count);
    const total = info.normalItemCount(item_id);

    // The same item can appear twice in one package; merge the notification.
    for (out.adds.items) |*item| {
        if (item.Id == item_id) {
            item.Count = total;
            return;
        }
    }
    if (was_present) {
        for (out.updates.items) |*item| {
            if (item.Id == item_id) {
                item.Count = total;
                return;
            }
        }
        try out.updates.append(arena, .{ .Id = item_id, .Count = total, .ExpireTime = 0 });
    } else {
        try out.adds.append(arena, .{ .Id = item_id, .Count = total, .ExpireTime = 0 });
    }
}

pub fn pushOutcome(
    out: *Outcome,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    basic_comp: *const PlayerBasicComponent,
) !void {
    if (out.updates.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = out.updates,
            .NoTips = false,
        }) catch |err| log.err("failed to push item update notify: {t}", .{err});
    }
    if (out.adds.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = out.adds,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log.err("failed to push item add notify: {t}", .{err});
    }
    if (out.weapons.items.len != 0) {
        conn.push(alloc.gpa, io, pb.WeaponItemAddNotify{
            .WeaponItemList = out.weapons,
            .AddFromRole = false,
            .Reason = 0,
        }) catch |err| log.err("failed to push weapon notify: {t}", .{err});
    }
    if (out.exp_changed) {
        player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, out.world_changed) catch |err|
            log.err("failed to push attributes after reward: {t}", .{err});
    }
}

pub fn pushNewRoles(
    alloc: mem.Alloc,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    new_roles: []const i32,
) void {
    if (new_roles.len == 0) return;
    var role_list: std.ArrayList(pb.RoleInfo) = .empty;
    for (new_roles) |role_id| {
        const role_info = role_comp.role_map.getPtr(role_id) orelse continue;
        const role_pb = RoleStats.toClientRoleInfo(
            alloc.gpa,
            alloc.arena,
            assets,
            role_comp,
            role_id,
            role_info,
            weapon_comp,
            echo_comp,
        ) catch |err| {
            log.err("failed to build role {d} notify after reward: {t}", .{ role_id, err });
            continue;
        };
        role_list.append(alloc.arena, role_pb) catch |err| {
            log.err("failed to append role {d} notify after reward: {t}", .{ role_id, err });
            continue;
        };
    }
    if (role_list.items.len == 0) return;
    conn.push(alloc.gpa, io, pb.PbGetRoleListNotify{ .RoleList = role_list }) catch |err|
        log.err("failed to push new role notify after reward: {t}", .{err});
}

pub fn saveInventory(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerInventoryComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ comp.player_id, InventoryInfo.data_path });
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}

pub fn saveBasic(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerBasicComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{comp.player_id});
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}
