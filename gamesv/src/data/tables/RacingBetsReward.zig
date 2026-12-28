const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
SeasonId: i32 = 0,
Index: i32 = 0,
RewardName: []const u8 = "",
ResetType: i32 = 0,
RewardType: i32 = 0,
TargetReward: IntMap(i32, i32) = .{},
