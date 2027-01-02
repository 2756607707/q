const std = @import("std");

pub const DangoBrawlLevel_Pos = struct {
    X: i32 = 0,
    Y: i32 = 0,
};

pub const DangoBrawlLevel_Transform = struct {
    Position: DangoBrawlLevel_Pos = .{},
    Rotation: i32 = 0,
};

pub const DangoBrawlLevel_Item = struct {
    Id: i32 = 0,
    Type: []const u8 = "",
    Transform: DangoBrawlLevel_Transform = .{},
    SubType: []const u8 = "",
    DataId: i32 = 0,
    Direction: i32 = 0,
    TemplateId: i32 = 0,
};

Id: i32,
ItemList: []const DangoBrawlLevel_Item = &.{},
