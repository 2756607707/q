const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
DrinkId: i32 = 0,
DrinkIcon: []const u8 = "",
DrinkName: []const u8 = "",
QTENum: i32 = 0,
Flavor: IntMap(i32, i32) = .{},
EffectId: i32 = 0,
