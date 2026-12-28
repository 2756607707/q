const IntMap = @import("int_map.zig").IntMap;

Id: i32,
Duration: i32 = 0,
UnlockCondition: i32 = 0,
SmallIcon: []const u8 = "",
BigIcon: []const u8 = "",
ListBg: []const u8 = "",
ProgressBarColor: []const u8 = "",
NextSeasonWeights: IntMap(i32, i32) = .{},
SortId: i32 = 0,
MpcValue: i32 = 0,
