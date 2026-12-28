const IntMap = @import("int_map.zig").IntMap;

TaskId: i32,
TaskName: []const u8,
UpdateType: i32,
TaskReward: IntMap(i32, i32),
JumpId: i32,
