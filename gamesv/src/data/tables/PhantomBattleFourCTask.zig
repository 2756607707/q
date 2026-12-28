const std = @import("std");
CardId: i32,
CoreDesc: []const u8 = "",
TaskDesc: []const u8 = "",
ConditionList: []const i32 = &.{},
TaskDescConditionId: i32 = 0,
