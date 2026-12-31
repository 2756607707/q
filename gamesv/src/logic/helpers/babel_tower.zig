const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const Connection = @import("../../network/Connection.zig");
const BabelTowerInfo = @import("../../fs/BabelTowerInfo.zig");
const DailyResetScheduler = @import("../schedulers/DailyResetScheduler.zig");

const log = std.log.scoped(.babel_tower);

pub const QuestLists = struct {
    normal: std.ArrayList(pb.ActivityTask) = .empty,
    daily: std.ArrayList(pb.ActivityTask) = .empty,
};

pub fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

pub fn activityItemId(assets: *const Assets, activity_id: i32) i32 {
    if (assets.tables.babel_tower_activity.getDataById(activity_id)) |row| return row.ItemId;
    return 0;
}

fn preLevelMet(info: *const BabelTowerInfo, pre_levels: []const i32) bool {
    if (pre_levels.len == 0) return true;
    for (pre_levels) |level_id| {
        const progress = info.findLevel(level_id) orelse continue;
        if (progress.passed or progress.best_star > 0) return true;
    }
    return false;
}

pub fn isDeTermUnlocked(assets: *const Assets, info: *const BabelTowerInfo, de_term_id: i32) bool {
    const row = assets.tables.babel_tower_de_term.getDataById(de_term_id) orelse return false;
    return preLevelMet(info, row.DifficultPreLevel);
}

pub fn isBuffUnlocked(assets: *const Assets, info: *const BabelTowerInfo, buff_id: i32) bool {
    const row = assets.tables.babel_tower_buff.getDataById(buff_id) orelse return false;
    return preLevelMet(info, row.DifficultPreLevel);
}

pub fn buildDeTermUnlocks(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: *const BabelTowerInfo,
) !std.ArrayList(pb.BabelDebuff) {
    var list: std.ArrayList(pb.BabelDebuff) = .empty;
    for (assets.tables.babel_tower_de_term.items) |row| {
        try list.append(arena, .{
            .BuffId = row.Id,
            .Unlocked = isDeTermUnlocked(assets, info, row.Id),
        });
    }
    return list;
}

pub fn buildBuffUnlocks(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: *const BabelTowerInfo,
) !std.ArrayList(pb.BabelBuff) {
    var list: std.ArrayList(pb.BabelBuff) = .empty;
    for (assets.tables.babel_tower_buff.items) |row| {
        try list.append(arena, .{
            .BuffId = row.Id,
            .Unlocked = isBuffUnlocked(assets, info, row.Id),
        });
    }
    return list;
}

pub fn buildLevelDataList(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: *const BabelTowerInfo,
    activity_id: i32,
) !std.ArrayList(pb.BabelTowerData) {
    var list: std.ArrayList(pb.BabelTowerData) = .empty;

    for (assets.tables.babel_tower_level.items) |level| {
        if (activity_id != 0 and level.ActivityId != activity_id) continue;

        const progress = info.findLevel(level.Id);

        var de_terms: std.ArrayList(i32) = .empty;
        if (progress) |p| {
            if (p.de_term_ids.len > 0) try de_terms.appendSlice(arena, p.de_term_ids);
        }
        if (de_terms.items.len == 0) try de_terms.appendSlice(arena, level.FixBabelDeTermds);

        var roles: std.ArrayList(i32) = .empty;
        var pass_roles: std.ArrayList(i32) = .empty;
        var pass_buffs: std.ArrayList(i32) = .empty;
        var skill_branches: std.ArrayList(i32) = .empty;
        var best_star: i32 = 0;
        var passed = false;
        var best_time: i32 = 0;
        if (progress) |p| {
            try roles.appendSlice(arena, p.role_ids);
            try pass_roles.appendSlice(arena, p.pass_role_ids);
            try pass_buffs.appendSlice(arena, p.pass_buff_ids);
            try skill_branches.appendSlice(arena, p.skill_branch_ids);
            best_star = p.best_star;
            passed = p.passed;
            best_time = p.best_time;
        }

        try list.append(arena, .{
            .BabelTowerLevelId = level.Id,
            .UnlockTime = 0,
            .NormalLevelBuffs = de_terms,
            .RoleIds = roles,
            .HardLevelBuffs = .empty,
            .HardLevelItems = .empty,
            .HardLevelStar = best_star,
            .HasPassed = passed,
            .MaxPassRoleSelection = pass_roles,
            .MaxPassBuffSelection = pass_buffs,
            .MaxPassStar = best_star,
            .SkillBranchId = skill_branches,
            .MaxPassUseTime = best_time,
        });
    }

    return list;
}

pub fn isSelectedDailyTask(
    assets: *const Assets,
    row: Assets.DataTables.BabelTowerDailyTask,
    day: i64,
) bool {
    var total_weight: i64 = 0;
    for (assets.tables.babel_tower_daily_task.items) |candidate| {
        if (candidate.ActivityId != row.ActivityId or candidate.GroupId != row.GroupId) continue;
        total_weight += @max(candidate.Weight, 1);
    }
    if (total_weight <= 0) return false;

    var pick = @mod(day *% @as(i64, 1103515245) +% @as(i64, row.GroupId), total_weight);
    for (assets.tables.babel_tower_daily_task.items) |candidate| {
        if (candidate.ActivityId != row.ActivityId or candidate.GroupId != row.GroupId) continue;
        const weight: i64 = @max(candidate.Weight, 1);
        if (pick < weight) return candidate.TaskId == row.TaskId;
        pick -= weight;
    }
    return false;
}

