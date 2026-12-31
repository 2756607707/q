const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
GroupId: i32 = 0,
RewardItem: IntMap(i32, i32) = .{},
IsSpecial: bool = false,
