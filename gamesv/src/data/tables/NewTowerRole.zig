const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const NewTowerRole_AddBuffsEntry = struct {
    ArrayLong: []const i64 = &.{},
};

Id: i32,
AddBuffs: []const NewTowerRole_AddBuffsEntry = &.{},
TemplateRoleId: i32 = 0,
EnhanceSkillDesc: IntMap(i32, []const u8) = .{},
EnhanceSkillDescParam: std.json.Value = .null,
TemplateDesc: []const u8 = "",
