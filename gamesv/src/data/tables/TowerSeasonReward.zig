pub const RewardEntry = struct {
    Item1: i32 = 0,
    Item2: i32 = 0,
};

Id: i32,
Difficulty: i32 = 0,
RewardGroup: i32 = 0,
Reward: []const RewardEntry = &.{},
