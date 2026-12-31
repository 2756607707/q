const AdventureInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const default: AdventureInfo = .{};
pub const data_path = "adventure_info";

pub const KillEntry = struct {
    Blueprint: []const u8 = "",
    Count: i32 = 0,
};

pub const SilentState = enum(i32) {
    NotUnlock = 0,
    NotFinish = 1,
    IsFinish = 2,
    IsReceive = 3,
};

pub const SilentStateEntry = struct {
    area_id: i32 = 0,
    state: i32 = 0,
};

kills: []KillEntry = &.{},
silent_states: []SilentStateEntry = &.{},
tasks_received: []i32 = &.{},
chapters_received: []i32 = &.{},
task_highwater: []TaskRecordState = &.{},

pub const TaskRecordState = struct {
    task_id: i32 = 0,
    progress: i32 = 0,
};

fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |existing| {
        if (existing == id) return true;
    }
    return false;
}

pub fn hasReceivedTask(info: AdventureInfo, task_id: i32) bool {
    return containsId(info.tasks_received, task_id);
}

pub fn addReceivedTask(info: *AdventureInfo, gpa: Allocator, task_id: i32) !bool {
    if (task_id <= 0 or info.hasReceivedTask(task_id)) return false;
    const next = try gpa.alloc(i32, info.tasks_received.len + 1);
    @memcpy(next[0..info.tasks_received.len], info.tasks_received);
    next[info.tasks_received.len] = task_id;
    if (info.tasks_received.len != 0) gpa.free(info.tasks_received);
    info.tasks_received = next;
    return true;
}

pub fn hasReceivedChapter(info: AdventureInfo, chapter_id: i32) bool {
    return containsId(info.chapters_received, chapter_id);
}

pub fn addReceivedChapter(info: *AdventureInfo, gpa: Allocator, chapter_id: i32) !bool {
    if (chapter_id <= 0 or info.hasReceivedChapter(chapter_id)) return false;
    const next = try gpa.alloc(i32, info.chapters_received.len + 1);
    @memcpy(next[0..info.chapters_received.len], info.chapters_received);
    next[info.chapters_received.len] = chapter_id;
    if (info.chapters_received.len != 0) gpa.free(info.chapters_received);
    info.chapters_received = next;
    return true;
}

pub fn taskHighwater(info: AdventureInfo, task_id: i32) i32 {
    for (info.task_highwater) |entry| {
        if (entry.task_id == task_id) return entry.progress;
    }
    return 0;
}

pub fn raiseTaskHighwater(info: *AdventureInfo, gpa: Allocator, task_id: i32, progress: i32) !bool {
    if (task_id <= 0 or progress <= 0) return false;
    for (info.task_highwater) |*entry| {
        if (entry.task_id == task_id) {
            if (progress <= entry.progress) return false;
            entry.progress = progress;
            return true;
        }
    }
    const next = try gpa.alloc(TaskRecordState, info.task_highwater.len + 1);
    @memcpy(next[0..info.task_highwater.len], info.task_highwater);
    next[info.task_highwater.len] = .{ .task_id = task_id, .progress = progress };
    if (info.task_highwater.len != 0) gpa.free(info.task_highwater);
    info.task_highwater = next;
    return true;
}

pub fn silentState(info: AdventureInfo, area_id: i32) SilentState {
    for (info.silent_states) |entry| {
        if (entry.area_id == area_id) return std.enums.fromInt(SilentState, entry.state) orelse .NotUnlock;
    }
    return .NotUnlock;
}

pub fn resolveSilentState(unlocked: bool, saved: i32, dungeon_finished: bool) SilentState {
    if (saved >= @intFromEnum(SilentState.IsReceive)) return .IsReceive;
    if (!unlocked) return .NotUnlock;
    if (saved >= @intFromEnum(SilentState.IsFinish)) return .IsFinish;
    if (dungeon_finished) return .IsFinish;
    return .NotFinish;
}

pub fn setSilentState(info: *AdventureInfo, gpa: Allocator, area_id: i32, state: SilentState) !void {
    const value = @intFromEnum(state);
    for (info.silent_states) |*entry| {
        if (entry.area_id == area_id) {
            entry.state = value;
            return;
        }
    }
    const next = try gpa.alloc(SilentStateEntry, info.silent_states.len + 1);
    @memcpy(next[0..info.silent_states.len], info.silent_states);
    next[info.silent_states.len] = .{ .area_id = area_id, .state = value };
    if (info.silent_states.len != 0) gpa.free(info.silent_states);
    info.silent_states = next;
}

pub fn killCount(info: AdventureInfo, blueprint: []const u8) i32 {
    if (blueprint.len == 0) return 0;
    for (info.kills) |entry| {
        if (std.mem.eql(u8, entry.Blueprint, blueprint)) return entry.Count;
    }
    return 0;
}

pub fn recordKill(info: *AdventureInfo, gpa: Allocator, blueprint: []const u8) !void {
    if (blueprint.len == 0) return;
    for (info.kills) |*entry| {
        if (std.mem.eql(u8, entry.Blueprint, blueprint)) {
            entry.Count +|= 1;
            return;
        }
    }

    const next = try gpa.alloc(KillEntry, info.kills.len + 1);
    @memcpy(next[0..info.kills.len], info.kills);
    next[info.kills.len] = .{
        .Blueprint = try gpa.dupe(u8, blueprint),
        .Count = 1,
    };
    if (info.kills.len != 0) gpa.free(info.kills);
    info.kills = next;
}

pub fn deinit(info: AdventureInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}
