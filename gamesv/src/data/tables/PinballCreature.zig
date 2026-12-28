const std = @import("std");
Id: i32,
KscEntityId: i32 = 0,
AttrId: i32 = 0,
BornBuff: []const std.json.Value = &.{},
SummonBuffId: i32 = 0,
SummonLifeInherit: i32 = 0,
