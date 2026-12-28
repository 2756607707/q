const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const FurniturePresetConfigFurniturePlaceInfo_FurniturePlaceInfoValue = struct {
    ArrayInt: []const i32 = &.{},
};

AreaId: i32,
Name: []const u8 = "",
Icon: []const u8 = "",
FurniturePlaceInfo: IntMap(i32, FurniturePresetConfigFurniturePlaceInfo_FurniturePlaceInfoValue) = .{},
