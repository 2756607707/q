const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
BattleScoreName: []const u8 = "",
IsTotalRatio: bool = false,
BaseTitle: []const u8 = "",
Title: IntMap(i32, []const u8) = .{},
