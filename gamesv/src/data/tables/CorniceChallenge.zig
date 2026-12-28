const std = @import("std");
pub const CorniceChallenge_RewardListEntry = struct {
    Item1: i32 = 0,
    Item2: i32 = 0,
};

Id: i32,
MarkId: i32 = 0,
SortId: i32 = 0,
ActivityId: i32 = 0,
RewardList: []const CorniceChallenge_RewardListEntry = &.{},
MaxScore: i32 = 0,
BackgroundTexture: []const u8 = "",
Title: []const u8 = "",
