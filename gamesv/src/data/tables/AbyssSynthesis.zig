const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Quality: i32 = 0,
DecomposeInfo: IntMap(i32, i32) = .{},
