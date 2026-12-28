pub const RewardEntry = struct {
    Item1: i32 = 0,
    Item2: i32 = 0,
};

Id: i32,
ActivityId: i32 = 0,
Rewards: []const RewardEntry = &.{},
