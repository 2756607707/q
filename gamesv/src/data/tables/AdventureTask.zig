const IntMap = @import("int_map.zig").IntMap;
const std = @import("std");
Id: i32,
ChapterId: i32 = 0,
TaskText: []const u8 = "",
RecordId: []const i32 = &.{},
NeedProgress: i32 = 0,
DropIds: i32 = 0,
PathId: i32 = 0,
JumpTo: IntMap(i32, std.json.Value) = .{},
