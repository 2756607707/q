const IntMap = @import("int_map.zig").IntMap;

TaskId: i32,
TaskName: []const u8 = "",
UpdateType: i32 = 0,
TaskReward: IntMap(i32, i32) = .{},
TaskFunc: []const []const u8 = &.{},
UnlockCondition: i64 = 0,
SortRank: i32 = 0,
AccessId: i32 = 0,
