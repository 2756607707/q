const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Type: i32 = 0,
Consume: IntMap(i32, i32) = .{},
Desc: []const u8 = "",
Params: []const i32 = &.{},
ParamDic: IntMap(i32, i32) = .{},
ShowParams: []const std.json.Value = &.{},
