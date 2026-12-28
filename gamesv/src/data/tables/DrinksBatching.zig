const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const DrinksBatchingPosOnLiquid1_PosOnLiquid1Value = struct {
    ArrayInt: []const i32 = &.{},
};
pub const DrinksBatchingPosOnLiquid2_PosOnLiquid2Value = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Icon: []const u8 = "",
Name: []const u8 = "",
Flavor: IntMap(i32, i32) = .{},
MeshTagId: i32 = 0,
ScaleMap: IntMap(i32, i32) = .{},
HeighScaleMap: IntMap(i32, i32) = .{},
PosScaleMap: IntMap(i32, i32) = .{},
PosOnLiquid1: IntMap(i32, DrinksBatchingPosOnLiquid1_PosOnLiquid1Value) = .{},
PosOnLiquid2: IntMap(i32, DrinksBatchingPosOnLiquid2_PosOnLiquid2Value) = .{},
