const RogueWeeklyState = @This();
const std = @import("std");

pub const default: RogueWeeklyState = .{};
pub const data_path = "rogue_weekly_info";

cycle_id: i32 = 0,
claimed_ids: []const i32 = &.{},

pub fn isClaimed(info: RogueWeeklyState, id: i32) bool {
    for (info.claimed_ids) |claimed| {
        if (claimed == id) return true;
    }
    return false;
}
