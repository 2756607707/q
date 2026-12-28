const AchievementInfo = @This();
const std = @import("std");

pub const default: AchievementInfo = .{};
pub const data_path = "achievement_info";

pub const AchievementState = struct {
    id: i32,
    finish_time: u32 = 0,
    received: bool = false,
    cur: i32 = 0,
    total: i32 = 1,
};

pub const GroupState = struct {
    id: i32,
    finish_time: u32 = 0,
    received: bool = false,
};

achievements: []AchievementState = &.{},
groups: []GroupState = &.{},
