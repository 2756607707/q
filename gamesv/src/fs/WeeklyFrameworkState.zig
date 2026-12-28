const WeeklyFrameworkState = @This();
const std = @import("std");

pub const default: WeeklyFrameworkState = .{};
pub const data_path = "weekly_framework_info";

week_index: i64 = -1,
claimed_ids: []i32 = &.{},
