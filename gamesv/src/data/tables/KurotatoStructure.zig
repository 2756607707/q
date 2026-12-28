const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
BasicProperty: i32 = 0,
TemplateId: i32 = 0,
SimpleCombatSubtypeId: i32 = 0,
Deathrattles: []const i32 = &.{},
Type: []const u8 = "",
Param1: []const u8 = "",
Param2: []const u8 = "",
Param3: []const u8 = "",
Param4: []const u8 = "",
Param5: []const u8 = "",
Param6: []const u8 = "",
InheritScale: std.json.Value = .null,
InheritSource: IntMap(i32, i32) = .{},
