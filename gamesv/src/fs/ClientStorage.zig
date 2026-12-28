const ClientStorage = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: ClientStorage = .{};
pub const data_path = "client_storage";

pub const Kind = enum {
    map,
    map_map,
    map_list,
    list,
    set,
    bool_value,
    int,
    long,
    string,
};

pub const IntPair = struct {
    key: i32,
    value: i32,
};

pub const IntListPair = struct {
    key: i32,
    value: []const i32 = &.{},
};

pub const IntMapPair = struct {
    key: i32,
    value: []const IntPair = &.{},
};

pub const Entry = struct {
    system_id: i32,
    kind: Kind = .int,
    pairs: []const IntPair = &.{},
    list: []const i32 = &.{},
    set: []const i32 = &.{},
    list_map: []const IntListPair = &.{},
    map_map: []const IntMapPair = &.{},
    bool_value: bool = false,
    int_value: i32 = 0,
    long_value: i64 = 0,
    string_value: []const u8 = "",
};

entries: []Entry = &.{},

pub fn find(info: *ClientStorage, system_id: i32) ?*Entry {
    for (info.entries) |*entry| {
        if (entry.system_id == system_id) return entry;
    }
    return null;
}

pub fn freeEntry(gpa: Allocator, entry: Entry) void {
    if (entry.pairs.len != 0) gpa.free(entry.pairs);
    if (entry.list.len != 0) gpa.free(entry.list);
    if (entry.set.len != 0) gpa.free(entry.set);
    if (entry.list_map.len != 0) {
        for (entry.list_map) |pair| {
            if (pair.value.len != 0) gpa.free(pair.value);
        }
        gpa.free(entry.list_map);
    }
    if (entry.map_map.len != 0) {
        for (entry.map_map) |pair| {
            if (pair.value.len != 0) gpa.free(pair.value);
        }
        gpa.free(entry.map_map);
    }
    if (entry.string_value.len != 0) gpa.free(entry.string_value);
}

pub fn entriesEqual(a: Entry, b: Entry) bool {
    if (a.system_id != b.system_id) return false;
    if (a.kind != b.kind) return false;
    if (a.bool_value != b.bool_value) return false;
    if (a.int_value != b.int_value) return false;
    if (a.long_value != b.long_value) return false;
    if (!std.mem.eql(u8, a.string_value, b.string_value)) return false;
    if (!std.mem.eql(i32, a.list, b.list)) return false;
    if (!std.mem.eql(i32, a.set, b.set)) return false;

    if (a.pairs.len != b.pairs.len) return false;
    for (a.pairs, b.pairs) |x, y| {
        if (x.key != y.key or x.value != y.value) return false;
    }

    if (a.list_map.len != b.list_map.len) return false;
    for (a.list_map, b.list_map) |x, y| {
        if (x.key != y.key or !std.mem.eql(i32, x.value, y.value)) return false;
    }

    if (a.map_map.len != b.map_map.len) return false;
    for (a.map_map, b.map_map) |x, y| {
        if (x.key != y.key or x.value.len != y.value.len) return false;
        for (x.value, y.value) |p, q| {
            if (p.key != q.key or p.value != q.value) return false;
        }
    }

    return true;
}

pub fn deinit(info: ClientStorage, gpa: Allocator) void {
    for (info.entries) |entry| freeEntry(gpa, entry);
    if (info.entries.len != 0) gpa.free(info.entries);
}
