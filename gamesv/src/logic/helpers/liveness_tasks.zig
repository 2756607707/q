// Daily liveness task progress mapping. Targets are taken from the
// official Chinese task names in LivenessTask.json (e.g. "累计击败15个敌人"
// -> 15). Tasks with no name-derived counter keep the legacy "unlocked =
// finished" behaviour.
const std = @import("std");
const daily_progress = @import("daily_progress.zig");

pub const Spec = struct {
    task_id: i32,
    counter: daily_progress.Kind,
    target: i32,
};

pub const specs = [_]Spec{
    // 100 登录游戏 / 101 完成1次日常任务: no server counter; treated as
    // unlocked-on-login (legacy behaviour).
    .{ .task_id = 111, .counter = .collect, .target = 5 },
    .{ .task_id = 116, .counter = .kill, .target = 15 },
    .{ .task_id = 121, .counter = .chest, .target = 1 },
    .{ .task_id = 123, .counter = .beacon, .target = 1 },
    .{ .task_id = 107, .counter = .echo_levelup, .target = 1 },
    .{ .task_id = 108, .counter = .echo_tune, .target = 1 },
    .{ .task_id = 110, .counter = .echo_gain, .target = 1 },
    .{ .task_id = 115, .counter = .item_use, .target = 1 },
    .{ .task_id = 120, .counter = .role_levelup, .target = 1 },
    .{ .task_id = 129, .counter = .rogue_clear, .target = 1 },
    .{ .task_id = 128, .counter = .tower_floor, .target = 1 },
    .{ .task_id = 124, .counter = .quest_tide, .target = 1 },
    .{ .task_id = 125, .counter = .quest_story, .target = 1 },
    .{ .task_id = 126, .counter = .quest_hazard, .target = 1 },
    .{ .task_id = 104, .counter = .tacet_field, .target = 1 },
    .{ .task_id = 117, .counter = .variation_skill, .target = 3 },
    .{ .task_id = 118, .counter = .dodge_counter, .target = 1 },
    .{ .task_id = 119, .counter = .liberation_skill, .target = 3 },
};

/// 127「累计消耗180点结晶波片」reads the daily waveplate meter that
/// ResetInfo already keeps (waveplate_spent_today), so it is handled inline
/// by the liveness refresh instead of the counter table.
pub const waveplate_task_id: i32 = 127;
pub const waveplate_task_target: i32 = 180;

/// Daily pool membership per LivenessTask.json UpdateType:
///   0 = mandatory band (always selected while its unlock condition holds)
///   1 = regular random band
///   2 = exploration band, only while no tracked area has reached 80%
///   3 = high-tier band, drawn after its UnlockCondition is met
/// The 13-task rotation therefore draws from all four bands; the per-band
/// rules live in `liveness.zig:selectTasks`.
pub fn entersDailyPool(update_type: i32) bool {
    return update_type == 0 or update_type == 1 or update_type == 2 or update_type == 3;
}

pub fn specFor(task_id: i32) ?*const Spec {
    for (&specs) |*spec| {
        if (spec.task_id == task_id) return spec;
    }
    return null;
}
