const PlayerClientStorageComponent = @This();
const std = @import("std");
const common = @import("common");
const pb = @import("proto").pb;
const file_util = @import("../../../fs/file_util.zig");
const ClientStorage = @import("../../../fs/ClientStorage.zig");

const Allocator = std.mem.Allocator;
const FileSystem = common.FileSystem;

player_id: i32,
info: ClientStorage,

pub fn init(gpa: Allocator, fs: *FileSystem, player_id: i32) !PlayerClientStorageComponent {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    return .{
        .player_id = player_id,
        .info = try file_util.loadOrCreateZon(
            ClientStorage,
            gpa,
            arena,
            fs,
            "player/{}/{s}",
            .{ player_id, ClientStorage.data_path },
        ),
    };
}

pub fn deinit(comp: *PlayerClientStorageComponent, gpa: Allocator) void {
    comp.info.deinit(gpa);
}

pub fn save(comp: *PlayerClientStorageComponent, fs: *FileSystem, arena: Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{}/{s}", .{ comp.player_id, ClientStorage.data_path });
    const serialized = try file_util.serializeZon(arena, comp.info);
    try fs.writeFile(path, serialized);
}

pub fn find(comp: *PlayerClientStorageComponent, system_id: i32) ?*ClientStorage.Entry {
    return comp.info.find(system_id);
}

pub fn upsert(comp: *PlayerClientStorageComponent, gpa: Allocator, entry: ClientStorage.Entry) !void {
    if (comp.info.find(entry.system_id)) |existing| {
        ClientStorage.freeEntry(gpa, existing.*);
        existing.* = entry;
        return;
    }

    const new_entries = try gpa.alloc(ClientStorage.Entry, comp.info.entries.len + 1);
    @memcpy(new_entries[0..comp.info.entries.len], comp.info.entries);
    new_entries[comp.info.entries.len] = entry;

    if (comp.info.entries.len != 0) gpa.free(comp.info.entries);
    comp.info.entries = new_entries;
}

pub fn replaceAll(comp: *PlayerClientStorageComponent, gpa: Allocator, entries: []ClientStorage.Entry) void {
    for (comp.info.entries) |entry| ClientStorage.freeEntry(gpa, entry);
    if (comp.info.entries.len != 0) gpa.free(comp.info.entries);
    comp.info.entries = entries;
}

pub fn toProtoList(comp: *const PlayerClientStorageComponent, arena: Allocator) !std.ArrayList(pb.ClientStorageInfo) {
    var list: std.ArrayList(pb.ClientStorageInfo) = .empty;
    try list.ensureTotalCapacity(arena, comp.info.entries.len);
    for (comp.info.entries) |entry| {
        list.appendAssumeCapacity(try entryToProto(entry, arena));
    }
    return list;
}

pub fn entryFromProto(gpa: Allocator, src: pb.ClientStorageInfo) !ClientStorage.Entry {
    var entry: ClientStorage.Entry = .{ .system_id = src.SystemId };
    const data = src.Data orelse {
        entry.kind = .set;
        return entry;
    };

    switch (data) {
        .MapMapData => |maybe| {
            entry.kind = .map_map;
            const pairs = (maybe orelse pb.ClientStorageMapMapData.default).Data.items;

            const out = try gpa.alloc(ClientStorage.IntMapPair, pairs.len);
            var done: usize = 0;
            errdefer {
                for (out[0..done]) |pair| {
                    if (pair.value.len != 0) gpa.free(pair.value);
                }
                if (out.len != 0) gpa.free(out);
            }

            for (pairs, 0..) |pair, i| {
                out[i] = .{
                    .key = pair.key,
                    .value = try copyPairs(gpa, pair.value.Data.items),
                };
                done = i + 1;
            }
            entry.map_map = out;
        },
        .MapListData => |maybe| {
            entry.kind = .map_list;
            const pairs = (maybe orelse pb.ClientStorageMapListData.default).Data.items;

            const out = try gpa.alloc(ClientStorage.IntListPair, pairs.len);
            var done: usize = 0;
            errdefer {
                for (out[0..done]) |pair| {
                    if (pair.value.len != 0) gpa.free(pair.value);
                }
                if (out.len != 0) gpa.free(out);
            }

            for (pairs, 0..) |pair, i| {
                out[i] = .{
                    .key = pair.key,
                    .value = try gpa.dupe(i32, pair.value.Data.items),
                };
                done = i + 1;
            }
            entry.list_map = out;
        },
        .MapData => |maybe| {
            entry.kind = .map;
            entry.pairs = try copyPairs(gpa, (maybe orelse pb.ClientStorageMapData.default).Data.items);
        },
        .ListData => |maybe| {
            entry.kind = .list;
            entry.list = try gpa.dupe(i32, (maybe orelse pb.ClientStorageListData.default).Data.items);
        },
        .SetData => |maybe| {
            entry.kind = .set;
            entry.set = try gpa.dupe(i32, (maybe orelse pb.ClientStorageSetData.default).Data.items);
        },
        .BoolData => |maybe| {
            entry.kind = .bool_value;
            entry.bool_value = (maybe orelse pb.ClientStorageBoolData.default).Data;
        },
        .IntData => |maybe| {
            entry.kind = .int;
            entry.int_value = (maybe orelse pb.ClientStorageIntData.default).Data;
        },
        .LongData => |maybe| {
            entry.kind = .long;
            entry.long_value = (maybe orelse pb.ClientStorageLongData.default).Data;
        },
        .StringData => |maybe| {
            entry.kind = .string;
            entry.string_value = try gpa.dupe(u8, (maybe orelse pb.ClientStorageStringData.default).Data);
        },
    }

    return entry;
}

