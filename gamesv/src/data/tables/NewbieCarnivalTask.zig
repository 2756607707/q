const std = @import("std");
TaskId: i32,
TaskType: i32 = 0,
ActivityId: i32 = 0,
TaskName: []const u8 = "",
JumpConditionGroups: []const std.json.Value = &.{},
JumpConditionGroup: i32 = 0,
TaskReward: i32 = 0,
JumpId: i32 = 0,

