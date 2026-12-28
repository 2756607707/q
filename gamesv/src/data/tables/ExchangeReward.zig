const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
SharedId: i32,
MaxCount: i32,
Cost: IntMap(i32, i32),
RewardId: IntMap(i32, i32),
RewardIdCalabash: IntMap(i32, i32),
PreviewReward: std.json.Value = .null,
