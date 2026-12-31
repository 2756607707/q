const IntMap = @import("int_map.zig").IntMap;
const PropValue = @import("PropValue.zig");

const std = @import("std");
Id: i32,
SkillId: i32,
NodeIndex: i32,
NodeGroup: i32,
NodeType: i32,
Consume: IntMap(i32, i32),
Condition: []const i32,
UnLockCondition: i32,
Property: []const PropValue,
ParentNodes: []const i32 = &.{},
Coordinate: i32 = 0,
SkillBranchIds: []const i32 = &.{},
SkillBranchDescList: []const std.json.Value = &.{},
PropertyNodeTitle: []const u8 = "",
PropertyNodeDescribe: []const u8 = "",
PropertyNodeParam: []const []const u8 = &.{},
PropertyNodeIcon: []const u8 = "",
