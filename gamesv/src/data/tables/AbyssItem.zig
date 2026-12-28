const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

pub const AbyssItem_LevelDescStrArrayEntry = struct {
    ArrayString: []const []const u8 = &.{},
};
pub const AbyssItem_PropEntry = struct {
    Id: i32 = 0,
    Value: i32 = 0,
    IsRatio: bool = false,
};
pub const AbyssItem_CertainTag = struct {
};

Id: i32,
ActivityId: i32 = 0,
SlotType: i32 = 0,
QualityId: i32 = 0,
BelongLittleRole: i32 = 0,
PassiveBuffShowName: []const u8 = "",
PassiveBuffShowDesc: []const u8 = "",
LevelDescStrArray: []const AbyssItem_LevelDescStrArrayEntry = &.{},
AbyssBuff: []const i32 = &.{},
AbyssPhantomBuff: []const i32 = &.{},
Prop: []const AbyssItem_PropEntry = &.{},
AttributesDescription: []const u8 = "",
AddTag: IntMap(i32, i32) = .{},
CertainTag: AbyssItem_CertainTag = .{},
AddProp: []const std.json.Value = &.{},
Name: []const u8 = "",
TypeDescription: []const u8 = "",
BgDescription: []const u8 = "",
Icon: []const u8 = "",
IconMiddle: []const u8 = "",
IconSmall: []const u8 = "",
Mesh: []const u8 = "",
