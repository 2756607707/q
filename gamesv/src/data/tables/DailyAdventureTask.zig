const IntMap = @import("int_map.zig").IntMap;

TaskId: i32,
TaskReward: IntMap(i32, i32) = .{},
