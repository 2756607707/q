const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Race: i32 = 0,
RarityId: i32 = 0,
Minimum: IntMap(i32, i32) = .{},
Price: i32 = 0,
Name: []const u8 = "",
Desc: []const u8 = "",
Icon: []const u8 = "",
