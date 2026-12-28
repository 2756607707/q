const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Title: []const u8 = "",
Content: []const u8 = "",
UnlockCondition: i32 = 0,
Guaranteed: bool = false,
JumpType: i32 = 0,
JumpParam: i32 = 0,
CapacityMap: IntMap(i32, i32) = .{},
Consume: IntMap(i32, i32) = .{},
Star: i32 = 0,
EntrustType: i32 = 0,
IdeaSuccRatio: IntMap(i32, i32) = .{},
IdeaSuccMul: []const i32 = &.{},
AttributionSuccRatio: []const i32 = &.{},
AttributeMaxValue: i32 = 0,
InvestLimit: i32 = 0,
