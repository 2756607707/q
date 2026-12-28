const std = @import("std");
Id: i32,
MonsterIds: []const i32 = &.{},
WaypointIds: []const i32 = &.{},
WaypointLoop: []const std.json.Value = &.{},
