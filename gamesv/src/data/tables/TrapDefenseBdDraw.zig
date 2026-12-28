const std = @import("std");
pub const TrapDefenseBdDraw_BdWeightsEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
DrawMode: i32 = 0,
BdWeights: []const TrapDefenseBdDraw_BdWeightsEntry = &.{},
QualityWeight: []const i32 = &.{},
MostBdBounusWeight: []const i32 = &.{},
