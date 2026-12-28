const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
InitWeapon: i32 = 0,
TrialRoleId: i32 = 0,
UnlockConditionId: i32 = 0,
Maxlevel: i32 = 0,
EvolveIds: IntMap(i32, i32) = .{},
SortId: i32 = 0,
RecommendProperty: []const i32 = &.{},
PropertyList: []const i32 = &.{},
TemplateId: i32 = 0,
PropId: i32 = 0,
