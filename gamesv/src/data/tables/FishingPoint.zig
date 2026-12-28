const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
EntityConfigId: i32 = 0,
ShowItem: i32 = 0,
GamePlayId: i32 = 0,
UnlockTech: i32 = 0,
GroupId: i32 = 0,
SceneConfigId: i32 = 0,
RewardItem: IntMap(i32, i32) = .{},
OutGrowth: IntMap(i32, i32) = .{},
DoubleRate: i32 = 0,
Count: i32 = 0,
RefreshTime: i32 = 0,
