const std = @import("std");
Id: i32,
ActivityId: i32 = 0,
Challenges: []const i32 = &.{},
PreviousGroup: i32 = 0,
OpenDay: i32 = 0,
LevelTitle: []const u8 = "",
ReduceDiffCnt: []const i32 = &.{},
