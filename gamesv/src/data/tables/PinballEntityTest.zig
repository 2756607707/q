const std = @import("std");
pub const PinballEntityTest_Location = struct {
    X: i32 = 0,
    Y: i32 = 0,
    Z: i32 = 0,
};
pub const PinballEntityTest_Rotation = struct {
    X: i32 = 0,
    Y: i32 = 0,
    Z: i32 = 0,
};

Id: i32,
MapId: i32 = 0,
KscEntityId: i32 = 0,
Location: PinballEntityTest_Location = .{},
Rotation: PinballEntityTest_Rotation = .{},
