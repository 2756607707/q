const IntMap = @import("int_map.zig").IntMap;

BattlePassId: i32,
Level: i32,
FreeReward: IntMap(i32, i32),
PayReward: IntMap(i32, i32),
IsMilestone: bool = false,
IsRemind: bool = false,
