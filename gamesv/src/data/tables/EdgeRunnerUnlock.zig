const std = @import("std");
Id: i32,
ActivityId: i32 = 0,
ConditionGroup: i32 = 0,
PreConditionGroup: i32 = 0,
RecommendTask: []const i32 = &.{},
