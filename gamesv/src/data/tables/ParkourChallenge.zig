const IntMap = @import("int_map.zig").IntMap;

pub const ParkourChallenge_RewardListEntry = struct {
    Item1: i32 = 0,
    Item2: i32 = 0,
};

Id: i32,
MarkId: i32 = 0,
BackGroundTexture: []const u8 = "",
Title: []const u8 = "",
LevelPlayId: i32 = 0,
Rewards: IntMap(i32, i32) = .{},
RewardList: []const ParkourChallenge_RewardListEntry = &.{},
LocationEntityConfigId: i32 = 0,
