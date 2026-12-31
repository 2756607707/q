const IntMap = @import("int_map.zig").IntMap;
const PropValue = @import("PropValue.zig");

Id: i32,
GroupId: i32,
GroupIndex: i32,
BuffIds: []const i64,
ActivateConsume: IntMap(i32, i32),
AddProp: []const PropValue,
NodeType: i32 = 0,
NodeIndex: []const u8 = "",
NodeName: []const u8 = "",
AttributesDescription: []const u8 = "",
BgDescription: []const u8 = "",
AttributesDescriptionParams: []const []const u8 = &.{},
NodeIcon: []const u8 = "",
