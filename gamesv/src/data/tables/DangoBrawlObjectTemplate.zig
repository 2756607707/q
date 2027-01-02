const std = @import("std");

pub const DangoBrawlObjectTemplate_Cell = struct {
    X: i32 = 0,
    Y: i32 = 0,
};

// LinkCenterOffset carries half-cell offsets (-0.5 on two rows), so it needs a
// signed float while ShapeCells/StarCells stay integral.
pub const DangoBrawlObjectTemplate_Offset = struct {
    X: f32 = 0,
    Y: f32 = 0,
};

Id: i32,
SubType: []const u8 = "",
DataId: i32 = 0,
LinkCenterOffset: DangoBrawlObjectTemplate_Offset = .{},
ShapeCells: []const DangoBrawlObjectTemplate_Cell = &.{},
StarCells: []const DangoBrawlObjectTemplate_Cell = &.{},
