const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

TaskId: i32,
StageId: i32 = 0,
TaskName: []const u8 = "",
SortId: i32 = 0,
TaskReward: IntMap(i32, i32) = .{},
JumpId: i32 = 0,
