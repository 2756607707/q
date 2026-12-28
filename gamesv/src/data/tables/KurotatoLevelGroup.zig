const std = @import("std");
GroupId: i32 = 0,
ActivityId: i32,
PerId: i32 = 0,
LevelId: i32 = 0,
Name: []const u8 = "",
TitleBg: []const u8 = "",
DifficultyGroup: []const i32 = &.{},
SecondGroup: []const i32 = &.{},
