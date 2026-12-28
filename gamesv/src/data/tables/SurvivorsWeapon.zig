const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
UnlockConditionId: i32 = 0,
Maxlevel: i32 = 0,
BindWeaponsId: []const i32 = &.{},
EvolveIds: IntMap(i32, i32) = .{},
Name: []const u8 = "",
Icon: []const u8 = "",
SortId: i32 = 0,
RecommendProperty: []const std.json.Value = &.{},
PropertyList: []const i32 = &.{},
TemplateId: i32 = 0,
