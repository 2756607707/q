const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

TaskId: i32 = 0,
ActivityId: i32,
TaskName: []const u8 = "",
TaskReward: IntMap(i32, i32) = .{},
TaskRewardShow: IntMap(i32, i32) = .{},
