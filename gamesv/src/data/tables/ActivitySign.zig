Id: i32,
Type: i32 = 0,
SignRewards: []SignReward = &.{},
FreeDropId: i32 = 0,

pub const SignReward = struct {
    ItemId: i32 = 0,
    Count: i32 = 0,
};
