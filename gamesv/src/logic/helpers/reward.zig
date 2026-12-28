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
const comp_util = @import("../component/comp_util.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.reward);

pub const Item = struct {
    id: i32,
    count: i32,
};

// Save failures leave the in-memory components holding the reward, so an
// aborted grant must be undone before the caller retries: otherwise the second
// attempt pays again on top of the first. Only the not-yet-persisted part may
// be undone; fields that already reached disk stay because a rollback there
// would make memory disagree with the file just as badly.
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

/// Resolves a reward/drop id into item entries. Only DropPreview is used:
/// the lts tree has no DropPlan/DropGroup tables, and preview data covers
/// the reward packages the lts handlers hand out (liveness tiers etc.).
pub fn resolveReward(
    assets: *const Assets,
    reward_id: i32,
    items: *std.ArrayList(Item),
    arena: std.mem.Allocator,
) !void {
    if (reward_id == 0) return;

    const package = assets.tables.drop_package.getDataById(reward_id) orelse return;

    var preview_any_count = false;
    var preview_count: usize = 0;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        if (entry.key_ptr.* == 0) continue;
        preview_count += 1;
        if (entry.value_ptr.* > 0) preview_any_count = true;
    }
    if (preview_count == 0) return;

    var first_id: i32 = 0;
    var preview_iterator = package.DropPreview.map.iterator();
    while (preview_iterator.next()) |entry| {
        const id = entry.key_ptr.*;
        if (id == 0) continue;
        if (first_id == 0) first_id = id;
        if (!preview_any_count) continue;

        const raw = entry.value_ptr.*;
        try items.append(arena, .{ .id = id, .count = if (raw > 0) raw else 1 });
    }
    if (!preview_any_count and first_id != 0) {
        try items.append(arena, .{ .id = first_id, .count = 1 });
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
        // resolveReward pays 1 for any non-zero id even when the preview value
        // is non-positive, so a non-zero key is what "something is payable"
        // means here.
        if (entry.key_ptr.* > 0) return true;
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
    try resolveReward(assets, reward_id, &items, alloc.arena);
    if (items.items.len == 0) {
        log.warn("reward {d} resolved to no items", .{reward_id});
        return;
    }

    var added_items: std.ArrayList(pb.NormalItem) = .empty;
    var updated_items: std.ArrayList(pb.NormalItem) = .empty;
    const attrs_before = basic_comp.info.attributes;
    const counts_before = try snapshotCounts(alloc.arena, &inventory_comp.info, items.items);
    // Everything below can fail midway (notably addNormalItem on an allocation
    // error), and a half-applied reward would persist on the next save. One
    // scope decides what an error undoes: nothing that already reached the
    // disk. Before the basic save that is every change; after it, only the
    // inventory rows that were not persisted; after both, nothing at all.
    var basic_committed = false;
    var persisted = false;
    defer if (!persisted) {
        restoreCounts(&inventory_comp.info, alloc.gpa, items.items, counts_before);
        if (!basic_committed) restoreAttributes(&basic_comp.info.attributes, attrs_before);
    };
    var basic_changed = false;
    var inventory_changed = false;
    var exp_changed = false;
    const old_world = basic_comp.info.attributes.cur_world_level;
    const old_origin_world = basic_comp.info.attributes.origin_world_level;

    for (items.items) |item| {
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

    // Save whatever belongs to basic first and commit it. A failed inventory
    // save then has to take the currency back too: a caller that reports the
    // failure lets the player retry the whole package, and currency left both
    // on disk and in memory would be paid a second time.
    if (basic_changed) {
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id});
        comp_util.saveStruct(fs, basic_comp.info, path, alloc.arena) catch |err| {
            log.err("failed to save basic info after reward: {t}", .{err});
            return err;
        };
        basic_committed = true;
    }
    if (inventory_changed) {
        const path = try std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
            inventory_comp.player_id,
            InventoryInfo.data_path,
        });
        comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
            if (basic_committed) {
                // The defer below already restores both halves in memory;
                // what it cannot undo is the currency just written to disk.
                restoreAttributes(&basic_comp.info.attributes, attrs_before);
                const basic_path = std.fmt.allocPrint(alloc.arena, "player/{}/basic_info", .{basic_comp.player_id}) catch null;
                if (basic_path) |p| comp_util.saveStruct(fs, basic_comp.info, p, alloc.arena) catch |undo_err| {
                    log.err("failed to undo persisted currency after a failed inventory save: {t}", .{undo_err});
                };
            }
            basic_committed = false;
            log.err("failed to save inventory after reward: {t}", .{err});
            return err;
        };
    }
    // Both stores are on disk from here on, so nothing is rolled back any
    // more: a push failure must not undo persisted state.
    persisted = true;

    if (added_items.items.len != 0) {
        // Notifies come after the save, so a failed push must not be reported
        // as a failed payment: the caller would roll its claim back and pay
        // again on retry. The next full inventory push re-syncs the client.
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = added_items,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log.err("failed to push item add notify after reward {d}: {t}", .{ reward_id, err });
    }
    if (updated_items.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = updated_items,
            .NoTips = false,
        }) catch |err| log.err("failed to push item update notify after reward {d}: {t}", .{ reward_id, err });
    }
    if (exp_changed) {
        player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, world_changed) catch |err|
            log.err("failed to push attributes after reward {d}: {t}", .{ reward_id, err });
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
