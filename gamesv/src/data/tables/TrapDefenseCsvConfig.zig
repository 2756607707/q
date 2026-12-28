const std = @import("std");
pub const TrapDefenseCsvConfig_BatchesEntry = struct {
    Ids: []const i32 = &.{},
    RepeatTimes: i32 = 0,
};

Id: i32,
Batches: []const TrapDefenseCsvConfig_BatchesEntry = &.{},
