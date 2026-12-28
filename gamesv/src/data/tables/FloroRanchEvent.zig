const std = @import("std");
Id: i32,
ActivityId: i32 = 0,
Unique: i32 = 0,
Title: []const u8 = "",
Desc: []const u8 = "",
Choice: []const i32 = &.{},
Rate: i32 = 0,
