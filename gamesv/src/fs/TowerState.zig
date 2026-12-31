const TowerState = @This();
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const default: TowerState = .{};
pub const data_path = "tower_info";

pub const TowerRoleSave = struct {
    role_id: i32 = 0,
    skill_id: i32 = 0,
    skill_branch_id: i32 = 0,
};

pub const TowerFloorSave = struct {
    tower_config_id: i32 = 0,
    season: i32 = 0,
    difficulty: i32 = 0,
    star: i32 = 0,
    star_indices: []i32 = &.{},
    roles: []TowerRoleSave = &.{},
    is_quick_pass: bool = false,
    clear_time: i32 = 0,
    no_harm: bool = false,
    updated_at: i64 = 0,
};

pub const TowerGroupSave = struct {
    season: i32 = 0,
    difficulty: i32 = 0,
    received_reward_indices: []i32 = &.{},
    floors: []TowerFloorSave = &.{},
    quick_pass_id: i32 = 0,
};

pub const TowerHistorySave = struct {
    season: i32 = 0,
    difficulty: i32 = 0,
    total_stars: i32 = 0,
};

season: i32 = 0,
data_season: i32 = 0,
begin_ts: i64 = 0,
end_ts: i64 = 0,
max_unlock_difficulty: i32 = 1,
quick_pass_id: i32 = 0,
groups: []TowerGroupSave = &.{},
pending: ?TowerFloorSave = null,
history: []TowerHistorySave = &.{},

pub fn deinit(info: TowerState, gpa: Allocator) void {
    std.zon.parse.free(gpa, info);
}

fn freeFloor(gpa: Allocator, floor: *TowerFloorSave) void {
    if (floor.star_indices.len != 0) gpa.free(floor.star_indices);
    if (floor.roles.len != 0) gpa.free(floor.roles);
    floor.* = .{};
}

fn freeGroup(gpa: Allocator, group: *TowerGroupSave) void {
    if (group.received_reward_indices.len != 0) gpa.free(group.received_reward_indices);
    for (group.floors) |*floor| freeFloor(gpa, floor);
    if (group.floors.len != 0) gpa.free(group.floors);
    group.* = .{};
}

fn cloneFloor(gpa: Allocator, src: TowerFloorSave) !TowerFloorSave {
    var out = src;
    out.star_indices = &.{};
    out.roles = &.{};
    errdefer {
        if (out.star_indices.len != 0) gpa.free(out.star_indices);
        if (out.roles.len != 0) gpa.free(out.roles);
    }
    if (src.star_indices.len != 0) out.star_indices = try gpa.dupe(i32, src.star_indices);
    if (src.roles.len != 0) out.roles = try gpa.dupe(TowerRoleSave, src.roles);
    return out;
}

pub fn clearPending(info: *TowerState, gpa: Allocator) void {
    if (info.pending) |*pending| freeFloor(gpa, pending);
    info.pending = null;
}

pub fn setPending(info: *TowerState, gpa: Allocator, src: TowerFloorSave) !void {
    const cloned = try cloneFloor(gpa, src);
    clearPending(info, gpa);
    info.pending = cloned;
}

pub fn setPendingOwned(info: *TowerState, gpa: Allocator, owned: TowerFloorSave) void {
    clearPending(info, gpa);
    info.pending = owned;
}

pub fn resetForSeason(info: *TowerState, gpa: Allocator, new_season: i32, now: i64) void {
    if (info.season > 0 and info.season != new_season) {
        var hist_count: usize = 0;
        for (info.groups) |group| {
            if (group.floors.len != 0 or group.received_reward_indices.len != 0) hist_count += 1;
        }
        if (hist_count > 0) {
            const next = gpa.alloc(TowerHistorySave, info.history.len + hist_count) catch null;
            if (next) |buf| {
                @memcpy(buf[0..info.history.len], info.history);
                var cursor = info.history.len;
                for (info.groups) |group| {
                    if (group.floors.len == 0 and group.received_reward_indices.len == 0) continue;
                    var stars: i32 = 0;
                    for (group.floors) |floor| stars += @max(floor.star, 0);
                    buf[cursor] = .{
                        .season = if (group.season != 0) group.season else info.season,
                        .difficulty = group.difficulty,
                        .total_stars = stars,
                    };
                    cursor += 1;
                }
                if (info.history.len != 0) gpa.free(info.history);
                info.history = buf[0..cursor];
            }
        }
    }

    clearPending(info, gpa);
    for (info.groups) |*group| freeGroup(gpa, group);
    if (info.groups.len != 0) gpa.free(info.groups);
    info.groups = &.{};
    info.season = new_season;
    info.data_season = new_season;
    const season_window = @import("../logic/helpers/season_schedule.zig").towerWindow(now);
    info.begin_ts = season_window.begin;
    info.end_ts = season_window.end;
    info.max_unlock_difficulty = 1;
    info.quick_pass_id = 0;
}

