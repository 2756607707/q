const std = @import("std");
Id: i32,
MapId: i32 = 0,
BigMapDefaultScale: i32 = 0,
BigMapMinScale: i32 = 0,
BigMapMaxScale: i32 = 0,
TileRange: []const []const u8 = &.{},
MapName: []const u8 = "",
