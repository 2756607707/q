const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const AnimalHandBook = @import("../../data/tables/AnimalHandBook.zig");
const PlayerIllustratedComponent = @import("../../logic/component/player/PlayerIllustratedComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const IllustratedInfo = @import("../../fs/IllustratedInfo.zig");
const handbook_catalog = @import("../../logic/helpers/handbook_catalog.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.illustrated_handler);

// Keeps the server able to translate Animal blueprint model ids even when the
// optional BinData/AnimalHandBook.json asset is not deployed.
const animal_handbook_fallback = [_]AnimalHandBook{
    .{ .Id = 1, .MeshId = 390213 },
    .{ .Id = 2, .MeshId = 390212 },
    .{ .Id = 3, .MeshId = 390211 },
    .{ .Id = 4, .MeshId = 390067 },
    .{ .Id = 6, .MeshId = 390056 },
    .{ .Id = 7, .MeshId = 390069 },
    .{ .Id = 8, .MeshId = 390070 },
    .{ .Id = 9, .MeshId = 390200 },
    .{ .Id = 10, .MeshId = 390061 },
    .{ .Id = 11, .MeshId = 390201 },
    .{ .Id = 12, .MeshId = 390055 },
    .{ .Id = 13, .MeshId = 390062 },
    .{ .Id = 14, .MeshId = 390058 },
    .{ .Id = 15, .MeshId = 390214 },
    .{ .Id = 16, .MeshId = 390053 },
    .{ .Id = 21, .MeshId = 390063 },
    .{ .Id = 22, .MeshId = 390064 },
    .{ .Id = 23, .MeshId = 390065 },
    .{ .Id = 24, .MeshId = 390066 },
    .{ .Id = 25, .MeshId = 390210 },
};

pub fn onIllustratedReadRequest(
    txn: *Transaction(pb.IllustratedReadRequest),
    illustrated_comp: *PlayerIllustratedComponent,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
) !void {
    const type_value = txn.message.Type;
    if (IllustratedInfo.validType(type_value) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const id = txn.message.Id;
    if (id <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    const index = illustrated_comp.info.findIndex(type_value, id) orelse {
        if (handbook_catalog.isCatalogId(type_value, id, assets)) {
            txn.respond(.{ .ErrorCode = .Success });
            return;
        }
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };

    if (illustrated_comp.info.records[index].is_read) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const records = try alloc.arena.alloc(IllustratedInfo.Record, illustrated_comp.info.records.len);
    @memcpy(records, illustrated_comp.info.records);
    records[index].is_read = true;

    var next = illustrated_comp.info;
    next.records = records;
    illustrated_comp.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save illustrated read for {d}: {t}", .{ illustrated_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onIllustratedUnlockRequest(
    txn: *Transaction(pb.IllustratedUnlockRequest),
    illustrated_comp: *PlayerIllustratedComponent,
    inventory_comp: *const PlayerInventoryComponent,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const type_value = txn.message.Type;
    if (IllustratedInfo.validType(type_value) == null) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    if (txn.message.Id <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    var id = txn.message.Id;
    if (type_value == @intFromEnum(pb.IllustratedType.Animal)) {
        id = findAnimalHandbookId(assets, txn.message.Id) orelse {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        };
    }

    if (illustrated_comp.info.findIndex(type_value, id)) |existing_index| {
        const entry = handbook_catalog.toPbEntry(
            assets,
            type_value,
            illustrated_comp.info.records[existing_index],
        );
        txn.respond(.{ .Entry = entry, .ErrorCode = .Success });
        txn.conn.push(alloc.gpa, io, pb.IllustratedUpdateNotify{
            .ShowUnlockTip = false,
            .Entry = entry,
            .Type = type_value,
        }) catch |err| {
            log.err("failed to push illustrated entry for {d}: {t}", .{ illustrated_comp.player_id, err });
        };
        return;
    }

    const entry = handbook_catalog.catalogEntryForId(type_value, id, assets, inventory_comp) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    txn.respond(.{ .Entry = entry, .ErrorCode = .Success });
    txn.conn.push(alloc.gpa, io, pb.IllustratedUpdateNotify{
        .ShowUnlockTip = false,
        .Entry = entry,
        .Type = type_value,
    }) catch |err| {
        log.err("failed to push illustrated unlock for {d}: {t}", .{ illustrated_comp.player_id, err });
    };
}

pub fn onIllustratedRedDotRequest(
    txn: *Transaction(pb.IllustratedRedDotRequest),
    illustrated_comp: *const PlayerIllustratedComponent,
    alloc: mem.Alloc,
) !void {
    var red_dot_ids: std.ArrayList(i32) = .empty;
    for (illustrated_comp.info.records) |record| {
        if (record.is_read) continue;
        if (IllustratedInfo.validType(record.illustrated_type) == null) continue;
        var exists = false;
        for (red_dot_ids.items) |existing| {
            if (existing == record.illustrated_type) {
                exists = true;
                break;
            }
        }
        if (!exists) try red_dot_ids.append(alloc.arena, record.illustrated_type);
    }

    txn.respond(.{ .RedDotIds = red_dot_ids });
}

fn findAnimalHandbookId(assets: *const Assets, mesh_id: i32) ?i32 {
    for (assets.tables.animal_handbook.items) |row| {
        if (row.MeshId == mesh_id) return row.Id;
    }
    for (animal_handbook_fallback) |row| {
        if (row.MeshId == mesh_id) return row.Id;
    }
    return null;
}
