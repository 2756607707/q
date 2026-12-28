const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const SpringFestivalAreaDefaultFurnitures_DefaultFurnituresValue = struct {
    ArrayInt: []const i32 = &.{},
};
pub const SpringFestivalArea_CameraLocation = struct {
    X: f64 = 0,
    Y: f64 = 0,
    Z: f64 = 0,
};
pub const SpringFestivalArea_CameraRotator = struct {
    X: f64 = 0,
    Y: f64 = 0,
    Z: f64 = 0,
};
pub const SpringFestivalArea_TeleportLocation = struct {
    X: f64 = 0,
    Y: f64 = 0,
    Z: f64 = 0,
};
pub const SpringFestivalArea_TeleportRotator = struct {
    X: i32 = 0,
    Y: i32 = 0,
    Z: f64 = 0,
};

Id: i32,
Floor: i32 = 0,
ActivityId: i32 = 0,
MaxAtmosphere: i32 = 0,
SlotEntityIds: []const i32 = &.{},
QuestId: i32 = 0,
NodeId: i32 = 0,
AtmosphereLevelId: i32 = 0,
DefaultFurnitures: IntMap(i32, SpringFestivalAreaDefaultFurnitures_DefaultFurnituresValue) = .{},
CameraLocation: SpringFestivalArea_CameraLocation = .{},
CameraRotator: SpringFestivalArea_CameraRotator = .{},
CameraFov: i32 = 0,
CameraList: []const i32 = &.{},
AreaName: []const u8 = "",
AreaDescription: []const u8 = "",
AreaFinishedSmallIcon: []const u8 = "",
AreaUnFinishedSmallIcon: []const u8 = "",
AreaFinishedBigIcon: []const u8 = "",
AreaUnFinishedBigIcon: []const u8 = "",
MaxSlotCount: i32 = 0,
RangeEntityList: []const i32 = &.{},
TeleportLocation: SpringFestivalArea_TeleportLocation = .{},
TeleportRotator: SpringFestivalArea_TeleportRotator = .{},
