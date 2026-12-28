const std = @import("std");
pub const DangoBrawlObjectTemplate_LinkCenterOffset = struct {
    X: f64 = 0,
    Y: i32 = 0,
};
pub const DangoBrawlObjectTemplate_ShapeCellsEntry = struct {
    X: i32 = 0,
    Y: i32 = 0,
};
pub const DangoBrawlObjectTemplate_StarCellsEntry = struct {
    X: i32 = 0,
    Y: i32 = 0,
};

Id: i32,
SubType: []const u8 = "",
DataId: i32 = 0,
LinkCenterOffset: DangoBrawlObjectTemplate_LinkCenterOffset = .{},
ShapeCells: []const DangoBrawlObjectTemplate_ShapeCellsEntry = &.{},
StarCells: []const DangoBrawlObjectTemplate_StarCellsEntry = &.{},
