const std = @import("std");
WaveId: i32,
RefreshType: i32 = 0,
RefreshGroupId: i32 = 0,
BuffGateBornGroup: i32 = 0,
ConditionId: i32 = 0,
Weight: i32 = 0,
BornTrack: i32 = 0,
BornDistance: []const i32 = &.{},
