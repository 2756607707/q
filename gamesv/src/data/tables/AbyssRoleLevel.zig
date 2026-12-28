const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const AbyssRoleLevel_PropEntry = struct {
    Id: i32 = 0,
    Value: f64 = 0,
    IsRatio: bool = false,
};

Id: i32,
Level: i32 = 0,
GroupId: i32 = 0,
Consume: IntMap(i32, i32) = .{},
Prop: []const AbyssRoleLevel_PropEntry = &.{},
PluginNum: i32 = 0,
