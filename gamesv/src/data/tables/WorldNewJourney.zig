const std = @import("std");
const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Sort: i32 = 0,
SourceType: i32 = 0,
SourceId: i32 = 0,
SourceTitle: []const u8 = "",
SourceDesc: []const u8 = "",
ConditionId: i32 = 0,
JumpTo: IntMap(i32, std.json.Value) = .{},
