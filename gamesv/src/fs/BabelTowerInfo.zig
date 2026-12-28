const BabelTowerInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: BabelTowerInfo = .{};
pub const data_path = "babel_tower";

pub const LevelProgress = struct {
    level_id: i32 = 0,
    passed: bool = false,
    best_star: i32 = 0,
    best_time: i32 = 0,
    role_ids: []const i32 = &.{},
    buff_ids: []const i32 = &.{},
    pass_role_ids: []const i32 = &.{},
    pass_buff_ids: []const i32 = &.{},
    de_term_ids: []const i32 = &.{},
    skill_branch_ids: []const i32 = &.{},
};

pub const ActivityShow = struct {
    activity_id: i32 = 0,
    show_name: bool = false,
};

levels: []LevelProgress = &.{},
normal_claimed: []const i32 = &.{},
daily_day: i64 = 0,
daily_claimed: []const i32 = &.{},
show_names: []ActivityShow = &.{},

pub fn deinit(info: BabelTowerInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn freeIntList(gpa: Allocator, list: []const i32) void {
    if (list.len != 0) gpa.free(list);
}

pub fn replaceIntList(gpa: Allocator, target: *[]const i32, values: []const i32) !void {
    if (values.len == 0) {
        freeIntList(gpa, target.*);
        target.* = &.{};
        return;
    }
    const next = try gpa.alloc(i32, values.len);
    @memcpy(next, values);
    freeIntList(gpa, target.*);
    target.* = next;
}

pub fn findLevel(info: *const BabelTowerInfo, level_id: i32) ?*const LevelProgress {
    for (info.levels) |*entry| {
        if (entry.level_id == level_id) return entry;
    }
    return null;
}

pub fn findLevelMut(info: *BabelTowerInfo, level_id: i32) ?*LevelProgress {
    for (info.levels) |*entry| {
        if (entry.level_id == level_id) return entry;
    }
    return null;
}

pub fn ensureLevel(info: *BabelTowerInfo, gpa: Allocator, level_id: i32) !*LevelProgress {
    if (info.findLevelMut(level_id)) |existing| return existing;

    const next = try gpa.alloc(LevelProgress, info.levels.len + 1);
    @memcpy(next[0..info.levels.len], info.levels);
    next[info.levels.len] = .{ .level_id = level_id };
    if (info.levels.len != 0) gpa.free(info.levels);
    info.levels = next;
    return &info.levels[info.levels.len - 1];
}

pub fn resetLevel(info: *BabelTowerInfo, gpa: Allocator, level_id: i32) !bool {
    const progress = info.findLevelMut(level_id) orelse return false;
    try replaceIntList(gpa, &progress.role_ids, &.{});
    try replaceIntList(gpa, &progress.buff_ids, &.{});
    try replaceIntList(gpa, &progress.pass_role_ids, &.{});
    try replaceIntList(gpa, &progress.pass_buff_ids, &.{});
    try replaceIntList(gpa, &progress.de_term_ids, &.{});
    try replaceIntList(gpa, &progress.skill_branch_ids, &.{});
    progress.passed = false;
    progress.best_star = 0;
    progress.best_time = 0;
    return true;
}

pub fn setDeTermSelection(info: *BabelTowerInfo, gpa: Allocator, level_id: i32, ids: []const i32) !void {
    const progress = try info.ensureLevel(gpa, level_id);
    try replaceIntList(gpa, &progress.de_term_ids, ids);
}

pub fn isNormalClaimed(info: *const BabelTowerInfo, task_id: i32) bool {
    return containsInt(info.normal_claimed, task_id);
}

pub fn markNormalClaimed(info: *BabelTowerInfo, gpa: Allocator, task_id: i32) !bool {
    if (info.isNormalClaimed(task_id)) return false;
    const next = try gpa.alloc(i32, info.normal_claimed.len + 1);
    @memcpy(next[0..info.normal_claimed.len], info.normal_claimed);
    next[info.normal_claimed.len] = task_id;
    freeIntList(gpa, info.normal_claimed);
    info.normal_claimed = next;
    return true;
}

pub fn dailyClaimedOn(info: *const BabelTowerInfo, task_id: i32, day: i64) bool {
    if (info.daily_day != day) return false;
    return containsInt(info.daily_claimed, task_id);
}

pub fn isDailyClaimed(info: *const BabelTowerInfo, task_id: i32) bool {
    return containsInt(info.daily_claimed, task_id);
}

pub fn ensureDaily(info: *BabelTowerInfo, gpa: Allocator, day: i64) !bool {
    if (info.daily_day == day) return false;
    info.daily_day = day;
    try replaceIntList(gpa, &info.daily_claimed, &.{});
    return true;
}

pub fn markDailyClaimed(info: *BabelTowerInfo, gpa: Allocator, task_id: i32, day: i64) !bool {
    _ = try info.ensureDaily(gpa, day);
    if (info.isDailyClaimed(task_id)) return false;
    const next = try gpa.alloc(i32, info.daily_claimed.len + 1);
    @memcpy(next[0..info.daily_claimed.len], info.daily_claimed);
    next[info.daily_claimed.len] = task_id;
    freeIntList(gpa, info.daily_claimed);
    info.daily_claimed = next;
    return true;
}

pub fn showName(info: *const BabelTowerInfo, activity_id: i32) bool {
    for (info.show_names) |entry| {
        if (entry.activity_id == activity_id) return entry.show_name;
    }
    return false;
}

pub fn setShowName(info: *BabelTowerInfo, gpa: Allocator, activity_id: i32, show: bool) !void {
    for (info.show_names) |*entry| {
        if (entry.activity_id == activity_id) {
            entry.show_name = show;
            return;
        }
    }
    const next = try gpa.alloc(ActivityShow, info.show_names.len + 1);
    @memcpy(next[0..info.show_names.len], info.show_names);
    next[info.show_names.len] = .{ .activity_id = activity_id, .show_name = show };
    if (info.show_names.len != 0) gpa.free(info.show_names);
    info.show_names = next;
}

fn containsInt(items: []const i32, value: i32) bool {
    for (items) |item| {
        if (item == value) return true;
    }
    return false;
}
