const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Name: []const u8 = "",
Weather: IntMap(i32, i32) = .{},
ValidTime: []const i32 = &.{},
UnlockCondition: i32 = 0,
QuestId: i32 = 0,
BanAreaList: []const i32 = &.{},
