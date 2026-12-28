const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
RoadType: i32 = 0,
Layer: i32 = 0,
Floor: i32 = 0,
LayerType: i32 = 0,
AiTeamLevel: i32 = 0,
FinishReward: i32 = 0,
FinishRewardItem: IntMap(i32, i32) = .{},
