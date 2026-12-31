const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const player_level = @import("player_level.zig");
const file_util = @import("../../fs/file_util.zig");
const comp_util = @import("../component/comp_util.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.reward);

pub const Item = struct {
    id: i32,
    count: i32,
};

/// HD-01: a zero DropPreview count means "this item drops, quantity depends on
/// world level / probability". Ids outside ItemInfo/weapon tables are preview
/// pseudo ids and stay skipped so unknown ids never enter the inventory.
pub fn isValidDropItem(assets: *const Assets, item_id: i32) bool {
    if (item_id <= 0) return false;
    if (item_id <= 4) return true;
    if (assets.tables.item_info.getDataById(item_id) != null) return true;
    if (assets.tables.weapon_conf.getDataById(item_id) != null) return true;
    return false;
}

/// A package preview may name a RoleInfo id (9005 -> 1305, 5020301 -> 1303,
/// 5220101/5220803 -> 1308, 4702/5102, the trial trio in 45130). That is an
/// unlock, not an inventory item: the client resolves inventory rows through
/// ItemInfo only, so pushing 1305 as a normal item renders nothing in the
/// bag and the role never enters the roster. Role-aware paths (quest_reward's
/// grantItem, simple_activity_bundle's claimRoleGive) handle those ids; the
/// item resolvers must skip them.
pub fn isRoleUnlockPreview(assets: *const Assets, item_id: i32) bool {
    if (item_id <= 0) return false;
    return assets.tables.role_info.getDataById(item_id) != null;
}

pub fn resolveZeroCountItem(item_id: i32, world_level: i32) i32 {
    const wl: i32 = if (world_level > 0) world_level else 1;
    return switch (item_id) {
        1 => 10 * wl,
        2 => 500 * wl,
        3 => 5,
        19 => 2,
        else => if (item_id >= 41000000 and item_id <= 44000000) 1 else 1,
    };
}

fn restoreAttributes(attrs: anytype, before: @TypeOf(attrs.*)) void {
    inline for (std.meta.fields(@TypeOf(attrs.*))) |field| {
        if (@hasField(@TypeOf(before), field.name)) @field(attrs, field.name) = @field(before, field.name);
    }
}

fn snapshotCounts(
    arena: std.mem.Allocator,
    info: *InventoryInfo,
    ids: []const Item,
) ![]const i32 {
    const before = try arena.alloc(i32, ids.len);
    for (ids, 0..) |item, i| before[i] = info.normalItemCount(item.id);
    return before;
}

fn restoreCounts(info: *InventoryInfo, gpa: std.mem.Allocator, ids: []const Item, before: []const i32) void {
    for (ids, 0..) |item, i| {
        // An item that did not exist before must be removed entirely, not
        // zeroed: a zero-count row would keep bloating the save and every later
        // itemCount scan. removeNormalItem gives its slice back to gpa; every
        // other arena allocation in the helper does the same, and the arena
        // resets after each request.
        if (before[i] == 0) {
            _ = InventoryInfo.removeNormalItem(info, gpa, item.id) catch {};
            continue;
        }
        for (info.normal_items) |*entry| {
            if (entry.id == item.id) entry.count = before[i];
        }
    }
}

/// Resolves a reward/drop id into item entries from DropPreview. A zero
/// preview count is materialized through `resolveZeroCountItem`; preview
/// pseudo ids that are neither ItemInfo nor weapon rows are skipped.
pub fn resolveReward(
    assets: *const Assets,
    reward_id: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    return resolveRewardAtWorldLevel(assets, reward_id, 1, items, arena);
}

pub fn resolveRewardAtWorldLevel(
    assets: *const Assets,
    reward_id: i32,
    world_level: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    if (reward_id == 0) return;

    const package = assets.tables.drop_package.getDataById(reward_id) orelse return;

    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const id = entry.key_ptr.*;
        if (id <= 0) continue;
        if (isRoleUnlockPreview(assets, id)) continue;
        const raw = entry.value_ptr.*;
        if (raw > 0) {
            try items.append(arena, .{ .id = id, .count = raw });
        } else if (isValidDropItem(assets, id)) {
            try items.append(arena, .{ .id = id, .count = resolveZeroCountItem(id, world_level) });
        }
    }
}

// Callers that must report an exact outcome (one-time claims) cannot treat
// "the package resolved to nothing" as a success: the claim bit would be spent
// for zero items. resolveReward stays best-effort; this asks the question.
pub fn hasResolvableItems(assets: *const Assets, reward_id: i32) bool {
    if (reward_id == 0) return false;
    const package = assets.tables.drop_package.getDataById(reward_id) orelse return false;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const id = entry.key_ptr.*;
        if (id <= 0) continue;
        // A role unlock still counts as resolvable: the role-aware paths
        // (quest_reward.grantItem, claimRoleGive) pay it, only the item list
        // skips it. A pure role pack (9005 -> 1305) must not read as empty,
        // or every "does this package pay anything" gate would reject it.
        if (entry.value_ptr.* > 0 or isValidDropItem(assets, id)) return true;
    }
    return false;
} // end hasResolvableItems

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

pub fn grantReward(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
) !void {
    var items: std.ArrayList(Item) = .empty;
    try resolveRewardAtWorldLevel(
        assets,
        reward_id,
        basic_comp.info.attributes.cur_world_level,
        &items,
        alloc.arena,
    );
    if (items.items.len == 0) {
        log.warn("reward {d} resolved to no items", .{reward_id});
        return;
    }

    return grantItems(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id, items.items, null);
}

