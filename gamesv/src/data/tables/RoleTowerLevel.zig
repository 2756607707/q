const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const RoleTowerLevel_MaxEnergy = struct {
};

Id: i32,
GroupId: i32 = 0,
MainRoleId: i32 = 0,
FloorGroupId: i32 = 0,
InstId: i32 = 0,
PerLevels: []const std.json.Value = &.{},
SortId: i32 = 0,
TrialMainRoleId: i32 = 0,
AssistRoleIds: []const i32 = &.{},
TrialAssistRoleIds: []const i32 = &.{},
OpenTime: i32 = 0,
DefaultMaxEnergy: i32 = 0,
MaxEnergy: RoleTowerLevel_MaxEnergy = .{},
InitTokenDict: IntMap(i32, i32) = .{},
InitTime: i32 = 0,
RoleTowerLevelIcon: []const u8 = "",
VideoName: []const u8 = "",
VideoPath: []const u8 = "",
HelpId: i32 = 0,
RoleTowerRankRewardItemId: i32 = 0,
RoleTowerRankRewardItemDes: []const u8 = "",