pub fn findGroupIndex(info: *const TowerState, difficulty: i32, season: i32) ?usize {
    for (info.groups, 0..) |group, index| {
        if (group.difficulty == difficulty and group.season == season) return index;
    }
    return null;
}

pub fn findGroupConst(info: *const TowerState, difficulty: i32, season: i32) ?*const TowerGroupSave {
    const index = findGroupIndex(info, difficulty, season) orelse return null;
    return &info.groups[index];
}

pub fn findFloorConst(
    info: *const TowerState,
    difficulty: i32,
    season: i32,
    tower_config_id: i32,
) ?*const TowerFloorSave {
    const group = findGroupConst(info, difficulty, season) orelse return null;
    for (group.floors) |*floor| {
        if (floor.tower_config_id == tower_config_id) return floor;
    }
    return null;
}

pub fn ensureGroup(info: *TowerState, gpa: Allocator, difficulty: i32, season: i32) !usize {
    if (findGroupIndex(info, difficulty, season)) |index| return index;
    const old = info.groups;
    const next = try gpa.alloc(TowerGroupSave, old.len + 1);
    @memcpy(next[0..old.len], old);
    next[old.len] = .{ .season = season, .difficulty = difficulty };
    if (old.len != 0) gpa.free(old);
    info.groups = next;
    return old.len;
}

pub fn upsertFloor(
    info: *TowerState,
    gpa: Allocator,
    difficulty: i32,
    season: i32,
    src: TowerFloorSave,
) !usize {
    const group_index = try ensureGroup(info, gpa, difficulty, season);
    const group = &info.groups[group_index];
    for (group.floors, 0..) |*existing, index| {
        if (existing.tower_config_id != src.tower_config_id) continue;
        if (src.star >= existing.star) {
            const cloned = try cloneFloor(gpa, src);
            freeFloor(gpa, existing);
            group.floors[index] = cloned;
        }
        return group_index;
    }

    const cloned = try cloneFloor(gpa, src);
    errdefer {
        var tmp = cloned;
        freeFloor(gpa, &tmp);
    }
    const old = group.floors;
    const next = try gpa.alloc(TowerFloorSave, old.len + 1);
    @memcpy(next[0..old.len], old);
    next[old.len] = cloned;
    if (old.len != 0) gpa.free(old);
    group.floors = next;
    return group_index;
}

pub fn removeFloor(
    info: *TowerState,
    gpa: Allocator,
    difficulty: i32,
    season: i32,
    tower_config_id: i32,
) !bool {
    const group_index = findGroupIndex(info, difficulty, season) orelse return false;
    const group = &info.groups[group_index];
    var found: ?usize = null;
    for (group.floors, 0..) |floor, index| {
        if (floor.tower_config_id == tower_config_id) {
            found = index;
            break;
        }
    }
    const remove_index = found orelse return false;
    freeFloor(gpa, &group.floors[remove_index]);
    if (group.floors.len == 1) {
        gpa.free(group.floors);
        group.floors = &.{};
        return true;
    }
    const next = try gpa.alloc(TowerFloorSave, group.floors.len - 1);
    @memcpy(next[0..remove_index], group.floors[0..remove_index]);
    @memcpy(next[remove_index..], group.floors[remove_index + 1 ..]);
    gpa.free(group.floors);
    group.floors = next;
    return true;
}

pub fn hasRewardIndex(info: *const TowerState, difficulty: i32, season: i32, index: i32) bool {
    const group = findGroupConst(info, difficulty, season) orelse return false;
    for (group.received_reward_indices) |value| {
        if (value == index) return true;
    }
    return false;
}

pub fn addRewardIndex(info: *TowerState, gpa: Allocator, difficulty: i32, season: i32, index: i32) !bool {
    if (hasRewardIndex(info, difficulty, season, index)) return false;
    const group_index = try ensureGroup(info, gpa, difficulty, season);
    const group = &info.groups[group_index];
    const old = group.received_reward_indices;
    const next = try gpa.alloc(i32, old.len + 1);
    @memcpy(next[0..old.len], old);
    next[old.len] = index;
    if (old.len != 0) gpa.free(old);
    group.received_reward_indices = next;
    return true;
}

pub fn totalStars(info: *const TowerState, difficulty: i32, season: i32) i32 {
    const group = findGroupConst(info, difficulty, season) orelse return 0;
    var total: i32 = 0;
    for (group.floors) |floor| {
        total += @max(floor.star, 0);
    }
    return total;
}

pub fn seasonStarTotal(info: *const TowerState, season: i32, difficulty: i32) i32 {
    var total = totalStars(info, difficulty, season);
    for (info.history) |entry| {
        if (entry.season == season and entry.difficulty == difficulty) {
            total += @max(entry.total_stars, 0);
        }
    }
    return total;
}
