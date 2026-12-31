const std = @import("std");

Id: i32,
OpponentId: i32 = 0,
ModeId: i32 = 0,
RewardId: i32 = 0,
UnlockId: []const i32 = &.{},
UnlockDesc: []const u8 = "",
