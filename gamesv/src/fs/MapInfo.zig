const MapInfo = @This();
const std = @import("std");
const pb = @import("proto").pb;

const Allocator = std.mem.Allocator;

pub const default: MapInfo = .{};
pub const data_path = "map_info";

fn customMarkState(state: i32) pb.MarkPointState {
    return switch (state) {
        1 => .MarkDisable,
        2 => .MarkComplete,
        else => .MarkNormal,
    };
}

pub const CustomMark = struct {
    id: i32,
    x: f32,
    y: f32,
    z: f32,
    is_trace: i32,
    mark_type: i32,
    map_id: i32,
    config_id: i32,
    locked: bool,
    state: i32,

    pub fn toPb(mark: CustomMark) pb.MarkPointInfo {
        return .{
            .PosX = mark.x,
            .PosY = mark.y,
            .PosZ = mark.z,
            .ConfigId = mark.config_id,
            .MarkId = mark.id,
            .IsTrace = mark.is_trace,
            .MarkType = mark.mark_type,
            .MapId = mark.map_id,
            .IsServerDisable = mark.locked,
            .MarkPointState = customMarkState(mark.state),
        };
    }
};

pub const AreaProgress = struct {
    area: i32,
    percent: i32 = 0,
};

pub const CountryLevel = struct {
    country: i32,
    level: i32,
};

custom_marks: []CustomMark = &.{},
tracked_mark_ids: []i32 = &.{},
next_custom_mark_id: i32 = 1_000_000,
area_progress: []AreaProgress = &.{},
visited_areas: []i32 = &.{},
claimed_stage_rewards: []i32 = &.{},
// Claimed but not yet paid: a crash between the claim write and the payout
// leaves the id here so the next explore request retries the grant.
pending_stage_grants: []i32 = &.{},
claimed_levels: []CountryLevel = &.{},

fn containsId(ids: []const i32, id: i32) bool {
    for (ids) |existing| {
        if (existing == id) return true;
    }

    return false;
}

fn containsAnyId(ids: []const i32, candidates: []const i32) bool {
    for (candidates) |id| {
        if (containsId(ids, id)) return true;
    }

    return false;
}

fn emptyCustomMarks() []CustomMark {
    return @constCast(&.{});
}

fn emptyTrackedIds() []i32 {
    return @constCast(&.{});
}

fn replaceIds(info: *MapInfo, gpa: Allocator, ids: []i32) void {
    if (info.tracked_mark_ids.len != 0) gpa.free(info.tracked_mark_ids);
    info.tracked_mark_ids = ids;
}

pub fn addCustomMark(info: *MapInfo, gpa: Allocator, request: pb.MarkPointRequestInfo) !CustomMark {
    const mark_id = info.next_custom_mark_id;
    info.next_custom_mark_id += 1;

    const mark: CustomMark = .{
        .id = mark_id,
        .x = request.PosX,
        .y = request.PosY,
        .z = request.PosZ,
        .is_trace = request.IsTrace,
        .mark_type = request.MarkType,
        .map_id = request.MapId,
        .config_id = request.ConfigId,
        .locked = false,
        .state = 0,
    };

    const marks = try gpa.alloc(CustomMark, info.custom_marks.len + 1);
    @memcpy(marks[0..info.custom_marks.len], info.custom_marks);
    marks[info.custom_marks.len] = mark;

    if (info.custom_marks.len != 0) gpa.free(info.custom_marks);
    info.custom_marks = marks;

    return mark;
}

