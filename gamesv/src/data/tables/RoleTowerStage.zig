const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Stage: i32 = 0,
LevelPlayId: i32 = 0,
RoleTowerStageName: []const u8 = "",
RoleTowerStageIcon: []const u8 = "",
RoleTowerStageIconBg: []const u8 = "",
RoleTowerStageDesc: []const u8 = "",
RoleTowerStageDescParam: []const []const u8 = &.{},
StarUpPreview: []const i32 = &.{},
RecommendTokenIds: []const i32 = &.{},
FatigueCost: i32 = 0,
TokenPreview: IntMap(i32, i32) = .{},
NextTokenDes: i32 = 0,
NextStarDes: i32 = 0,
