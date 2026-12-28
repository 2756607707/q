const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
Group: i32 = 0,
Period: i32 = 0,
Rate: i32 = 0,
Event: []const i32 = &.{},
Round: IntMap(i32, i32) = .{},
Protect: IntMap(i32, i32) = .{},
