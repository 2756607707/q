const std = @import("std");
TaskId: i32,
Step: i32 = 0,
TaskName: []const u8 = "",
TaskReward: i32 = 0,
JumpId: i32 = 0,
