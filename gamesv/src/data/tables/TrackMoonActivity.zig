const std = @import("std");
Id: i32,
ActivityReward: bool = false,
PermanentTarget: bool = false,
ActivityButtonType: i32 = 0,
RewardList: []const std.json.Value = &.{},
FocusMarkId: i32 = 0,
StageQuestTips: []const u8 = "",
StageQuestId: i32 = 0,
