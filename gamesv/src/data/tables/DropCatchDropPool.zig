const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
DropItemList: IntMap(i32, i32) = .{},
DropInitPosX: f64 = 0,
DropTimeInterval: f64 = 0,
DropPosInterval: i32 = 0,
TimeRange: []const f64 = &.{},
