const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
LevelId: i32 = 0,
InstId: i32 = 0,
PreLevel: IntMap(i32, i32) = .{},
Difficulty: i32 = 0,
StarLevel: i32 = 0,
JsonId: i32 = 0,
RatingJudNew: []const i32 = &.{},
LockTips: []const u8 = "",
Guide: []const i32 = &.{},
