const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const Tetris_TargetResultsEntry = struct {
    MapIntInt: IntMap(i32, i32) = .{},
};
pub const Tetris_RotationConfig_ObjectCount = struct {
    Min: i32 = 0,
    Max: i32 = 0,
};
pub const Tetris_RotationConfig_RotationCount = struct {
    Min: i32 = 0,
    Max: i32 = 0,
};
pub const Tetris_RotationConfig = struct {
    Probability: i32 = 0,
    ObjectCount: Tetris_RotationConfig_ObjectCount = .{},
    RotationCount: Tetris_RotationConfig_RotationCount = .{},
};
pub const Tetris_BombConfig = struct {
    BombProbability: i32 = 0,
    SuperBombProbability: i32 = 0,
    AllBombProbability: i32 = 0,
};

Id: i32,
ActivityId: i32 = 0,
GroupId: i32 = 0,
UnlockId: i32 = 0,
Mode: i32 = 0,
TargetResult: IntMap(i32, i32) = .{},
TargetResults: []const Tetris_TargetResultsEntry = &.{},
OpenDay: i32 = 0,
DropId: i32 = 0,
BlockNum: i32 = 0,
TotalLevelName: []const u8 = "",
LevelName: []const u8 = "",
LevelDes: []const u8 = "",
ReduceDiffCnt: []const i32 = &.{},
TakeBackCnt: i32 = 0,
HelpId: i32 = 0,
FlowId: []const []const u8 = &.{},
ConditionGroup: i32 = 0,
EnableRotation: bool = false,
RotationConfig: Tetris_RotationConfig = .{},
BombConfig: Tetris_BombConfig = .{},
NeedRecord: bool = false,
