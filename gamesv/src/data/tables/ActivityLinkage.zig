const IntMap = @import("int_map.zig").IntMap;

Id: i32,
ActivityId: i32 = 0,
Index: i32 = 0,
TabName: []const u8 = "",
Show: bool = false,
Reward: IntMap(i32, i32) = .{},
Rank: i32 = 0,
BgImage: []const u8 = "",
SmallImage: []const u8 = "",
