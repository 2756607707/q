const FightPhotoInfo = @This();
const std = @import("std");

pub const data_path = "fight_photo";

pub const default: FightPhotoInfo = .{};

finished_levels: []const i32 = &.{},
rewarded_tasks: []const i32 = &.{},

pub fn deinit(info: FightPhotoInfo, gpa: std.mem.Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn isLevelFinished(info: FightPhotoInfo, level_id: i32) bool {
    for (info.finished_levels) |value| {
        if (value == level_id) return true;
    }
    return false;
}

pub fn markLevelFinished(info: *FightPhotoInfo, gpa: std.mem.Allocator, level_id: i32) !bool {
    if (info.isLevelFinished(level_id)) return false;
    const next = try gpa.alloc(i32, info.finished_levels.len + 1);
    @memcpy(next[0..info.finished_levels.len], info.finished_levels);
    next[info.finished_levels.len] = level_id;
    if (info.finished_levels.len != 0) gpa.free(info.finished_levels);
    info.finished_levels = next;
    return true;
}

pub fn isTaskRewarded(info: FightPhotoInfo, task_id: i32) bool {
    for (info.rewarded_tasks) |value| {
        if (value == task_id) return true;
    }
    return false;
}

pub fn markTaskRewarded(info: *FightPhotoInfo, gpa: std.mem.Allocator, task_id: i32) !bool {
    if (info.isTaskRewarded(task_id)) return false;
    const next = try gpa.alloc(i32, info.rewarded_tasks.len + 1);
    @memcpy(next[0..info.rewarded_tasks.len], info.rewarded_tasks);
    next[info.rewarded_tasks.len] = task_id;
    if (info.rewarded_tasks.len != 0) gpa.free(info.rewarded_tasks);
    info.rewarded_tasks = next;
    return true;
}
