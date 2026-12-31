const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const comp_util = @import("../component/comp_util.zig");
const file_util = @import("../../fs/file_util.zig");
const TowerState = @import("../../fs/TowerState.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.tower);
const season_schedule = @import("season_schedule.zig");

const day_seconds: i64 = 24 * 60 * 60;
pub const season_duration_seconds: i64 = season_schedule.period_28d_seconds;
const tower_time_limit_seconds: i32 = 480;

pub const RewardEntryView = struct {
    index: usize = 0,
    target: i32 = 0,
    drop_id: i32 = 0,
};

pub const TargetResult = struct {
    star: i32 = 0,
    indices: std.ArrayList(i32) = .empty,
    no_harm: bool = true,
    clear_time: i32 = 0,
};

const FloorConfig = Assets.DataTables.TowerConfig;

pub fn loadState(gpa: std.mem.Allocator, fs: *FileSystem, player_id: i32) TowerState {
    var scratch_state = std.heap.ArenaAllocator.init(gpa);
    defer scratch_state.deinit();
    const loaded = file_util.loadZon(
        TowerState,
        gpa,
        scratch_state.allocator(),
        fs,
        "player/{d}/{s}",
        .{ player_id, TowerState.data_path },
    ) catch |err| blk: {
        log.err("failed to load tower state for player {d}: {t}", .{ player_id, err });
        break :blk null;
    };
    return loaded orelse .{};
}

pub fn saveState(fs: *FileSystem, player_id: i32, info: *const TowerState, arena: std.mem.Allocator) !void {
    const path = try std.fmt.allocPrint(arena, "player/{d}/{s}", .{ player_id, TowerState.data_path });
    try comp_util.saveStruct(fs, info.*, path, arena);
}

pub fn activeSeason(assets: *const Assets) i32 {
    var season: i32 = 0;
    for (assets.tables.tower_season.items) |row| {
        if (row.Id > season) season = row.Id;
    }
    if (season > 0) return season;
    for (assets.tables.tower_config.items) |row| {
        if (row.Difficulty == 3 and row.Season > season) season = row.Season;
    }
    return season;
}

pub fn maxDifficulty(assets: *const Assets) i32 {
    var result: i32 = 0;
    for (assets.tables.tower_difficulty.items) |row| {
        if (row.Difficulty > result) result = row.Difficulty;
    }
    for (assets.tables.tower_config.items) |row| {
        if (row.Difficulty > result) result = row.Difficulty;
    }
    return @max(result, 1);
}

pub fn ensureState(
    state: *TowerState,
    gpa: std.mem.Allocator,
    assets: *const Assets,
    now: i64,
) bool {
    const window = season_schedule.towerWindow(now);
    const fallback_season = activeSeason(assets);
    const season = if (window.season_id > 0) window.season_id else fallback_season;
    if (season <= 0) return false;
    var changed = false;
    if (state.season != season) {
        state.resetForSeason(gpa, season, now);
        changed = true;
    } else {
        if (state.data_season <= 0) {
            state.data_season = season;
            changed = true;
        }
        if (state.begin_ts != window.begin or state.end_ts != window.end) {
            state.begin_ts = window.begin;
            state.end_ts = window.end;
            changed = true;
        }
    }
    const max_diff = maxDifficulty(assets);
    if (state.max_unlock_difficulty < 1) {
        state.max_unlock_difficulty = 1;
        changed = true;
    }
    if (state.max_unlock_difficulty > max_diff) {
        state.max_unlock_difficulty = max_diff;
        changed = true;
    }
    if (state.data_season <= 0) {
        state.data_season = season;
        changed = true;
    }
    return changed;
}

pub fn configMatches(config: FloorConfig, difficulty: i32, season: i32) bool {
    if (config.Difficulty != difficulty) return false;
    if (difficulty == 3) return config.Season == season;
    return config.Season == 0 or config.Season == season;
}

pub fn configMatchesSeason(config: FloorConfig, season: i32) bool {
    return configMatches(config, config.Difficulty, season);
}

fn floorLessThan(_: void, a: FloorConfig, b: FloorConfig) bool {
    if (a.AreaNum != b.AreaNum) return a.AreaNum < b.AreaNum;
    if (a.Floor != b.Floor) return a.Floor < b.Floor;
    return a.Id < b.Id;
}

pub fn collectFloorConfigs(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
) !std.ArrayList(FloorConfig) {
    var rows: std.ArrayList(FloorConfig) = .empty;
    for (assets.tables.tower_config.items) |row| {
        if (!configMatches(row, difficulty, season)) continue;
        try rows.append(alloc, row);
    }
    std.mem.sort(FloorConfig, rows.items, {}, floorLessThan);
    return rows;
}

pub fn rewardGroupForSeason(assets: *const Assets, season: i32) i32 {
    if (assets.tables.tower_season.getDataById(season)) |row| {
        if (row.RewardGroup > 0) return row.RewardGroup;
    }
    return 1;
}

pub fn collectRewardEntries(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
) !std.ArrayList(RewardEntryView) {
    var entries: std.ArrayList(RewardEntryView) = .empty;
    const group_id = rewardGroupForSeason(assets, season);
    for (assets.tables.tower_season_reward.items) |row| {
        if (row.Difficulty != difficulty or row.RewardGroup != group_id) continue;
        for (row.Reward, 0..) |reward, index| {
            try entries.append(alloc, .{
                .index = index,
                .target = reward.Item1,
                .drop_id = reward.Item2,
            });
        }
        if (entries.items.len > 0) return entries;
    }
    if (assets.tables.tower_difficulty.getDataById(difficulty)) |row| {
        for (row.Reward, 0..) |reward, index| {
            try entries.append(alloc, .{
                .index = index,
                .target = reward.Item1,
                .drop_id = reward.Item2,
            });
        }
    }
    return entries;
}

pub fn collectDifficultyIds(
    alloc: std.mem.Allocator,
    assets: *const Assets,
) !std.ArrayList(i32) {
    var ids: std.ArrayList(i32) = .empty;
    for (assets.tables.tower_difficulty.items) |row| {
        var found = false;
        for (ids.items) |existing| {
            if (existing == row.Difficulty) {
                found = true;
                break;
            }
        }
        if (!found and row.Difficulty > 0) try ids.append(alloc, row.Difficulty);
    }
    for (assets.tables.tower_config.items) |row| {
        var found = false;
        for (ids.items) |existing| {
            if (existing == row.Difficulty) {
                found = true;
                break;
            }
        }
        if (!found and row.Difficulty > 0) try ids.append(alloc, row.Difficulty);
    }
    std.mem.sort(i32, ids.items, {}, struct {
        fn lessThan(_: void, a: i32, b: i32) bool {
            return a < b;
        }
    }.lessThan);
    return ids;
}

pub fn buildFloorInfo(
    alloc: std.mem.Allocator,
    state: *const TowerState,
    config: FloorConfig,
) !pb.TowerFloorPb {
    var floor_out: pb.TowerFloorPb = .{
        .TowerConfigId = config.Id,
        .Star = 0,
        .StarIndex = .empty,
        .Formation = .empty,
        .IsQuickPass = false,
    };
    const floor = TowerState.findFloorConst(
        state,
        config.Difficulty,
        if (config.Difficulty == 3) config.Season else state.season,
        config.Id,
    ) orelse return floor_out;
    floor_out.Star = @max(floor.star, 0);
    floor_out.IsQuickPass = floor.is_quick_pass;
    for (floor.star_indices) |index| try floor_out.StarIndex.append(alloc, index);
    for (floor.roles) |role| try floor_out.Formation.append(alloc, .{
        .RoleId = role.role_id,
        .LeaveSkillId = role.skill_id,
        .SkillBranchId = role.skill_branch_id,
    });
    return floor_out;
}

pub fn floorSaveToPb(alloc: std.mem.Allocator, floor: TowerState.TowerFloorSave) !pb.TowerFloorPb {
    var out: pb.TowerFloorPb = .{
        .TowerConfigId = floor.tower_config_id,
        .Star = @max(floor.star, 0),
        .IsQuickPass = floor.is_quick_pass,
    };
    for (floor.star_indices) |index| try out.StarIndex.append(alloc, index);
    for (floor.roles) |role| try out.Formation.append(alloc, .{
        .RoleId = role.role_id,
        .LeaveSkillId = role.skill_id,
        .SkillBranchId = role.skill_branch_id,
    });
    return out;
}

pub fn buildDifficultyInfo(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    state: *const TowerState,
    difficulty: i32,
    season: i32,
) !pb.TowerDifficultyPb {
    const rows = try collectFloorConfigs(alloc, assets, difficulty, season);
    var areas: std.ArrayList(pb.TowerAreaPb) = .empty;
    var current_area: i32 = -1;
    var current_floors: std.ArrayList(pb.TowerFloorPb) = .empty;
    for (rows.items) |config| {
        if (config.AreaNum != current_area) {
            if (current_area >= 0) {
                try areas.append(alloc, .{ .AreaNum = current_area, .TowerFloors = current_floors });
            }
            current_area = config.AreaNum;
            current_floors = .empty;
        }
        try current_floors.append(alloc, try buildFloorInfo(alloc, state, config));
    }
    if (current_area >= 0) {
        try areas.append(alloc, .{ .AreaNum = current_area, .TowerFloors = current_floors });
    }

    var received: std.ArrayList(i32) = .empty;
    if (TowerState.findGroupConst(state, difficulty, season)) |group| {
        for (group.received_reward_indices) |index| {
            try received.append(alloc, index);
        }
    }

    return .{
        .Difficulty = difficulty,
        .RewardIndex = received,
        .TowerAreas = areas,
        .MaxStar = TowerState.totalStars(state, difficulty, season),
    };
}

pub fn buildTowerInfo(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    state: *const TowerState,
) !pb.TowerInfo {
    const season = if (state.season > 0) state.season else activeSeason(assets);
    const difficulties = try collectDifficultyIds(alloc, assets);
    var infos: std.ArrayList(pb.TowerDifficultyPb) = .empty;
    for (difficulties.items) |difficulty| {
        try infos.append(alloc, try buildDifficultyInfo(alloc, assets, state, difficulty, season));
    }
    return .{
        .CurrentSeason = season,
        .DataSeason = if (state.data_season > 0) state.data_season else season,
        .TowerDifficulties = infos,
        .BeginTime = state.begin_ts,
        .EndTime = state.end_ts,
        .MaxUnlockDifficulty = state.max_unlock_difficulty,
        .QuickPassId = state.quick_pass_id,
    };
}

pub fn allFloorsRecorded(
    state: *const TowerState,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
) bool {
    var count: usize = 0;
    for (assets.tables.tower_config.items) |config| {
        if (!configMatches(config, difficulty, season)) continue;
        count += 1;
        if (TowerState.findFloorConst(state, difficulty, season, config.Id) == null) return false;
    }
    return count > 0;
}

// Doc item: TowerQuickPass.json ships two tiers (Num 24 / 30 and a list of
// "difficulty:area:floor" instance keys). A tier becomes available once the
// player holds that many total stars across the current season, and then
// every floor listed in it is auto-marked cleared. Nothing else in the
// codebase ever wrote quick_pass_id, so the feature stayed permanently dark.
const tower_quick_pass_area_prefix = "3:";

fn quickPassStarTotal(
    state: *const TowerState,
    difficulty: i32,
    season: i32,
) i32 {
    var total: i32 = 0;
    for (state.groups) |group| {
        if (group.season != season) continue;
        total += TowerState.totalStars(state, group.difficulty, season);
    }
    if (total == 0) total = TowerState.totalStars(state, difficulty, season);
    return total;
}

fn quickPassKeyMatches(
    key: []const u8,
    config: FloorConfig,
) bool {
    // QuickPassInst keys are "difficulty:area:floor".
    var it = std.mem.splitScalar(u8, key, ':');
    const diff_raw = it.next() orelse return false;
    const area_raw = it.next() orelse return false;
    const floor_raw = it.next() orelse return false;
    const diff = std.fmt.parseInt(i32, std.mem.trim(u8, diff_raw, " \t"), 10) catch return false;
    const area = std.fmt.parseInt(i32, std.mem.trim(u8, area_raw, " \t"), 10) catch return false;
    const floor = std.fmt.parseInt(i32, std.mem.trim(u8, floor_raw, " \t"), 10) catch return false;
    return config.Difficulty == diff and config.AreaNum == area and config.Floor == floor;
}

/// Marks the best eligible quick-pass tier and fills in every floor it lists.
/// Returns true when anything changed, so the caller knows to save state.
pub fn applyQuickPass(
    gpa: std.mem.Allocator,
    state: *TowerState,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
    now: i64,
) !bool {
    const stars = quickPassStarTotal(state, difficulty, season);
    var best_id: i32 = 0;
    var best_num: i32 = -1;
    for (assets.tables.tower_quick_pass.items) |row| {
        if (row.Num <= 0) continue;
        if (stars < row.Num) continue;
        if (row.Num > best_num) {
            best_num = row.Num;
            best_id = row.Id;
        }
    }
    if (best_id <= 0) return false;

    var changed = false;
    if (state.quick_pass_id != best_id) {
        state.quick_pass_id = best_id;
        changed = true;
    }
    const row = assets.tables.tower_quick_pass.getDataById(best_id) orelse return changed;
    for (assets.tables.tower_config.items) |config| {
        if (!configMatches(config, difficulty, season)) continue;
        var listed = false;
        for (row.QuickPassInst) |key| {
            if (quickPassKeyMatches(key, config)) {
                listed = true;
                break;
            }
        }
        if (!listed) continue;
        if (TowerState.findFloorConst(state, difficulty, season, config.Id)) |existing| {
            if (existing.is_quick_pass) continue;
        }
        const save: TowerState.TowerFloorSave = .{
            .tower_config_id = config.Id,
            .season = season,
            .difficulty = config.Difficulty,
            .star = 3,
            .star_indices = try gpa.dupe(i32, &[_]i32{ 0, 1, 2 }),
            .roles = &.{},
            .is_quick_pass = true,
            .clear_time = 0,
            .no_harm = true,
            .updated_at = now,
        };
        _ = try TowerState.upsertFloor(state, gpa, difficulty, season, save);
        changed = true;
    }
    return changed;
}

pub fn afterFloorCommitted(
    state: *TowerState,
    assets: *const Assets,
    difficulty: i32,
    season: i32,
) void {
    if (difficulty != state.max_unlock_difficulty) return;
    const next = difficulty + 1;
    if (next > maxDifficulty(assets)) return;
    if (allFloorsRecorded(state, assets, difficulty, season)) {
        state.max_unlock_difficulty = next;
    }
}

pub fn computeTargets(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    config: FloorConfig,
    elapsed_seconds: i32,
    no_harm: bool,
) !TargetResult {
    var result: TargetResult = .{
        .no_harm = no_harm,
        .clear_time = @max(elapsed_seconds, 0),
    };
    const remaining = @max(tower_time_limit_seconds - @max(elapsed_seconds, 0), 0);
    const count = @min(config.TargetConfig.len, @min(config.Target.len, 3));
    var index: usize = 0;
    while (index < 3) : (index += 1) {
        var achieved = false;
        if (index < count) {
            const target_id = config.TargetConfig[index];
            if (assets.tables.tower_target.getDataById(target_id)) |row| {
                const param: i32 = if (row.Params.len > 0) row.Params[0] else 0;
                switch (row.TargetType) {
                    1 => achieved = if (param <= 0) true else remaining >= param,
                    2 => achieved = if (param == 0) no_harm else no_harm,
                    else => achieved = false,
                }
            } else {
                const threshold = config.Target[index];
                achieved = if (threshold <= 0) true else remaining >= threshold;
            }
        }
        if (achieved) {
            try result.indices.append(alloc, @intCast(index));
            result.star += 1;
        }
    }
    return result;
}

pub fn makeFloorSave(
    gpa: std.mem.Allocator,
    config: FloorConfig,
    season: i32,
    result: *const TargetResult,
    roles: []const TowerState.TowerRoleSave,
    now_seconds: i64,
) !TowerState.TowerFloorSave {
    var save: TowerState.TowerFloorSave = .{
        .tower_config_id = config.Id,
        .season = season,
        .difficulty = config.Difficulty,
        .star = result.star,
        .is_quick_pass = false,
        .clear_time = result.clear_time,
        .no_harm = result.no_harm,
        .updated_at = now_seconds,
    };
    if (result.indices.items.len != 0) {
        save.star_indices = try gpa.dupe(i32, result.indices.items);
    }
    errdefer if (save.star_indices.len != 0) gpa.free(save.star_indices);
    if (roles.len != 0) {
        save.roles = try gpa.dupe(TowerState.TowerRoleSave, roles);
    }
    return save;
}
