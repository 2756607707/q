const std = @import("std");
pub const DangoBrawlLevel_ItemListEntry_Transform_Position = struct {
    X: i32 = 0,
    Y: i32 = 0,
};
pub const DangoBrawlLevel_ItemListEntry_Transform = struct {
    Position: DangoBrawlLevel_ItemListEntry_Transform_Position = .{},
    Rotation: i32 = 0,
};
pub const DangoBrawlLevel_ItemListEntry = struct {
    Id: i32 = 0,
    Type: []const u8 = "",
    SubType: []const u8 = "",
    DataId: i32 = 0,
    Direction: i32 = 0,
    TemplateId: i32 = 0,
    Transform: DangoBrawlLevel_ItemListEntry_Transform = .{},
};

Id: i32,
ItemList: []const DangoBrawlLevel_ItemListEntry = &.{},