pub fn deleteCustomMarks(info: *MapInfo, gpa: Allocator, mark_ids: []const i32) !void {
    if (mark_ids.len == 0) return;

    var mark_count: usize = 0;
    for (info.custom_marks) |mark| {
        if (!containsId(mark_ids, mark.id)) mark_count += 1;
    }

    if (mark_count != info.custom_marks.len) {
        const marks = if (mark_count == 0) emptyCustomMarks() else marks: {
            const marks = try gpa.alloc(CustomMark, mark_count);
            var write_index: usize = 0;
            for (info.custom_marks) |mark| {
                if (containsId(mark_ids, mark.id)) continue;
                marks[write_index] = mark;
                write_index += 1;
            }
            break :marks marks;
        };

        if (info.custom_marks.len != 0) gpa.free(info.custom_marks);
        info.custom_marks = marks;
    }

    if (containsAnyId(info.tracked_mark_ids, mark_ids)) {
        var track_count: usize = 0;
        for (info.tracked_mark_ids) |mark_id| {
            if (!containsId(mark_ids, mark_id)) track_count += 1;
        }

        const tracked = if (track_count == 0) emptyTrackedIds() else tracked: {
            const tracked = try gpa.alloc(i32, track_count);
            var write_index: usize = 0;
            for (info.tracked_mark_ids) |mark_id| {
                if (containsId(mark_ids, mark_id)) continue;
                tracked[write_index] = mark_id;
                write_index += 1;
            }
            break :tracked tracked;
        };

        replaceIds(info, gpa, tracked);
    }
}

pub fn trackMark(info: *MapInfo, gpa: Allocator, mark_id: i32) !void {
    if (mark_id == 0 or containsId(info.tracked_mark_ids, mark_id)) return;

    const ids = try gpa.alloc(i32, info.tracked_mark_ids.len + 1);
    @memcpy(ids[0..info.tracked_mark_ids.len], info.tracked_mark_ids);
    ids[info.tracked_mark_ids.len] = mark_id;
    replaceIds(info, gpa, ids);
}

pub fn untrackMark(info: *MapInfo, gpa: Allocator, mark_id: i32) !void {
    if (!containsId(info.tracked_mark_ids, mark_id)) return;

    if (info.tracked_mark_ids.len == 1) {
        replaceIds(info, gpa, emptyTrackedIds());
        return;
    }

    var write_index: usize = 0;
    const ids = try gpa.alloc(i32, info.tracked_mark_ids.len - 1);
    for (info.tracked_mark_ids) |existing| {
        if (existing == mark_id) continue;
        ids[write_index] = existing;
        write_index += 1;
    }

    replaceIds(info, gpa, ids);
}

