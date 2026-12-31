const BattlePassInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: BattlePassInfo = .{};
pub const data_path = "battle_pass_info";

pub const TakenReward = struct {
    level: i32,
    item_id: i32,
    bp_type: i32,
};

level: i32 = 0,
exp: i32 = 0,
week_exp: i32 = 0,
day_index: i64 = -1,
week_index: i64 = -1,
begin_time: i64 = 0,
taken_rewards: []TakenReward = &.{},
taken_tasks: []i32 = &.{},
had_enter: bool = false,
pay_status: i32 = 0,

pub fn isRewardTaken(info: BattlePassInfo, level: i32, item_id: i32, bp_type: i32) bool {
    for (info.taken_rewards) |taken| {
        if (taken.level == level and taken.item_id == item_id and taken.bp_type == bp_type) return true;
    }
    return false;
}

pub fn markRewardTaken(info: *BattlePassInfo, gpa: Allocator, level: i32, item_id: i32, bp_type: i32) !bool {
    if (info.isRewardTaken(level, item_id, bp_type)) return false;

    const new_rewards = try gpa.alloc(TakenReward, info.taken_rewards.len + 1);
    @memcpy(new_rewards[0..info.taken_rewards.len], info.taken_rewards);
    new_rewards[info.taken_rewards.len] = .{ .level = level, .item_id = item_id, .bp_type = bp_type };
    if (info.taken_rewards.len != 0) gpa.free(info.taken_rewards);
    info.taken_rewards = new_rewards;
    return true;
}

pub fn isTaskTaken(info: BattlePassInfo, task_id: i32) bool {
    for (info.taken_tasks) |taken_id| {
        if (taken_id == task_id) return true;
    }
    return false;
}

pub fn markTaskTaken(info: *BattlePassInfo, gpa: Allocator, task_id: i32) !bool {
    if (info.isTaskTaken(task_id)) return false;

    const new_tasks = try gpa.alloc(i32, info.taken_tasks.len + 1);
    @memcpy(new_tasks[0..info.taken_tasks.len], info.taken_tasks);
    new_tasks[info.taken_tasks.len] = task_id;
    if (info.taken_tasks.len != 0) gpa.free(info.taken_tasks);
    info.taken_tasks = new_tasks;
    return true;
}

/// Adds battle pass exp and levels up while the exp reaches the per-level
/// requirement, capped at level_limit. Remaining exp is kept below the cap.
pub fn addExp(info: *BattlePassInfo, amount: i32, level_up_exp: i32, level_limit: i32) void {
    if (amount <= 0) return;
    if (level_up_exp <= 0 or info.level >= level_limit) return;

    info.exp = info.exp +| amount;
    while (info.level < level_limit and info.exp >= level_up_exp) {
        info.exp -= level_up_exp;
        info.level += 1;
    }
    if (info.level >= level_limit) info.exp = 0;
}

pub fn resetSeason(info: *BattlePassInfo, gpa: Allocator, initial_level: i32) void {
    if (info.taken_rewards.len != 0) {
        gpa.free(info.taken_rewards);
        info.taken_rewards = &.{};
    }
    if (info.taken_tasks.len != 0) {
        gpa.free(info.taken_tasks);
        info.taken_tasks = &.{};
    }
    info.level = initial_level;
    info.exp = 0;
    info.week_exp = 0;
    info.pay_status = 0;
    info.had_enter = false;
}

pub fn deinit(info: BattlePassInfo, gpa: Allocator) void {
    if (info.taken_rewards.len != 0) gpa.free(info.taken_rewards);
    if (info.taken_tasks.len != 0) gpa.free(info.taken_tasks);
}
