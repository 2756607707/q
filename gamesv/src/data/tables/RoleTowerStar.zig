const std = @import("std");
Id: i32,
GroupId: i32 = 0,
StarIndex: i32 = 0,
Name: []const u8 = "",
Desc: []const u8 = "",
DescParam: []const []const u8 = &.{},
DetailDesc: []const u8 = "",
DetailDescParam: []const []const u8 = &.{},
