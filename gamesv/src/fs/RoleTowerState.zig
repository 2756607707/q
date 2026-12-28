const RoleTowerState = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: RoleTowerState = .{};
pub const data_path = "role_tower";

pub const FloorRecord = struct {
    floor_id: i32 = 0,
    branch_index: i32 = 0,
    remain_time_ms: i64 = 0,
    cost_time_ms: i64 = 0,
    gain_time_ms: i64 = 0,
};

pub const StageRecord = struct {
    stage_id: i32 = 0,
    passed: bool = false,
    passed_floor_count: i32 = 0,
    remain_time_ms: i64 = 0,
    cost_time_ms: i64 = 0,
    settle_time: i64 = 0,
    is_all_passed: bool = false,
    role_ids: []i32 = &.{},
    floors: []FloorRecord = &.{},
};

activity_id: i32 = 0,
records: []StageRecord = &.{},
claimed_reward_ids: []i32 = &.{},
claimed_score_reward_ids: []i32 = &.{},
score: i32 = 0,

pub fn deinit(info: RoleTowerState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn findRecord(info: *RoleTowerState, stage_id: i32) ?*StageRecord {
    for (info.records) |*record| {
        if (record.stage_id == stage_id) return record;
    }
    return null;
}

pub fn findRecordConst(info: *const RoleTowerState, stage_id: i32) ?*const StageRecord {
    for (info.records) |*record| {
        if (record.stage_id == stage_id) return record;
    }
    return null;
}

pub fn isRewardClaimed(info: RoleTowerState, reward_id: i32) bool {
    for (info.claimed_reward_ids) |claimed| {
        if (claimed == reward_id) return true;
    }
    return false;
}

pub fn isScoreRewardClaimed(info: RoleTowerState, reward_id: i32) bool {
    for (info.claimed_score_reward_ids) |claimed| {
        if (claimed == reward_id) return true;
    }
    return false;
}
