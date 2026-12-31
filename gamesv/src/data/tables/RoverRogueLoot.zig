const std = @import("std");
pub const RoverRogueLoot_LevelDescParamsEntry = struct {
    ArrayInt: []const i32 = &.{},
};

Id: i32,
ActivityId: i32 = 0,
MaxLevel: i32 = 0,
EffectTrigger: i32 = 0,
OutGameUnlockConditionId: i32 = 0,
RoomPassedRequired: []const i32 = &.{},
Name: []const u8 = "",
Desc: []const u8 = "",
DescParams: []const []const u8 = &.{},
LevelDesc: []const []const u8 = &.{},
LevelDescParams: []const RoverRogueLoot_LevelDescParamsEntry = &.{},
Icon: []const u8 = "",
RarityId: i32 = 0,
ApplyRoleType: i32 = 0,
ApplyRoleTypeLockDesc: std.json.Value = .null,
