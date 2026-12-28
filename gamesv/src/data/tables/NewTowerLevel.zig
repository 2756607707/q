const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Param: i32 = 0,
InstId: i32 = 0,
Cond: i32 = 0,
MaxLoopCount: i32 = 0,
TeamLimit: i32 = 0,
Diff: i32 = 0,
NewTowerBuffs: []const i32 = &.{},
NewTowerBuffCount: i32 = 0,
SpecialBuffs: []const i32 = &.{},
SpecialBuffCount: i32 = 0,
ScoreLevelRule: IntMap(i32, i32) = .{},
