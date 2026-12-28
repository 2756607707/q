const LivenessInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: LivenessInfo = .{};
pub const data_path = "liveness_info";

pub const TaskState = struct {
    id: i32,
    current: i32 = 0,
    target: i32 = 1,
    finished: bool = false,
    taken: bool = false,
};

liveness_count: i32 = 0,
// Daily progress counters fed by server-side gameplay events (kill/collect/
// chest/echo/upgrade/quest/beacon...). Reset with the daily rotation.
kill_count: i32 = 0,
collect_count: i32 = 0,
chest_count: i32 = 0,
beacon_count: i32 = 0,
echo_gain_count: i32 = 0,
echo_levelup_count: i32 = 0,
echo_tune_count: i32 = 0,
weapon_levelup_count: i32 = 0,
role_levelup_count: i32 = 0,
item_use_count: i32 = 0,
quest_tide_count: i32 = 0,
quest_story_count: i32 = 0,
quest_hazard_count: i32 = 0,
tower_floor_count: i32 = 0,
rogue_clear_count: i32 = 0,
daily_task_claim_count: i32 = 0,
// Combat-behaviour counters (变奏技能 / 闪避或逆势回击 / 共鸣解放).
variation_skill_count: i32 = 0,
dodge_counter_count: i32 = 0,
liberation_skill_count: i32 = 0,
// Tacet-field challenge clears (无音区挑战).
tacet_field_count: i32 = 0,
// Gacha pulls (唤取).
gacha_pull_count: i32 = 0,
// Items obtained through synthesis or cooking (合成/烹饪获得道具).
craft_item_count: i32 = 0,
// Completed synthesis/cooking operations (进行N次合成 achievements).
craft_operation_count: i32 = 0,
rewarded: []i32 = &.{},
tasks: []TaskState = &.{},
selected_task_ids: []i32 = &.{},
selected_day: i64 = -1,
last_reset_day: i64 = 0,

pub fn isRewarded(info: LivenessInfo, id: i32) bool {
    for (info.rewarded) |rewarded_id| {
        if (rewarded_id == id) return true;
    }
    return false;
}

pub fn markRewarded(info: *LivenessInfo, gpa: Allocator, id: i32) !bool {
    if (info.isRewarded(id)) return false;

    const new_ids = try gpa.alloc(i32, info.rewarded.len + 1);
    @memcpy(new_ids[0..info.rewarded.len], info.rewarded);
    new_ids[info.rewarded.len] = id;

    if (info.rewarded.len != 0) gpa.free(info.rewarded);
    info.rewarded = new_ids;
    return true;
}

pub fn ensureTask(info: *LivenessInfo, gpa: Allocator, id: i32) !*TaskState {
    for (info.tasks) |*task| {
        if (task.id == id) return task;
    }

    const new_tasks = try gpa.alloc(TaskState, info.tasks.len + 1);
    @memcpy(new_tasks[0..info.tasks.len], info.tasks);
    new_tasks[info.tasks.len] = .{ .id = id };

    if (info.tasks.len != 0) gpa.free(info.tasks);
    info.tasks = new_tasks;
    return &info.tasks[info.tasks.len - 1];
}

pub fn resetDaily(info: *LivenessInfo, gpa: Allocator) !void {
    if (info.rewarded.len != 0) {
        gpa.free(info.rewarded);
        info.rewarded = &.{};
    }
    if (info.tasks.len != 0) {
        gpa.free(info.tasks);
        info.tasks = &.{};
    }
    if (info.selected_task_ids.len != 0) {
        gpa.free(info.selected_task_ids);
        info.selected_task_ids = &.{};
    }

    info.liveness_count = 0;
    info.kill_count = 0;
    info.collect_count = 0;
    info.chest_count = 0;
    info.beacon_count = 0;
    info.echo_gain_count = 0;
    info.echo_levelup_count = 0;
    info.echo_tune_count = 0;
    info.weapon_levelup_count = 0;
    info.role_levelup_count = 0;
    info.item_use_count = 0;
    info.quest_tide_count = 0;
    info.quest_story_count = 0;
    info.quest_hazard_count = 0;
    info.tower_floor_count = 0;
    info.rogue_clear_count = 0;
    info.daily_task_claim_count = 0;
    info.variation_skill_count = 0;
    info.dodge_counter_count = 0;
    info.liberation_skill_count = 0;
    info.tacet_field_count = 0;
    info.gacha_pull_count = 0;
    info.craft_item_count = 0;
    info.craft_operation_count = 0;
    info.selected_day = -1;
}

pub fn deinit(info: LivenessInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