pub fn normalTaskComplete(assets: *const Assets, info: *const BabelTowerInfo, level_id: i32) bool {
    _ = assets;
    const progress = info.findLevel(level_id) orelse return false;
    return progress.passed or progress.best_star > 0;
}

pub fn buildQuests(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: *const BabelTowerInfo,
    activity_id: i32,
    day: i64,
) !QuestLists {
    var result: QuestLists = .{};

    for (assets.tables.babel_tower_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const complete = normalTaskComplete(assets, info, row.LevelId);
        const claimed = info.isNormalClaimed(row.TaskId);
        const state: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (complete)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try result.normal.append(arena, .{
            .Id = row.TaskId,
            .Current = if (complete) 1 else 0,
            .Target = 1,
            .Status = state,
            .PreItemMap = .empty,
        });
    }

    for (assets.tables.babel_tower_daily_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!isSelectedDailyTask(assets, row, day)) continue;
        const claimed = info.dailyClaimedOn(row.TaskId, day);
        const state: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else
            .ActivityTaskFinish;
        try result.daily.append(arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = state,
            .PreItemMap = .empty,
        });
    }

    return result;
}

pub fn buildActivityData(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: *const BabelTowerInfo,
    item_count: i32,
    activity_id: i32,
    now: i64,
) !pb.BabelTowerActivity {
    const level_data = try buildLevelDataList(arena, assets, info, activity_id);
    const de_term_unlocks = try buildDeTermUnlocks(arena, assets, info);
    const buff_unlocks = try buildBuffUnlocks(arena, assets, info);
    const day = DailyResetScheduler.dayIndex(now);
    const quests = try buildQuests(arena, assets, info, activity_id, day);

    return .{
        .BabelTowerDataList = level_data,
        .BabelDebuffUnlocks = de_term_unlocks,
        .BabelBuffUnlocks = buff_unlocks,
        .NormalQuest = quests.normal,
        .DailyQuest = quests.daily,
        .CurrentItemCount = item_count,
        .ShowName = info.showName(activity_id),
    };
}

pub fn checkDeTermMutex(
    assets: *const Assets,
    level: Assets.DataTables.BabelTowerLevel,
    selected_ids: []const i32,
) bool {
    for (level.BabelTowerDeTermMutexArray) |mutex_id| {
        const mutex = assets.tables.babel_tower_de_term_mutex.getDataById(mutex_id) orelse continue;
        var matched: usize = 0;
        for (selected_ids) |de_term_id| {
            const row = assets.tables.babel_tower_de_term.getDataById(de_term_id) orelse continue;
            for (mutex.MutexDeTermGroup) |group_id| {
                if (row.GroupId == group_id) {
                    matched += 1;
                    break;
                }
            }
        }
        if (matched > 1) return false;
    }
    return true;
}

/// Records a completed challenge for a level. Dungeon/settlement integration can
/// call this once battle results are known. Returns true when persisted data changed.
pub fn recordChallengeResult(
    gpa: std.mem.Allocator,
    assets: *const Assets,
    info: *BabelTowerInfo,
    level_id: i32,
    star: i32,
    pass_time: i32,
    role_ids: []const i32,
    buff_ids: []const i32,
    skill_branch_ids: []const i32,
    de_term_ids: []const i32,
) !bool {
    const level = assets.tables.babel_tower_level.getDataById(level_id) orelse return false;
    const progress = try info.ensureLevel(gpa, level_id);
    var changed = false;

    if (role_ids.len > 0) {
        try BabelTowerInfo.replaceIntList(gpa, &progress.role_ids, role_ids);
        changed = true;
    }
    if (buff_ids.len > 0) {
        try BabelTowerInfo.replaceIntList(gpa, &progress.buff_ids, buff_ids);
        changed = true;
    }
    if (skill_branch_ids.len > 0) {
        try BabelTowerInfo.replaceIntList(gpa, &progress.skill_branch_ids, skill_branch_ids);
        changed = true;
    }
    if (de_term_ids.len > 0) {
        try BabelTowerInfo.replaceIntList(gpa, &progress.de_term_ids, de_term_ids);
        changed = true;
    }

    const passed = star >= level.PassStar;
    if (star > progress.best_star) {
        progress.best_star = star;
        changed = true;
    }
    if (passed) {
        progress.passed = true;
        changed = true;
        if (role_ids.len > 0) try BabelTowerInfo.replaceIntList(gpa, &progress.pass_role_ids, role_ids);
        if (buff_ids.len > 0) try BabelTowerInfo.replaceIntList(gpa, &progress.pass_buff_ids, buff_ids);
        if (pass_time > 0 and (progress.best_time == 0 or pass_time < progress.best_time)) {
            progress.best_time = pass_time;
        }
    }

    return changed;
}
