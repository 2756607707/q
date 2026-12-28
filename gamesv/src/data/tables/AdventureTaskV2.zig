const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
TaskText: []const u8 = "",
ChapterId: i32 = 0,
DropId: i32 = 0,
JumpTo: IntMap(i32, []const u8) = .{},
TaskType: i32 = 0,
