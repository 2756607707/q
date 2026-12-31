const MechaSyncInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: MechaSyncInfo = .{};
pub const data_path = "mecha_sync_info";

pub const LevelEntry = struct {
    LevelId: i32 = 0,
    BestScore: i32 = 0,
    UnlockTime: i64 = 0,
    RoleIds: []i32 = &.{},
    SkillBranchIds: []i32 = &.{},
};

levels: []LevelEntry = &.{},
claimed_tasks: []i32 = &.{},

pub fn findLevel(info: *MechaSyncInfo, level_id: i32) ?*LevelEntry {
    for (info.levels) |*entry| {
        if (entry.LevelId == level_id) return entry;
    }
    return null;
}

pub fn findLevelConst(info: *const MechaSyncInfo, level_id: i32) ?*const LevelEntry {
    for (info.levels) |*entry| {
        if (entry.LevelId == level_id) return entry;
    }
    return null;
}

pub fn bestScore(info: *const MechaSyncInfo, level_id: i32) i32 {
    const entry = findLevelConst(info, level_id) orelse return 0;
    return @max(entry.BestScore, 0);
}

pub fn ensureLevel(info: *MechaSyncInfo, gpa: Allocator, level_id: i32) !*LevelEntry {
    if (findLevel(info, level_id)) |entry| return entry;
    const next = try gpa.alloc(LevelEntry, info.levels.len + 1);
    @memcpy(next[0..info.levels.len], info.levels);
    next[info.levels.len] = .{ .LevelId = level_id };
    if (info.levels.len != 0) gpa.free(info.levels);
    info.levels = next;
    return &info.levels[info.levels.len - 1];
}

pub fn recordScore(
    info: *MechaSyncInfo,
    gpa: Allocator,
    level_id: i32,
    score: i32,
    role_ids: []const i32,
    skill_branch_ids: []const i32,
    now: i64,
) !void {
    const entry = try ensureLevel(info, gpa, level_id);
    if (entry.UnlockTime == 0) entry.UnlockTime = now;
    if (score > entry.BestScore) entry.BestScore = score;
    try replaceI32Slice(gpa, &entry.RoleIds, role_ids);
    try replaceI32Slice(gpa, &entry.SkillBranchIds, skill_branch_ids);
}

pub fn isTaskClaimed(info: *const MechaSyncInfo, task_id: i32) bool {
    for (info.claimed_tasks) |id| {
        if (id == task_id) return true;
    }
    return false;
}

pub fn markTaskClaimed(info: *MechaSyncInfo, gpa: Allocator, task_id: i32) !void {
    if (isTaskClaimed(info, task_id)) return;
    const next = try gpa.alloc(i32, info.claimed_tasks.len + 1);
    @memcpy(next[0..info.claimed_tasks.len], info.claimed_tasks);
    next[info.claimed_tasks.len] = task_id;
    if (info.claimed_tasks.len != 0) gpa.free(info.claimed_tasks);
    info.claimed_tasks = next;
}

fn replaceI32Slice(gpa: Allocator, slot: *[]i32, source: []const i32) !void {
    const next = try gpa.alloc(i32, source.len);
    @memcpy(next, source);
    if (slot.len != 0) gpa.free(slot.*);
    slot.* = next;
}

pub fn deinit(info: MechaSyncInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
