const std = @import("std");
Id: i32,
ActivityId: i32 = 0,
TabId: i32 = 0,
ProgressType: i32 = 0,
DropId: i32 = 0,
Desc: []const u8 = "",
DescParam: []const []const u8 = &.{},
