const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const FishingQteConfig_InvalidAreaEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Comment: []const u8 = "",
RandomArea: []const i32 = &.{},
InvalidArea: []const FishingQteConfig_InvalidAreaEntry = &.{},
MaxScore: i32 = 0,
HitAreaScore: i32 = 0,
PerfectSize: i32 = 0,
PerfectAppearRate: IntMap(i32, i32) = .{},
PerfectScore: i32 = 0,
CursorSpeed: IntMap(i32, i32) = .{},
HitColdTime: i32 = 0,
ScoreUp: i32 = 0,
MultiBoxGroup: i32 = 0,
HiddenInterval: []const i32 = &.{},
RouletteRotateSpeed: IntMap(i32, i32) = .{},
MistakeScore: i32 = 0,
IsAnticlockwise: bool = false,
RefreshType: i32 = 0,
