const PhotoMemoryInfo = @This();
const std = @import("std");

pub const data_path = "photo_memory_info";

rewarded: []const i32 = &.{},

pub const default: PhotoMemoryInfo = .{};

pub fn deinit(info: PhotoMemoryInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn isRewarded(info: PhotoMemoryInfo, id: i32) bool {
    for (info.rewarded) |value| {
        if (value == id) return true;
    }
    return false;
}

pub fn markRewarded(info: *PhotoMemoryInfo, gpa: std.mem.Allocator, id: i32) !bool {
    if (info.isRewarded(id)) return false;
    const next = try gpa.alloc(i32, info.rewarded.len + 1);
    @memcpy(next[0..info.rewarded.len], info.rewarded);
    next[info.rewarded.len] = id;
    if (info.rewarded.len != 0) gpa.free(info.rewarded);
    info.rewarded = next;
    return true;
}
