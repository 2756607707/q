const std = @import("std");
Id: i32,
LevelId: i32 = 0,
Name: []const u8 = "",
Desc: []const u8 = "",
Strongholds: []const i32 = &.{},
RecommendLevels: []const i32 = &.{},
IconPath: []const u8 = "",
UiPos: i32 = 0,
