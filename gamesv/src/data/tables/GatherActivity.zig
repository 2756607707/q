const IntMap = @import("int_map.zig").IntMap;

Id: i32,
PlayTask: i32 = 0,
TaskClue: []const u8 = "",
SubmitItem: IntMap(i32, i32) = .{},
Reward: i32 = 0,
LocationEntityConfigId: i32 = 0,
MarkId: i32 = 0,
RewardItem: IntMap(i32, i32) = .{},
