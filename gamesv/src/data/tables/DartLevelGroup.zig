const std = @import("std");

Id: i32,
MapMarkId: i32 = 0,
LevelGroup: []const i32 = &.{},
LevelName: []const u8 = "",
LevelDesc: []const u8 = "",
IconPath: []const u8 = "",
OpponentLevelDesc: []const u8 = "",
