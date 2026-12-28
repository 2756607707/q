const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
WeaponId: i32 = 0,
Quality: i32 = 0,
ConditionType: i32 = 0,
ConditionArgs: IntMap(i32, i32) = .{},
EvolveName: []const u8 = "",
UnlockDesc: []const []const u8 = &.{},
Describe: []const u8 = "",
