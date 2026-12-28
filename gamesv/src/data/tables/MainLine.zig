const std = @import("std");
Id: i32,
TaskId: i32 = 0,
PrevTaskId: i32 = 0,
Icon: []const u8 = "",
UnlockTip: []const u8 = "",
TaskName: []const u8 = "",
TaskType: i32 = 0,
