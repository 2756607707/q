const std = @import("std");
Id: i32,
Tower: i32 = 0,
PassTime: i32 = 0,
DisplayThreshold: i32 = 0,
PlayerName: []const u8 = "",
RoleList: []const []const u8 = &.{},
