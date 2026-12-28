const BuildingInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: BuildingInfo = .{};
pub const data_path = "building_info";

/// One row per Building.json entry the player has touched. Absent rows mean
/// Level 0 / locked, which is exactly what the client's own ctor defaults to.
pub const Entry = struct {
    id: i32,
    level: i32 = 0,
    unlocked: bool = false,
};

entries: []Entry = &.{},

pub fn find(info: *const BuildingInfo, id: i32) ?*Entry {
    for (info.entries) |*e| {
        if (e.id == id) return @constCast(e);
    }
    return null;
}

pub fn levelOf(info: *const BuildingInfo, id: i32) i32 {
    for (info.entries) |e| {
        if (e.id == id) return e.level;
    }
    return 0;
}

pub fn isUnlocked(info: *const BuildingInfo, id: i32) bool {
    for (info.entries) |e| {
        if (e.id == id) return e.unlocked;
    }
    return false;
}

fn getOrCreate(info: *BuildingInfo, gpa: Allocator, id: i32) !*Entry {
    if (find(info, id)) |e| return e;

    const new_entries = try gpa.alloc(Entry, info.entries.len + 1);
    @memcpy(new_entries[0..info.entries.len], info.entries);
    new_entries[info.entries.len] = .{ .id = id };

    if (info.entries.len != 0) gpa.free(info.entries);
    info.entries = new_entries;
    return &info.entries[info.entries.len - 1];
}

pub fn setUnlocked(info: *BuildingInfo, gpa: Allocator, id: i32) !void {
    const e = try getOrCreate(info, gpa, id);
    e.unlocked = true;
}

pub fn setLevel(info: *BuildingInfo, gpa: Allocator, id: i32, level: i32) !void {
    const e = try getOrCreate(info, gpa, id);
    e.level = level;
    if (level > 0) e.unlocked = true;
}

pub fn deinit(info: BuildingInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
