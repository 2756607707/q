const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const file_util = @import("../../fs/file_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const player_level = @import("player_level.zig");
const wallet = @import("wallet.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.item_txn);

pub const Item = struct { id: i32, count: i32 };

pub const Result = struct {
    item_map: std.ArrayList(pb.MapEntry(i32, i32)) = .empty,
    added: std.ArrayList(pb.NormalItem) = .empty,
    updated: std.ArrayList(pb.NormalItem) = .empty,
};

fn isCurrency(id: i32) bool {
    return id >= 1 and id <= 4;
}

fn currencyValue(basic_comp: *const PlayerBasicComponent, id: i32) i32 {
    return switch (id) {
        1 => basic_comp.info.attributes.exp,
        2 => basic_comp.info.attributes.coin,
        3 => basic_comp.info.attributes.cash_coin,
        4 => basic_comp.info.attributes.rare_coin,
        else => 0,
    };
}

fn subtractCurrency(basic_comp: *PlayerBasicComponent, id: i32, count: i32) bool {
    switch (id) {
        1 => {
            if (basic_comp.info.attributes.exp < count) return false;
            basic_comp.info.attributes.exp -= count;
        },
        2 => {
            if (basic_comp.info.attributes.coin < count) return false;
            basic_comp.info.attributes.coin -= count;
        },
        3 => {
            if (basic_comp.info.attributes.cash_coin < count) return false;
            basic_comp.info.attributes.cash_coin -= count;
        },
        4 => {
            if (basic_comp.info.attributes.rare_coin < count) return false;
            basic_comp.info.attributes.rare_coin -= count;
        },
        else => return false,
    }
    return true;
}

fn addCurrency(basic_comp: *PlayerBasicComponent, id: i32, count: i32) bool {
    switch (id) {
        1 => basic_comp.info.attributes.exp +|= count,
        2 => basic_comp.info.attributes.coin +|= count,
        3 => basic_comp.info.attributes.cash_coin +|= count,
        4 => basic_comp.info.attributes.rare_coin +|= count,
        else => return false,
    }
    return true;
}

fn setCount(info: *InventoryInfo, gpa: std.mem.Allocator, id: i32, count: i32) void {
    if (count <= 0) {
        var present = false;
        for (info.normal_items) |entry| {
            if (entry.id == id) {
                present = true;
                break;
            }
        }
        if (present) _ = InventoryInfo.removeNormalItem(info, gpa, id) catch {};
        return;
    }
    for (info.normal_items) |*entry| {
        if (entry.id == id) {
            entry.count = count;
            return;
        }
    }
    InventoryInfo.addNormalItem(info, gpa, id, count) catch {};
}

/// Atomically applies item/currency consumption and grants together with any
/// additional state saves (claim bits, progression, etc.). Live components are
/// restored if the single writeRewards batch fails; notifications are only
/// emitted after the commit succeeds.
pub fn transact(
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    consumes: []const Item,
    grants: []const Item,
    extra_saves: []const FileSystem.Save,
) !Result {
    if (inventory_comp.player_id != basic_comp.player_id) return error.PlayerMismatch;

    for (consumes) |item| {
        if (item.count <= 0) continue;
        if (item.id <= 0) return error.ConsumeNotEnough;
        if (isCurrency(item.id)) {
            if (currencyValue(basic_comp, item.id) < item.count) return error.ConsumeNotEnough;
        } else if (inventory_comp.info.normalItemCount(item.id) < item.count) {
            return error.ConsumeNotEnough;
        }
    }

    const attrs_before = basic_comp.info.attributes;
    const old_world = basic_comp.info.attributes.cur_world_level;
    const old_origin_world = basic_comp.info.attributes.origin_world_level;

    var touched: std.ArrayList(i32) = .empty;
    defer touched.deinit(alloc.arena);
    for (consumes) |item| {
        if (item.id <= 0 or item.count <= 0 or isCurrency(item.id)) continue;
        var seen = false;
        for (touched.items) |id| if (id == item.id) {
            seen = true;
            break;
        };
        if (!seen) try touched.append(alloc.arena, item.id);
    }
    for (grants) |item| {
        if (item.id <= 0 or item.count <= 0 or isCurrency(item.id)) continue;
        var seen = false;
        for (touched.items) |id| if (id == item.id) {
            seen = true;
            break;
        };
        if (!seen) try touched.append(alloc.arena, item.id);
    }
    var before_counts: std.ArrayList(i32) = .empty;
    defer before_counts.deinit(alloc.arena);
    for (touched.items) |id| try before_counts.append(alloc.arena, inventory_comp.info.normalItemCount(id));

    var basic_changed = false;
    var exp_granted = false;
    var committed = false;
    errdefer if (!committed) {
        for (touched.items, before_counts.items) |id, before| setCount(&inventory_comp.info, alloc.gpa, id, before);
        basic_comp.info.attributes = attrs_before;
    };
    for (consumes) |item| {
        if (item.count <= 0 or item.id <= 0) continue;
        if (isCurrency(item.id)) {
            if (!subtractCurrency(basic_comp, item.id, item.count)) return error.ConsumeNotEnough;
            basic_changed = true;
        } else {
            if (!(try InventoryInfo.consumeNormalItem(&inventory_comp.info, alloc.gpa, item.id, item.count)))
                return error.ConsumeNotEnough;
        }
    }
    for (grants) |item| {
        if (item.count <= 0 or item.id <= 0) continue;
        if (isCurrency(item.id)) {
            if (!addCurrency(basic_comp, item.id, item.count)) continue;
            basic_changed = true;
            if (item.id == 1) exp_granted = true;
        } else {
            try InventoryInfo.addNormalItem(&inventory_comp.info, alloc.gpa, item.id, item.count);
        }
    }
    if (exp_granted) _ = player_level.applyExp(assets, basic_comp);
    const world_changed = basic_comp.info.attributes.cur_world_level != old_world or
        basic_comp.info.attributes.origin_world_level != old_origin_world;

    var inventory_changed = false;
    for (touched.items, before_counts.items) |id, before| {
        if (inventory_comp.info.normalItemCount(id) != before) {
            inventory_changed = true;
            break;
        }
    }

    var result: Result = .{};
    for (consumes) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        const remaining = if (isCurrency(item.id))
            currencyValue(basic_comp, item.id)
        else
            inventory_comp.info.normalItemCount(item.id);
        try result.item_map.append(alloc.arena, .{ .key = item.id, .value = remaining });
    }

    var saves: std.ArrayList(FileSystem.Save) = .empty;
    defer saves.deinit(alloc.arena);
    if (inventory_changed) try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ inventory_comp.player_id, InventoryInfo.data_path }),
        .content = try file_util.serializeZon(alloc.arena, inventory_comp.info),
    });
    if (basic_changed) try saves.append(alloc.arena, .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/basic_info", .{ basic_comp.player_id }),
        .content = try file_util.serializeZon(alloc.arena, basic_comp.info),
    });
    try saves.appendSlice(alloc.arena, extra_saves);
    if (saves.items.len == 0) return error.EmptyReward;

    fs.writeRewards(saves.items) catch |err| {
        return err;
    };
    committed = true;

    for (grants) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        if (isCurrency(item.id)) {
            try result.added.append(alloc.arena, .{ .Id = item.id, .Count = item.count, .ExpireTime = 0 });
        }
    }
    for (touched.items, before_counts.items) |id, before| {
        const after = inventory_comp.info.normalItemCount(id);
        if (after == before) continue;
        if (before == 0 and after > 0) {
            try result.added.append(alloc.arena, .{ .Id = id, .Count = after, .ExpireTime = 0 });
        } else {
            try result.updated.append(alloc.arena, .{ .Id = id, .Count = after, .ExpireTime = 0 });
        }
    }

    if (result.added.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemAddNotify{
            .NormalItemList = result.added,
            .NoTips = false,
            .Reason = 0,
        }) catch |err| log_capture.err(.item_txn, "failed to push item add notify: {t}", .{err});
    }
    if (result.updated.items.len != 0) {
        conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
            .NormalItemList = result.updated,
            .NoTips = false,
        }) catch |err| log_capture.err(.item_txn, "failed to push item update notify: {t}", .{err});
    }
    if (basic_changed) {
        player_level.pushAttributes(conn, alloc, io, basic_comp.info.attributes, world_changed) catch |err|
            log_capture.err(.item_txn, "failed to push attributes notify: {t}", .{err});
        if (basic_comp.info.attributes.coin != attrs_before.coin) {
            wallet.pushAttr(conn, alloc, io, 2, basic_comp.info.attributes.coin) catch |err|
                log_capture.err(.item_txn, "failed to push coin notify: {t}", .{err});
        }
        if (basic_comp.info.attributes.cash_coin != attrs_before.cash_coin) {
            wallet.pushAttr(conn, alloc, io, 3, basic_comp.info.attributes.cash_coin) catch |err|
                log_capture.err(.item_txn, "failed to push cash_coin notify: {t}", .{err});
        }
        if (basic_comp.info.attributes.rare_coin != attrs_before.rare_coin) {
            wallet.pushAttr(conn, alloc, io, 4, basic_comp.info.attributes.rare_coin) catch |err|
                log_capture.err(.item_txn, "failed to push rare_coin notify: {t}", .{err});
        }
    }
    return result;
}
