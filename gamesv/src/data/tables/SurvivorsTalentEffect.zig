const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Effect: i32 = 0,
Consume: IntMap(i32, i32) = .{},
ShowType: i32 = 0,
UnlockItem: []const i32 = &.{},
Title: []const u8 = "",
Tag: []const u8 = "",
Desc: []const u8 = "",
DescParams: []const std.json.Value = &.{},
