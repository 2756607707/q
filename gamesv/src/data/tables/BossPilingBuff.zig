const std = @import("std");
Id: i32,
BuffId: i64 = 0,
Name: []const u8 = "",
Icon: []const u8 = "",
Quality: i32 = 0,
Desc: []const u8 = "",
DescArgs: []const []const u8 = &.{},
