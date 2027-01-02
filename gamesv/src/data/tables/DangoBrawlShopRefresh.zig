const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
RefreshCostMap: IntMap(i32, i32) = .{},