pub fn deinit(info: MapInfo, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

pub fn areaPercent(info: MapInfo, area: i32) i32 {
    for (info.area_progress) |progress| {
        if (progress.area == area) return progress.percent;
    }
    return 0;
}

pub fn isAreaVisited(info: MapInfo, area: i32) bool {
    for (info.visited_areas) |visited| {
        if (visited == area) return true;
    }
    return false;
}

pub fn markAreaVisited(info: *MapInfo, gpa: Allocator, area: i32) !bool {
    if (area == 0 or info.isAreaVisited(area)) return false;

    const visited = try gpa.alloc(i32, info.visited_areas.len + 1);
    @memcpy(visited[0..info.visited_areas.len], info.visited_areas);
    visited[info.visited_areas.len] = area;
    if (info.visited_areas.len != 0) gpa.free(info.visited_areas);
    info.visited_areas = visited;
    return true;
}

pub fn addAreaProgress(info: *MapInfo, gpa: Allocator, area: i32, delta: i32) !i32 {
    if (area == 0) return 0;
    const increment: i32 = @max(delta, 0);
    for (info.area_progress) |*progress| {
        if (progress.area == area) {
            progress.percent = @min(100, progress.percent + increment);
            return progress.percent;
        }
    }

    const new_progress = try gpa.alloc(AreaProgress, info.area_progress.len + 1);
    @memcpy(new_progress[0..info.area_progress.len], info.area_progress);
    new_progress[info.area_progress.len] = .{ .area = area, .percent = @min(100, increment) };
    if (info.area_progress.len != 0) gpa.free(info.area_progress);
    info.area_progress = new_progress;
    return new_progress[new_progress.len - 1].percent;
}

pub fn hasClaimedStageReward(info: MapInfo, reward_id: i32) bool {
    return containsId(info.claimed_stage_rewards, reward_id);
}

pub fn addClaimedStageReward(info: *MapInfo, gpa: Allocator, reward_id: i32) !void {
    if (info.hasClaimedStageReward(reward_id)) return;
    const ids = try gpa.alloc(i32, info.claimed_stage_rewards.len + 1);
    @memcpy(ids[0..info.claimed_stage_rewards.len], info.claimed_stage_rewards);
    ids[info.claimed_stage_rewards.len] = reward_id;
    if (info.claimed_stage_rewards.len != 0) gpa.free(info.claimed_stage_rewards);
    info.claimed_stage_rewards = ids;
}

pub fn removeClaimedStageReward(info: *MapInfo, gpa: Allocator, reward_id: i32) void {
    var found: ?usize = null;
    for (info.claimed_stage_rewards, 0..) |id, i| {
        if (id == reward_id) {
            found = i;
            break;
        }
    }
    const index = found orelse return;

    const new_len = info.claimed_stage_rewards.len - 1;
    if (new_len == 0) {
        if (info.claimed_stage_rewards.len != 0) gpa.free(info.claimed_stage_rewards);
        info.claimed_stage_rewards = &.{};
        return;
    }
    const ids = gpa.alloc(i32, new_len) catch return;
    @memcpy(ids[0..index], info.claimed_stage_rewards[0..index]);
    @memcpy(ids[index..], info.claimed_stage_rewards[index + 1 ..]);

    if (info.claimed_stage_rewards.len != 0) gpa.free(info.claimed_stage_rewards);
    info.claimed_stage_rewards = ids;
}

pub fn hasPendingStageGrant(info: MapInfo, reward_id: i32) bool {
    return containsId(info.pending_stage_grants, reward_id);
}

pub fn addPendingStageGrant(info: *MapInfo, gpa: Allocator, reward_id: i32) !void {
    if (info.hasPendingStageGrant(reward_id)) return;
    const ids = try gpa.alloc(i32, info.pending_stage_grants.len + 1);
    @memcpy(ids[0..info.pending_stage_grants.len], info.pending_stage_grants);
    ids[info.pending_stage_grants.len] = reward_id;
    if (info.pending_stage_grants.len != 0) gpa.free(info.pending_stage_grants);
    info.pending_stage_grants = ids;
}

pub fn removePendingStageGrant(info: *MapInfo, gpa: Allocator, reward_id: i32) void {
    var found: ?usize = null;
    for (info.pending_stage_grants, 0..) |id, i| {
        if (id == reward_id) {
            found = i;
            break;
        }
    }
    const index = found orelse return;

    const new_len = info.pending_stage_grants.len - 1;
    if (new_len == 0) {
        if (info.pending_stage_grants.len != 0) gpa.free(info.pending_stage_grants);
        info.pending_stage_grants = &.{};
        return;
    }
    const ids = gpa.alloc(i32, new_len) catch return;
    @memcpy(ids[0..index], info.pending_stage_grants[0..index]);
    @memcpy(ids[index..], info.pending_stage_grants[index + 1 ..]);

    if (info.pending_stage_grants.len != 0) gpa.free(info.pending_stage_grants);
    info.pending_stage_grants = ids;
}

pub fn hasClaimedLevel(info: MapInfo, country: i32, level: i32) bool {
    for (info.claimed_levels) |entry| {
        if (entry.country == country and entry.level == level) return true;
    }
    return false;
}

pub fn addClaimedLevel(info: *MapInfo, gpa: Allocator, country: i32, level: i32) !void {
    if (info.hasClaimedLevel(country, level)) return;
    const entries = try gpa.alloc(CountryLevel, info.claimed_levels.len + 1);
    @memcpy(entries[0..info.claimed_levels.len], info.claimed_levels);
    entries[info.claimed_levels.len] = .{ .country = country, .level = level };
    if (info.claimed_levels.len != 0) gpa.free(info.claimed_levels);
    info.claimed_levels = entries;
}
