const std = @import("std");
Id: i32,
InstanceID: i32 = 0,
ScoreMin: i32 = 0,
ScoreMax: i32 = 0,
Reward: i32 = 0,
DifficultyOptions: []const i32 = &.{},
Desc: []const u8 = "",
