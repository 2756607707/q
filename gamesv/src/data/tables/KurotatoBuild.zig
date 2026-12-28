const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Name: []const u8 = "",
Desc: []const u8 = "",
Icon: []const u8 = "",
WeightMultiply: IntMap(i32, i32) = .{},
