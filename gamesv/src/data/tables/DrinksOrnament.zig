const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const DrinksOrnamentLocation_LocationValue = struct {
    ArrayInt: []const i32 = &.{},
};
pub const DrinksOrnamentRotation_RotationValue = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
Name: []const u8 = "",
Icon: []const u8 = "",
Mesh: []const u8 = "",
Scale: IntMap(i32, i32) = .{},
Location: IntMap(i32, DrinksOrnamentLocation_LocationValue) = .{},
Rotation: IntMap(i32, DrinksOrnamentRotation_RotationValue) = .{},
MeshTagId: i32 = 0,
