const std = @import("std");
pub const TetrisShapeConfig_Shape_GridsEntry_Block = struct {
    StyleName: []const u8 = "",
};
pub const TetrisShapeConfig_Shape_GridsEntry = struct {
    Block: TetrisShapeConfig_Shape_GridsEntry_Block = .{},
};
pub const TetrisShapeConfig_Shape_BoardSize = struct {
    X: i32 = 0,
    Y: i32 = 0,
};
pub const TetrisShapeConfig_Shape = struct {
    Grids: []const TetrisShapeConfig_Shape_GridsEntry = &.{},
    BoardSize: TetrisShapeConfig_Shape_BoardSize = .{},
};

Id: i32,
Name: []const u8 = "",
LogicType: []const u8 = "",
Shape: TetrisShapeConfig_Shape = .{},
