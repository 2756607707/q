const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
GainingType: i32 = 0,
Buffs: []const i32 = &.{},
TowerTypeFilter: []const i32 = &.{},
MonsterTypeFilter: []const i32 = &.{},
Params: []const i32 = &.{},
MapParams: IntMap(i32, i32) = .{},
