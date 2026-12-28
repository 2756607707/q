const std = @import("std");
BuffId: i32,
Sort: i32 = 0,
BuffIcon: []const u8 = "",
BuffName: []const u8 = "",
BuffDesc: []const u8 = "",
BuffParam: []const std.json.Value = &.{},
BuffType: i32 = 0,
