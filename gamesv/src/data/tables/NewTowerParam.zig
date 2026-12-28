const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const NewTowerParam_CostEnergy = struct {
};

CycleId: i32 = 0,
SeasonId: i32 = 0,
ActivityId: i32,
TimerId: i32 = 0,
ShowTimerId: i32 = 0,
RoleCount: i32 = 0,
DefaultMaxEnergy: i32 = 0,
MaxEnergy: IntMap(i32, i32) = .{},
DefaultCostEnergy: i32 = 0,
CostEnergy: NewTowerParam_CostEnergy = .{},
EnhanceRoleIds: []const i32 = &.{},
SpecialUpRoleIds: IntMap(i32, i32) = .{},
BurnableRoleIds: []const i32 = &.{},
SpecialBuffTimes: i32 = 0,
CycleName: []const u8 = "",
