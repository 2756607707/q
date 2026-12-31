const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerWeaponComponent = @import("../../logic/component/player/PlayerWeaponComponent.zig");
const EchoInfo = @import("../../fs/EchoInfo.zig");
const WeaponItem = @import("../../fs/WeaponItem.zig");
const file_util = @import("../../fs/file_util.zig");
const log_capture = @import("../../log_capture.zig");

pub fn onNormalItemRequest(
    txn: *Transaction(pb.NormalItemRequest),
    alloc: mem.Alloc,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var normal_items = try inventory_comp.info.normalItemList(alloc.arena);
    try appendNormalItem(&normal_items, alloc.arena, 2, basic_comp.info.attributes.coin);
    txn.respond(.{ .NormalItemList = normal_items });
}

fn appendNormalItem(list: *std.ArrayList(pb.NormalItem), arena: std.mem.Allocator, id: i32, count: i32) !void {
    if (count <= 0) return;

    for (list.items) |*item| {
        if (item.Id != id) continue;
        item.Count = count;
        return;
    }

    try list.append(arena, .{ .Id = id, .Count = count, .ExpireTime = 0 });
}

pub fn onItemLockRequest(
    txn: *Transaction(pb.ItemLockRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
    io: std.Io,
) !void {
    const func_value: i32 = if (txn.message.ItemId == 1) 1 else 0;

    if (weapon_comp.weapon_map.getPtr(txn.message.IncrId)) |item| {
        var staged = item.*;
        staged.func_value = func_value;
        const save: FileSystem.Save = .{
            .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
                weapon_comp.player_id,
                WeaponItem.data_dir,
                txn.message.IncrId,
            }),
            .content = try file_util.serializeZon(alloc.arena, staged),
        };
        fs.writeRewards(&.{save}) catch |err| {
            log_capture.err(.inventory, "failed to save weapon {d} lock state: {t}", .{ txn.message.IncrId, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
        item.func_value = func_value;
        try txn.conn.push(alloc.gpa, io, pb.ItemFuncValueUpdateNotify{
            .IncrId = txn.message.IncrId,
            .FuncValue = item.func_value,
        });
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrorCode = .ErrPhantomItemNotExist });
        return;
    };
    var staged = item.*;
    staged.func_value = func_value;
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
            echo_comp.player_id,
            EchoInfo.data_dir,
            txn.message.IncrId,
        }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };
    fs.writeRewards(&.{save}) catch |err| {
        log_capture.err(.inventory, "failed to save echo {d} lock state: {t}", .{ txn.message.IncrId, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    item.func_value = func_value;
    try txn.conn.push(alloc.gpa, io, pb.ItemFuncValueUpdateNotify{
        .IncrId = txn.message.IncrId,
        .FuncValue = item.func_value,
    });

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onItemDisuseRequest(
    txn: *Transaction(pb.ItemDisuseRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    echo_comp: *PlayerEchoComponent,
) !void {
    const item = echo_comp.echo_map.getPtr(txn.message.IncrId) orelse {
        txn.respond(.{ .ErrCode = .ErrPhantomItemNotExist });
        return;
    };

    // 4.0 renamed ItemDeprecateRequest.ItemId (#13, "lock state") to
    // ItemDisuseRequest.Oper at the same wire number, so the byte layout is
    // unchanged and only the accessor moves.
    const func_value: i32 = if (txn.message.Oper == 1) 2 else 0;
    var staged = item.*;
    staged.func_value = func_value;
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}/{d}", .{
            echo_comp.player_id,
            EchoInfo.data_dir,
            txn.message.IncrId,
        }),
        .content = try file_util.serializeZon(alloc.arena, staged),
    };
    fs.writeRewards(&.{save}) catch |err| {
        log_capture.err(.inventory, "failed to save echo {d} deprecate state: {t}", .{ txn.message.IncrId, err });
        txn.respond(.{ .ErrCode = .InternalError });
        return;
    };
    item.func_value = func_value;
    try txn.conn.push(alloc.gpa, io, pb.ItemFuncValueUpdateNotify{
        .IncrId = txn.message.IncrId,
        .FuncValue = item.func_value,
    });

    txn.respond(.{ .ErrCode = .Success });
}
