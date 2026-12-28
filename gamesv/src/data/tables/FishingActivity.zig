const std = @import("std");
ActivityId: i32,
TimeQuantumId: i32 = 0,
MilestonItemId: i32 = 0,
PreviewWeaponId: i32 = 0,
RecommendQuestId: i32 = 0,
RecommendQuestLinkList: []const i32 = &.{},
RecommendQuestLabel: []const u8 = "",