pub fn grantItems(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    reward_id: i32,
    items: []const Item,
    claim: ?FileSystem.Save,
) !void {
    if (basic_comp.player_id != inventory_comp.player_id) return error.PlayerMismatch;
    var added_items: std.ArrayList(pb.NormalItem) = .empty;
    var updated_items: std.ArrayList(pb.NormalItem) = .empty;
    const attrs_before = basic_comp.info.attributes;
    const counts_before = try snapshotCounts(alloc.arena, &inventory_comp.info, items);
    var persisted = false;
    defer if (!persisted) {
        restoreCounts(&inventory_comp.info, alloc.gpa, items, counts_before);
        restoreAttributes(&basic_comp.info.attributes, attrs_before);
    };
    var basic_changed = false;
    var inventory_changed = false;
    var exp_changed = false;
    const old_world = basic_comp.info.attributes.cur_world_level;
    const old_origin_world = basic_comp.info.attributes.origin_world_level;

    for (items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;

        if (addCurrency(basic_comp, item.id, item.count)) {
            basic_changed = true;
            if (item.id == 1) exp_changed = true;
            try added_items.append(alloc.arena, .{
                .Id = item.id,
                .Count = item.count,
                .ExpireTime = 0,
            });
            continue;
        }

        const old_count = inventory_comp.info.normalItemCount(item.id);
        try InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item.id, item.count);
        inventory_changed = true;
        const notify = pb.NormalItem{
            .Id = item.id,
            .Count = inventory_comp.info.normalItemCount(item.id),
            .ExpireTime = 0,
        };
        if (old_count == 0) {
            try added_items.append(alloc.arena, notify);
        } else {
            try updated_items.append(alloc.arena, notify);
        }
    }

    if (exp_changed) _ = player_level.applyExp(assets, basic_comp);
    const world_changed = basic_comp.info.attributes.cur_world_level != old_world or
        basic_comp.info.attributes.origin_world_level != old_origin_world;

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    if (basic_changed) try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{basic_comp.player_id}),
        .content = try file_util.serializeZon(alloc.arena, basic_comp.info),
    });
    if (inventory_changed) try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory_comp.player_id, InventoryInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, inventory_comp.info),
    });
    if (saves.items.len == 0) return error.EmptyReward;
    if (claim) |save| try saves.append(alloc.arena, save);
    try fs.writeRewards(saves.items);
    persisted = true;

    if (added_items.items.len != 0) {
        // Notifies come after the save, so a failed push must not be reported
        // as a failed payment: the caller would roll its claim back and pay
        // again on retry. The next full inventory push re-syncs the client.
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = added_items,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log_capture.err(.reward, "failed to push item add notify after reward {d}: {t}", .{ reward_id, err });
    }
    if (updated_items.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = updated_items,
            .NoTips = false,
        }) catch |err| log_capture.err(.reward, "failed to push item update notify after reward {d}: {t}", .{ reward_id, err });
    }
    if (exp_changed) {
        player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, world_changed) catch |err|
            log_capture.err(.reward, "failed to push attributes after reward {d}: {t}", .{ reward_id, err });
    }

    log.info("granted reward {d} ({d} added, {d} updated)", .{
        reward_id,
        added_items.items.len,
        updated_items.items.len,
    });
}

pub fn grantItem(
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    alloc: mem.Alloc,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    item_id: i32,
    count: i32,
) !void {
    if (item_id <= 0 or count <= 0) return;

    var list: std.ArrayList(pb.NormalItem) = .empty;

    const attrs_before = basic_comp.info.attributes;

    if (addCurrency(basic_comp, item_id, count)) {
        var world_changed = false;
        if (item_id == 1) {
            const old_world = basic_comp.info.attributes.cur_world_level;
            const old_origin_world = basic_comp.info.attributes.origin_world_level;
            _ = player_level.applyExp(assets, basic_comp);
            world_changed = basic_comp.info.attributes.cur_world_level != old_world or
                basic_comp.info.attributes.origin_world_level != old_origin_world;
        }
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
        comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena) catch |err| {
            restoreAttributes(&basic_comp.info.attributes, attrs_before);
            log.err("failed to save basic info after item grant: {t}", .{err});
            return err;
        };
        try list.append(alloc.arena, .{ .Id = item_id, .Count = count, .ExpireTime = 0 });
        // As in grantReward: these run after the save, so their failure must
        // not read as a failed payment.
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = list,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log.err("failed to push item add notify after granting {d}: {t}", .{ item_id, err });
        if (item_id == 1) {
            player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, world_changed) catch |err|
                log.err("failed to push attributes after granting exp: {t}", .{err});
        }
        return;
    }

    const old_count = inventory_comp.info.normalItemCount(item_id);
    // A failing allocation here must not leave the previously-credited
    // currency behind as a half payment.
    InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item_id, count) catch |err| {
        restoreAttributes(&basic_comp.info.attributes, attrs_before);
        return err;
    };
    const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    });
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        restoreAttributes(&basic_comp.info.attributes, attrs_before);
        for (inventory_comp.info.normal_items) |*entry| {
            if (entry.id == item_id) entry.count = old_count;
        }
        if (old_count == 0) {
            _ = InventoryInfo.removeNormalItem(&inventory_comp.info, alloc.gpa, item_id) catch {};
        }
        log.err("failed to save inventory after item grant: {t}", .{err});
        return err;
    };

    const notify = pb.NormalItem{
        .Id = item_id,
        .Count = inventory_comp.info.normalItemCount(item_id),
        .ExpireTime = 0,
    };
    try list.append(alloc.arena, notify);
    if (old_count == 0) {
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = list,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log.err("failed to push item add notify after granting {d}: {t}", .{ item_id, err });
    } else {
        conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = list,
            .NoTips = false,
        }) catch |err| log.err("failed to push item update notify after granting {d}: {t}", .{ item_id, err });
    }
}
