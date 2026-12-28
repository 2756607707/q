const std = @import("std");
Id: i32,
Level: i32 = 0,
Wave: i32 = 0,
WaveType: i32 = 0,
WaveCondition: i32 = 0,
ConditionSpawnIds: []const std.json.Value = &.{},
MonsterSpawnGroup: []const i32 = &.{},