fn copyPairs(gpa: Allocator, src: []const pb.MapEntry(i32, i32)) ![]ClientStorage.IntPair {
    const out = try gpa.alloc(ClientStorage.IntPair, src.len);
    for (src, out) |pair, *dst| {
        dst.* = .{ .key = pair.key, .value = pair.value };
    }
    return out;
}

pub fn entryToProto(entry: ClientStorage.Entry, arena: Allocator) !pb.ClientStorageInfo {
    var info: pb.ClientStorageInfo = .{ .SystemId = entry.system_id };

    switch (entry.kind) {
        .map => {
            var data: pb.ClientStorageMapData = .default;
            try data.Data.ensureTotalCapacity(arena, entry.pairs.len);
            for (entry.pairs) |pair| {
                data.Data.appendAssumeCapacity(.{ .key = pair.key, .value = pair.value });
            }
            info.Data = .{ .MapData = data };
        },
        .map_map => {
            var data: pb.ClientStorageMapMapData = .default;
            try data.Data.ensureTotalCapacity(arena, entry.map_map.len);
            for (entry.map_map) |pair| {
                var inner: pb.ClientStorageMapData = .default;
                try inner.Data.ensureTotalCapacity(arena, pair.value.len);
                for (pair.value) |p| {
                    inner.Data.appendAssumeCapacity(.{ .key = p.key, .value = p.value });
                }
                data.Data.appendAssumeCapacity(.{ .key = pair.key, .value = inner });
            }
            info.Data = .{ .MapMapData = data };
        },
        .map_list => {
            var data: pb.ClientStorageMapListData = .default;
            try data.Data.ensureTotalCapacity(arena, entry.list_map.len);
            for (entry.list_map) |pair| {
                var inner: pb.ClientStorageListData = .default;
                try inner.Data.ensureTotalCapacity(arena, pair.value.len);
                for (pair.value) |value| inner.Data.appendAssumeCapacity(value);
                data.Data.appendAssumeCapacity(.{ .key = pair.key, .value = inner });
            }
            info.Data = .{ .MapListData = data };
        },
        .list => {
            var data: pb.ClientStorageListData = .default;
            try data.Data.ensureTotalCapacity(arena, entry.list.len);
            for (entry.list) |value| data.Data.appendAssumeCapacity(value);
            info.Data = .{ .ListData = data };
        },
        .set => {
            var data: pb.ClientStorageSetData = .default;
            try data.Data.ensureTotalCapacity(arena, entry.set.len);
            for (entry.set) |value| data.Data.appendAssumeCapacity(value);
            info.Data = .{ .SetData = data };
        },
        .bool_value => {
            info.Data = .{ .BoolData = .{ .Data = entry.bool_value } };
        },
        .int => {
            info.Data = .{ .IntData = .{ .Data = entry.int_value } };
        },
        .long => {
            info.Data = .{ .LongData = .{ .Data = entry.long_value } };
        },
        .string => {
            info.Data = .{ .StringData = .{ .Data = entry.string_value } };
        },
    }

    return info;
}
