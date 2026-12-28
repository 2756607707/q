const PhantomCollectInfo = @This();
const std = @import("std");

pub const data_path = "phantom_collect";

pub const default: PhantomCollectInfo = .{};

phantoms_rewarded: bool = false,
data_dock_rewarded: bool = false,
side_quest_rewarded: bool = false,

pub fn deinit(info: PhantomCollectInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}
