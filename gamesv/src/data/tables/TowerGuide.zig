const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Difficulty: i32 = 0,
RewardItem: IntMap(i32, i32) = .{},
TrialRoleId: i32 = 0,
MapMark: i32 = 0,
