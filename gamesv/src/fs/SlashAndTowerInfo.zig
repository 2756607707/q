const SlashAndTowerInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: SlashAndTowerInfo = .{};
pub const data_path = "slash_tower";

pub const StageRecord = struct {
    stage_id: i32 = 0,
    passed: bool = false,
    quick_pass: bool = false,
    first_score: i32 = 0,
    second_score: i32 = 0,
    first_roles: []i32 = &.{},
    first_skills: []i32 = &.{},
    first_buff: i32 = 0,
    second_roles: []i32 = &.{},
    second_skills: []i32 = &.{},
    second_buff: i32 = 0,
    updated_at: i64 = 0,
};

season: i32 = 0,
records: []StageRecord = &.{},
rewards_received: []i32 = &.{},

fn freeRecord(gpa: Allocator, record: StageRecord) void {
    if (record.first_roles.len != 0) gpa.free(record.first_roles);
    if (record.first_skills.len != 0) gpa.free(record.first_skills);
    if (record.second_roles.len != 0) gpa.free(record.second_roles);
    if (record.second_skills.len != 0) gpa.free(record.second_skills);
}

pub fn deinit(info: SlashAndTowerInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn findRecord(info: *SlashAndTowerInfo, stage_id: i32) ?*StageRecord {
    for (info.records) |*record| {
        if (record.stage_id == stage_id) return record;
    }
    return null;
}

pub fn findRecordConst(info: *const SlashAndTowerInfo, stage_id: i32) ?*const StageRecord {
    for (info.records) |*record| {
        if (record.stage_id == stage_id) return record;
    }
    return null;
}

pub fn putRecord(info: *SlashAndTowerInfo, gpa: Allocator, record: StageRecord) !void {
    for (info.records) |*existing| {
        if (existing.stage_id == record.stage_id) {
            freeRecord(gpa, existing.*);
            existing.* = record;
            return;
        }
    }

    const next = try gpa.alloc(StageRecord, info.records.len + 1);
    @memcpy(next[0..info.records.len], info.records);
    next[info.records.len] = record;
    if (info.records.len != 0) gpa.free(info.records);
    info.records = next;
}

pub fn clearRecord(info: *SlashAndTowerInfo, gpa: Allocator, stage_id: i32) void {
    for (info.records) |*record| {
        if (record.stage_id != stage_id) continue;
        freeRecord(gpa, record.*);
        record.* = .{ .stage_id = stage_id };
        return;
    }
}

pub fn hasReward(info: *const SlashAndTowerInfo, reward_id: i32) bool {
    for (info.rewards_received) |value| {
        if (value == reward_id) return true;
    }
    return false;
}

pub fn addReward(info: *SlashAndTowerInfo, gpa: Allocator, reward_id: i32) !bool {
    if (info.hasReward(reward_id)) return false;

    const next = try gpa.alloc(i32, info.rewards_received.len + 1);
    @memcpy(next[0..info.rewards_received.len], info.rewards_received);
    next[info.rewards_received.len] = reward_id;
    if (info.rewards_received.len != 0) gpa.free(info.rewards_received);
    info.rewards_received = next;
    return true;
}

pub fn resetForSeason(info: *SlashAndTowerInfo, gpa: Allocator, season: i32) void {
    const old = info.*;
    std.zon.parse.free(gpa, old);
    info.* = .{ .season = season };
}

pub fn dupeIdList(gpa: Allocator, values: []const i32) ![]i32 {
    if (values.len == 0) return &.{};
    return try gpa.dupe(i32, values);
}
