const std = @import("std");
const common = @import("common");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const ClientStorage = @import("../../fs/ClientStorage.zig");
const PlayerClientStorageComponent = @import("../../logic/component/player/PlayerClientStorageComponent.zig");

const FileSystem = common.FileSystem;

pub fn onStorageInfoRequest(
    txn: *Transaction(pb.StorageInfoRequest),
    alloc: mem.Alloc,
    client_storage_comp: *PlayerClientStorageComponent,
) !void {
    txn.respond(.{
        .Infos = try client_storage_comp.toProtoList(alloc.arena),
    });
}

pub fn onStorageInfoUpdateRequest(
    txn: *Transaction(pb.StorageInfoUpdateRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    client_storage_comp: *PlayerClientStorageComponent,
    io: std.Io,
) !void {
    const gpa = alloc.gpa;

    var new_entries: std.ArrayList(ClientStorage.Entry) = .empty;
    errdefer {
        for (new_entries.items) |entry| ClientStorage.freeEntry(gpa, entry);
        new_entries.deinit(gpa);
    }

    var seen: std.AutoHashMapUnmanaged(i32, usize) = .empty;
    defer seen.deinit(gpa);

    for (txn.message.Infos.items) |src| {
        const entry = try PlayerClientStorageComponent.entryFromProto(gpa, src);
        const gop = try seen.getOrPut(gpa, src.SystemId);
        if (gop.found_existing) {
            ClientStorage.freeEntry(gpa, new_entries.items[gop.value_ptr.*]);
            new_entries.items[gop.value_ptr.*] = entry;
        } else {
            gop.value_ptr.* = new_entries.items.len;
            try new_entries.append(gpa, entry);
        }
    }

    var adds: std.ArrayList(pb.ClientStorageInfo) = .empty;
    var updates: std.ArrayList(pb.ClientStorageInfo) = .empty;
    var removes: std.ArrayList(i32) = .empty;

    for (new_entries.items) |entry| {
        if (client_storage_comp.info.find(entry.system_id)) |old| {
            if (ClientStorage.entriesEqual(old.*, entry)) continue;
            try updates.append(alloc.arena, try PlayerClientStorageComponent.entryToProto(entry, alloc.arena));
        } else {
            try adds.append(alloc.arena, try PlayerClientStorageComponent.entryToProto(entry, alloc.arena));
        }
    }

    for (client_storage_comp.info.entries) |old| {
        if (!seen.contains(old.system_id)) {
            try removes.append(alloc.arena, old.system_id);
        }
    }

    const stored_len = client_storage_comp.info.entries.len;
    if (removes.items.len > 5 and new_entries.items.len * 2 < stored_len) {
        std.log.scoped(.client_storage).warn(
            "storage update shrinks {d} entries to {d} (removes {d}); client may be sending deltas",
            .{ stored_len, new_entries.items.len, removes.items.len },
        );
    }

    client_storage_comp.replaceAll(gpa, try new_entries.toOwnedSlice(gpa));
    try client_storage_comp.save(fs, alloc.arena);

    try txn.conn.push(gpa, io, pb.StorageInfoUpdateNotify{
        .Adds = adds,
        .Updates = updates,
        .Removes = removes,
    });

    txn.respond(.{ .ErrorCode = .Success });
}
