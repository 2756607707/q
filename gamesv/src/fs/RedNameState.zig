const RedNameState = @This();
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const default: RedNameState = .{};
pub const data_path = "red_name";

pub const Entry = struct {
    activity_id: i32 = 0,
    play_id: i32 = 0,
    is_boss: bool = false,
    cleared: bool = false,
    claimed: bool = false,
    kill_count: i32 = 0,
};

entries: []const Entry = &.{},

pub fn deinit(info: RedNameState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn find(info: RedNameState, activity_id: i32, play_id: i32, is_boss: bool) ?Entry {
    for (info.entries) |entry| {
        if (entry.activity_id == activity_id and entry.play_id == play_id and entry.is_boss == is_boss) return entry;
    }
    return null;
}
