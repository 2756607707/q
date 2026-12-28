const RegionActivityInfo = @This();
const std = @import("std");

const Allocator = std.mem.Allocator;

pub const data_path = "region_activity";

pub const Kind = enum {
    realm_between,
    road_book,
    map_travel,
};

pub const ChallengeScore = struct {
    play_id: i32 = 0,
    best_score: i32 = 0,
};

pub const Progress = struct {
    level: i32 = 0,
    taken_task_ids: []const i32 = &.{},
    final_reward_taken: bool = false,
    unlocked_area_ids: []const i32 = &.{},
    unlocked_phantom_ids: []const i32 = &.{},
    challenge_scores: []const ChallengeScore = &.{},
    taken_challenge_reward_ids: []const i32 = &.{},

    pub fn clone(progress: Progress, gpa: Allocator) !Progress {
        var result: Progress = .{
            .level = progress.level,
            .final_reward_taken = progress.final_reward_taken,
        };
        errdefer result.deinitOwned(gpa);
        result.taken_task_ids = try cloneInts(gpa, progress.taken_task_ids);
        result.unlocked_area_ids = try cloneInts(gpa, progress.unlocked_area_ids);
        result.unlocked_phantom_ids = try cloneInts(gpa, progress.unlocked_phantom_ids);
        result.challenge_scores = try cloneScores(gpa, progress.challenge_scores);
        result.taken_challenge_reward_ids = try cloneInts(gpa, progress.taken_challenge_reward_ids);
        return result;
    }

    pub fn deinitOwned(progress: *Progress, gpa: Allocator) void {
        std.zon.parse.free(gpa, progress.*);
        progress.* = .{};
    }

    pub fn containsTask(progress: *const Progress, task_id: i32) bool {
        return containsInt(progress.taken_task_ids, task_id);
    }

    pub fn containsArea(progress: *const Progress, area_id: i32) bool {
        return containsInt(progress.unlocked_area_ids, area_id);
    }

    pub fn containsPhantom(progress: *const Progress, phantom_id: i32) bool {
        return containsInt(progress.unlocked_phantom_ids, phantom_id);
    }

    pub fn containsChallengeReward(progress: *const Progress, reward_id: i32) bool {
        return containsInt(progress.taken_challenge_reward_ids, reward_id);
    }

    pub fn bestScore(progress: *const Progress, play_id: i32) i32 {
        for (progress.challenge_scores) |entry| {
            if (entry.play_id == play_id) return entry.best_score;
        }
        return 0;
    }
};

realm_between: Progress = .{},
road_book: Progress = .{},
map_travel: Progress = .{},

pub const default: RegionActivityInfo = .{};

pub fn deinit(info: RegionActivityInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn deinitOwned(info: *RegionActivityInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info.*);
    info.* = .{};
}

pub fn clone(info: RegionActivityInfo, gpa: Allocator) !RegionActivityInfo {
    var result: RegionActivityInfo = .{};
    errdefer result.deinitOwned(gpa);
    result.realm_between = try info.realm_between.clone(gpa);
    result.road_book = try info.road_book.clone(gpa);
    result.map_travel = try info.map_travel.clone(gpa);
    return result;
}

pub fn progressPtr(info: *RegionActivityInfo, kind: Kind) *Progress {
    return switch (kind) {
        .realm_between => &info.realm_between,
        .road_book => &info.road_book,
        .map_travel => &info.map_travel,
    };
}

pub fn progressConst(info: *const RegionActivityInfo, kind: Kind) *const Progress {
    return switch (kind) {
        .realm_between => &info.realm_between,
        .road_book => &info.road_book,
        .map_travel => &info.map_travel,
    };
}

pub fn containsInt(ids: []const i32, id: i32) bool {
    for (ids) |existing| {
        if (existing == id) return true;
    }
    return false;
}

pub fn appendInt(gpa: Allocator, list: *[]const i32, id: i32) !bool {
    if (containsInt(list.*, id)) return false;

    const old_len = list.*.len;
    const next = try gpa.alloc(i32, old_len + 1);
    @memcpy(next[0..old_len], list.*);
    next[old_len] = id;
    if (old_len != 0) gpa.free(list.*);
    list.* = next;
    return true;
}

pub fn recordScore(
    gpa: Allocator,
    scores: *[]const ChallengeScore,
    play_id: i32,
    score: i32,
) !bool {
    for (scores.*) |entry| {
        if (entry.play_id == play_id and entry.best_score >= score) return false;
    }

    for (scores.*) |entry| {
        if (entry.play_id != play_id) continue;
        const old_len = scores.*.len;
        const next = try gpa.alloc(ChallengeScore, old_len);
        @memcpy(next, scores.*);
        for (next) |*item| {
            if (item.play_id == play_id) item.best_score = score;
        }
        if (old_len != 0) gpa.free(scores.*);
        scores.* = next;
        return true;
    }

    const old_len = scores.*.len;
    const next = try gpa.alloc(ChallengeScore, old_len + 1);
    @memcpy(next[0..old_len], scores.*);
    next[old_len] = .{ .play_id = play_id, .best_score = score };
    if (old_len != 0) gpa.free(scores.*);
    scores.* = next;
    return true;
}

fn cloneInts(gpa: Allocator, source: []const i32) ![]const i32 {
    if (source.len == 0) return &.{};
    const copy = try gpa.alloc(i32, source.len);
    @memcpy(copy, source);
    return copy;
}

fn cloneScores(gpa: Allocator, source: []const ChallengeScore) ![]const ChallengeScore {
    if (source.len == 0) return &.{};
    const copy = try gpa.alloc(ChallengeScore, source.len);
    @memcpy(copy, source);
    return copy;
}
