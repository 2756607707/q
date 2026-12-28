const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const PinballWorldConfig_CameraLocation = struct {
    X: i32 = 0,
    Y: i32 = 0,
    Z: i32 = 0,
};
pub const PinballWorldConfig_CameraRotation = struct {
    X: i32 = 0,
    Y: i32 = 0,
    Z: i32 = 0,
};

Id: i32,
MapId: i32 = 0,
ShapeWorldDaPath: []const u8 = "",
ShapeWorldBoundsDaPath: []const u8 = "",
ShapeMaterialDtPath: []const u8 = "",
EntityDtPath: []const u8 = "",
BulletDtPath: []const u8 = "",
SkillDtPath: []const u8 = "",
CameraLocation: PinballWorldConfig_CameraLocation = .{},
CameraRotation: PinballWorldConfig_CameraRotation = .{},
CameraFov: i32 = 0,
LaunchSplineYOffset: i32 = 0,
FeverBarYOffset: i32 = 0,
ForceLaunchTime: i32 = 0,
CommonBuffIconMap: IntMap(i32, []const u8) = .{},
FeverBarDissolveRange: []const f64 = &.{},
DamageResultAttrRatio: i32 = 0,
DamageResultTeamRatios: []const f64 = &.{},
DamageResultClassRatios: []const f64 = &.{},
DamageResultSkillRatio: f64 = 0,
TipsTime: IntMap(i32, i32) = .{},
RoleChargeMaxBuffId: i32 = 0,
SettleDelay: i32 = 0,
ComboEfficiencyBuffs: IntMap(i32, f64) = .{},
