const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Cost: i32 = 0,
CostGrow: IntMap(i32, i32) = .{},
