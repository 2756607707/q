const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Level: i32,
ConditionId: i32 = 0,
Requirement: IntMap(i32, i32) = .{},
Description: []const u8 = "",
Name: []const u8 = "",
InfoPicturePath: []const u8 = "",
BuildSuccessDes: []const u8 = "",
JumpId: i32 = 0,
