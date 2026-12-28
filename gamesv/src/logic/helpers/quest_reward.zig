const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const comp_util = @import("../component/comp_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const special_item_incr = @import("../../fs/special_item_incr.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const RoleHelper = @import("role.zig");
const player_level = @import("player_level.zig");
const EventQueue = @import("../EventQueue.zig");
const achievement = @import("achievement.zig");
const achievement_families = @import("achievement_families.zig");
const world_reward = @import("world_reward.zig");

const FileSystem = @import("common").FileSystem;
const log = std.log.scoped(.quest_reward);

pub const Outcome = struct {
    updates: std.ArrayList(pb.NormalItem) = .empty,
    adds: std.ArrayList(pb.NormalItem) = .empty,
    weapons: std.ArrayList(pb.WeaponItem) = .empty,
    new_roles: std.ArrayList(i32) = .empty,
    mutated: bool = false,
    basic_mutated: bool = false,
    exp_changed: bool = false,
    world_changed: bool = false,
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
        if (role_comp.role_map.get(item_id) != null) {
            var iterator = role_config.SpilloverItem.map.iterator();
            while (iterator.next()) |entry| {
                const spill_id = entry.key_ptr.*;
                const spill_count = entry.value_ptr.*;
                if (spill_count <= 0) continue;
                try addNormalItem(out, &inventory_comp.info, alloc.gpa, alloc.arena, spill_id, spill_count);
            }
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
        reportRoleCountAchievements(alloc, fs, assets, role_comp, basic_comp);
        try out.new_roles.append(alloc.arena, item_id);
        return;
    }

    if (assets.tables.weapon_conf.getDataById(item_id) != null) {
        const incr_id = try special_item_incr.next(alloc.gpa, fs, weapon_comp.player_id);
        const weapon: WeaponItem = .{
            .id = item_id,
            .func_value = WeaponItem.defaultFuncValue(assets, item_id),
        };
        try weapon_comp.weapon_map.put(alloc.gpa, incr_id, weapon);
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/weapon/{}", .{ weapon_comp.player_id, incr_id });
        try comp_util.saveStruct(fs, weapon, path, alloc.arena);
        try out.weapons.append(alloc.arena, weapon.toProto(incr_id));
        return;
    }

    try addNormalItem(out, &inventory_comp.info, alloc.gpa, alloc.arena, item_id, count);
    reportItemAchievements(alloc, fs, assets, basic_comp, item_id, count);
}

fn reportItemAchievements(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    item_id: i32,
    count: i32,
) void {
    const pairs = achievement_families.itemAchievements(item_id);
    if (pairs.len == 0 or count <= 0) return;
    var ids: std.ArrayList(i32) = .empty;
    defer ids.deinit(alloc.gpa);
    for (pairs) |pair| ids.append(alloc.gpa, pair.achievement_id) catch return;
    achievement.advanceSilent(alloc.gpa, fs, assets, basic_comp.player_id, ids.items, count);
}

fn reportRoleCountAchievements(
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    role_comp: *PlayerRoleComponent,
    basic_comp: *PlayerBasicComponent,
) void {
    achievement.setAbsoluteSilent(
        alloc.gpa,
        fs,
        assets,
        basic_comp.player_id,
        achievement_families.roleCountIds(),
        @intCast(role_comp.role_map.count()),
    );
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
        try conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = out.updates,
            .NoTips = false,
        });
    }
    if (out.adds.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = out.adds,
            .NoTips = false,
            .Reason = 0,
        });
    }
    if (out.weapons.items.len != 0) {
        try conn.push(alloc.gpa, io, pb.WeaponItemAddNotify{
            .WeaponItemList = out.weapons,
            .AddFromRole = false,
            .Reason = 0,
        });
    }
    if (out.exp_changed) {
        try player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, out.world_changed);
    }
}

pub fn saveInventory(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerInventoryComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ comp.player_id, InventoryInfo.data_path });
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}

pub fn saveBasic(alloc: mem.Alloc, fs: *FileSystem, comp: *PlayerBasicComponent) !void {
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{comp.player_id});
    try comp_util.saveStruct(fs, comp.info, path, alloc.arena);
}
