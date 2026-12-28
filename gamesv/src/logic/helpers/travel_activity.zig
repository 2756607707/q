const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");

const Allocator = std.mem.Allocator;
const ThemeTravelState = ActivityExtraInfo.ThemeTravelState;
const ChallengeProgress = ActivityExtraInfo.ChallengeProgress;

pub const realm_between_activity_id: i32 = 110500001;
pub const road_book_activity_id: i32 = 107600001;
pub const map_travel_activity_id: i32 = 103200001;

pub const TravelKind = enum {
    realm_between,
    road_book,
    map_travel,
};

pub const ConfigInfo = struct {
    max_level: i32 = 0,
    exp_item_id: i32 = 0,
    final_reward_id: i32 = 0,
};

pub const ChallengeRow = struct {
    id: i32 = 0,
    play_id: i32 = 0,
    need_score: i32 = 0,
    reward: i32 = 0,
    unlock_level: i32 = 0,
    unlock_quest_id: i32 = 0,
};

pub const ChallengeClaim = struct {
    play_id: i32 = 0,
    score: i32 = 0,
    receive_ids: []const i32 = &.{},
};

pub fn getConfig(kind: TravelKind, assets: *const Assets, activity_id: i32) ?ConfigInfo {
    switch (kind) {
        .realm_between => {
            const row = assets.tables.realm_between_config.getDataById(activity_id) orelse return null;
            return .{
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .road_book => {
            const row = assets.tables.road_book_config.getDataById(activity_id) orelse return null;
            return .{
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .map_travel => {
            const row = assets.tables.map_travel_config.getDataById(activity_id) orelse return null;
            return .{
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
    }
}

pub fn findTaskReward(kind: TravelKind, assets: *const Assets, activity_id: i32, task_id: i32) ?i32 {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_task.items) |row| {
                if (row.ActivityId == activity_id and row.TaskId == task_id) return row.TaskReward;
            }
        },
        .road_book => {
            for (assets.tables.road_book_task.items) |row| {
                if (row.ActivityId == activity_id and row.TaskId == task_id) return row.TaskReward;
            }
        },
        .map_travel => {
            for (assets.tables.travel_task.items) |row| {
                if (row.ActivityId == activity_id and row.TaskId == task_id) return row.TaskReward;
            }
        },
    }
    return null;
}

pub const TaskAreaGate = struct {
    /// The locked area the requested task belongs to, or 0 when it is open.
    locked_area: i32 = 0,
};

fn taskAreaId(kind: TravelKind, assets: *const Assets, activity_id: i32, task_id: i32) i32 {
    switch (kind) {
        .realm_between => for (assets.tables.realm_between_task.items) |row| {
            if (row.ActivityId == activity_id and row.TaskId == task_id) return row.AreaId;
        },
        .road_book => for (assets.tables.road_book_task.items) |row| {
            if (row.ActivityId == activity_id and row.TaskId == task_id) return row.AreaId;
        },
        .map_travel => for (assets.tables.travel_task.items) |row| {
            if (row.ActivityId == activity_id and row.TaskId == task_id) return row.AreaId;
        },
    }
    return 0;
}

/// Tasks are grouped by AreaId and areas unlock in ascending id order: every
/// task of every smaller area must be claimed before a larger one opens. The
/// first area of an activity is always open.
pub fn taskAreaGate(
    kind: TravelKind,
    assets: *const Assets,
    activity_id: i32,
    task_id: i32,
    state: ThemeTravelState,
) TaskAreaGate {
    const target_area = taskAreaId(kind, assets, activity_id, task_id);
    if (target_area == 0) return .{};

    var first_area: i32 = 0;
    var blocked = false;
    switch (kind) {
        .realm_between => for (assets.tables.realm_between_task.items) |row| {
            if (row.ActivityId != activity_id or row.AreaId == 0) continue;
            if (first_area == 0 or row.AreaId < first_area) first_area = row.AreaId;
            if (row.AreaId >= target_area) continue;
            if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) blocked = true;
        },
        .road_book => for (assets.tables.road_book_task.items) |row| {
            if (row.ActivityId != activity_id or row.AreaId == 0) continue;
            if (first_area == 0 or row.AreaId < first_area) first_area = row.AreaId;
            if (row.AreaId >= target_area) continue;
            if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) blocked = true;
        },
        .map_travel => for (assets.tables.travel_task.items) |row| {
            if (row.ActivityId != activity_id or row.AreaId == 0) continue;
            if (first_area == 0 or row.AreaId < first_area) first_area = row.AreaId;
            if (row.AreaId >= target_area) continue;
            if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) blocked = true;
        },
    }

    if (target_area == first_area) return .{};
    if (!blocked) return .{};
    return .{ .locked_area = target_area };
}

pub fn allTasksClaimedKind(
    kind: TravelKind,
    assets: *const Assets,
    activity_id: i32,
    state: ThemeTravelState,
) bool {
    var found_any = false;
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                found_any = true;
                if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) return false;
            }
        },
        .road_book => {
            for (assets.tables.road_book_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                found_any = true;
                if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) return false;
            }
        },
        .map_travel => {
            for (assets.tables.travel_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                found_any = true;
                if (!ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId)) return false;
            }
        },
    }
    return found_any;
}

pub fn findChallenge(kind: TravelKind, assets: *const Assets, challenge_id: i32) ?ChallengeRow {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.Id != challenge_id) continue;
                return .{
                    .id = row.Id,
                    .play_id = row.LevelPlayId,
                    .need_score = row.NeedScore,
                    .reward = row.Reward,
                    .unlock_level = row.UnlockTravelLevel,
                    .unlock_quest_id = row.UnlockQuestId,
                };
            }
        },
        .road_book => {
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.Id != challenge_id) continue;
                return .{
                    .id = row.Id,
                    .play_id = row.LevelPlayId,
                    .need_score = row.NeedScore,
                    .reward = row.Reward,
                    .unlock_level = row.UnlockTravelLevel,
                    .unlock_quest_id = row.UnlockQuestId,
                };
            }
        },
        .map_travel => {
            for (assets.tables.soar_challenge.items) |row| {
                if (row.Id != challenge_id) continue;
                return .{
                    .id = row.Id,
                    .play_id = row.LevelPlayId,
                    .need_score = row.NeedScore,
                    .reward = row.Reward,
                    .unlock_level = row.UnlockTravelLevel,
                    .unlock_quest_id = row.UnlockQuestId,
                };
            }
        },
    }
    return null;
}

pub fn maxScoreForPlay(kind: TravelKind, assets: *const Assets, play_id: i32) i32 {
    var max_score: i32 = 0;
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.LevelPlayId == play_id and row.NeedScore > max_score) max_score = row.NeedScore;
            }
        },
        .road_book => {
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.LevelPlayId == play_id and row.NeedScore > max_score) max_score = row.NeedScore;
            }
        },
        .map_travel => {
            for (assets.tables.soar_challenge.items) |row| {
                if (row.LevelPlayId == play_id and row.NeedScore > max_score) max_score = row.NeedScore;
            }
        },
    }
    return max_score;
}

pub fn requiredExpForLevelUp(kind: TravelKind, assets: *const Assets, activity_id: i32, current_level: i32) ?i32 {
    var has_current = false;
    var total: i64 = 0;
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) has_current = true;
                if (row.Level <= current_level) total += row.NeedExp;
            }
        },
        .road_book => {
            for (assets.tables.road_book_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) has_current = true;
                if (row.Level <= current_level) total += row.NeedExp;
            }
        },
        .map_travel => {
            for (assets.tables.map_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) has_current = true;
                if (row.Level <= current_level) total += row.NeedExp;
            }
        },
    }
    if (!has_current) return null;
    return @intCast(@min(total, @as(i64, std.math.maxInt(i32))));
}

pub fn levelUpRewardId(kind: TravelKind, assets: *const Assets, activity_id: i32, current_level: i32) ?i32 {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == current_level) return row.RewardDropId;
            }
        },
        .road_book => {
            for (assets.tables.road_book_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == current_level) return row.RewardDropId;
            }
        },
        .map_travel => {
            for (assets.tables.map_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == current_level) return row.RewardDropId;
            }
        },
    }
    return null;
}

pub fn challengeProgressFor(state: ThemeTravelState, play_id: i32) ?ChallengeProgress {
    for (state.challenges) |progress| {
        if (progress.play_id == play_id) return progress;
    }
    return null;
}

fn findChallengeProgressIndex(challenges: []const ChallengeProgress, play_id: i32) ?usize {
    for (challenges, 0..) |progress, index| {
        if (progress.play_id == play_id) return index;
    }
    return null;
}

pub fn isChallengeClaimed(state: ThemeTravelState, play_id: i32, reward_id: i32) bool {
    const progress = challengeProgressFor(state, play_id) orelse return false;
    return ActivityExtraInfo.containsId(progress.receive_ids, reward_id);
}

pub fn buildNextInfo(
    arena: Allocator,
    info: ActivityExtraInfo,
    activity_id: i32,
    new_level: ?i32,
    full_reward_received: ?bool,
    add_tasks: []const i32,
    challenge_claims: []const ChallengeClaim,
) !ActivityExtraInfo {
    const old_index = ActivityExtraInfo.findThemeTravelIndex(info, activity_id);
    var state: ThemeTravelState = if (old_index) |index|
        info.theme_travels[index]
    else
        .{ .activity_id = activity_id };

    if (new_level) |level| state.level = level;
    if (full_reward_received) |received| state.full_reward_received = received;
    state.claimed_tasks = try ActivityExtraInfo.appendUniqueSlice(arena, state.claimed_tasks, add_tasks);

    for (challenge_claims) |claim| {
        const old_progress_index = findChallengeProgressIndex(state.challenges, claim.play_id);
        const old_progress: ChallengeProgress = if (old_progress_index) |index|
            state.challenges[index]
        else
            .{ .play_id = claim.play_id };

        const new_progress: ChallengeProgress = .{
            .play_id = claim.play_id,
            .history_score = @max(old_progress.history_score, claim.score),
            .receive_ids = try ActivityExtraInfo.appendUniqueSlice(arena, old_progress.receive_ids, claim.receive_ids),
        };

        const new_len = state.challenges.len + if (old_progress_index == null) @as(usize, 1) else 0;
        const challenges = try arena.alloc(ChallengeProgress, new_len);
        if (state.challenges.len != 0) {
            @memcpy(challenges[0..state.challenges.len], state.challenges);
        }
        if (old_progress_index) |index| {
            challenges[index] = new_progress;
        } else {
            challenges[new_len - 1] = new_progress;
        }
        state.challenges = challenges;
    }

    return ActivityExtraInfo.withThemeTravel(arena, info, state, old_index);
}

fn copyIds(arena: Allocator, ids: []const i32) !std.ArrayList(i32) {
    var list: std.ArrayList(i32) = .empty;
    try list.appendSlice(arena, ids);
    return list;
}

pub fn buildRealmBetweenData(
    arena: Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.RealmBetweenActivityInfo {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.realm_between, assets, activity_id);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.realm_between_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_area.items) |row| {
        if (row.ActivityId == activity_id) try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.RealmBetweenMotorcycleInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        const max_config_score = maxScoreForPlay(.realm_between, assets, row.LevelPlayId);
        const history_score = if (progress) |p| @max(p.history_score, max_config_score) else max_config_score;
        const receive_ids: std.ArrayList(i32) = if (progress) |p| try copyIds(arena, p.receive_ids) else .empty;
        try soar_levels.append(arena, .{
            .MotorcyclePlayId = row.LevelPlayId,
            .HistorySoarScore = history_score,
            .ReceiveIds = receive_ids,
        });
    }

    const max_level = if (config) |cfg| cfg.max_level else 0;
    const level = std.math.clamp(state.level, 0, @max(max_level, 0));
    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monster_gain,
        .GetFullReward = state.full_reward_received,
        .RealmBetweenLevel = level,
        .UnLockAreas = areas,
        .SoarLevels = soar_levels,
    };
}

pub fn buildRoadBookData(
    arena: Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.RoadBookActivityInfo {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.road_book, assets, activity_id);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.road_book_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_area.items) |row| {
        if (row.ActivityId == activity_id) try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.RoadBookMotorcycleInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.motorcycle_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        const max_config_score = maxScoreForPlay(.road_book, assets, row.LevelPlayId);
        const history_score = if (progress) |p| @max(p.history_score, max_config_score) else max_config_score;
        const receive_ids: std.ArrayList(i32) = if (progress) |p| try copyIds(arena, p.receive_ids) else .empty;
        try soar_levels.append(arena, .{
            .MotorcyclePlayId = row.LevelPlayId,
            .HistorySoarScore = history_score,
            .ReceiveIds = receive_ids,
        });
    }

    const max_level = if (config) |cfg| cfg.max_level else 0;
    const level = std.math.clamp(state.level, 0, @max(max_level, 0));
    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monster_gain,
        .GetFullReward = state.full_reward_received,
        .RoadBookLevel = level,
        .UnLockAreas = areas,
        .SoarLevels = soar_levels,
    };
}

pub fn buildMapTravelData(
    arena: Allocator,
    assets: *const Assets,
    info: ActivityExtraInfo,
    activity_id: i32,
) !pb.MapTravelActivityData {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.map_travel, assets, activity_id);

    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.travel_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.travel_task_area.items) |row| {
        if (row.ActivityId == activity_id) try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.SoarLevelPlayInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.soar_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        const max_config_score = maxScoreForPlay(.map_travel, assets, row.LevelPlayId);
        const history_score = if (progress) |p| @max(p.history_score, max_config_score) else max_config_score;
        const receive_ids: std.ArrayList(i32) = if (progress) |p| try copyIds(arena, p.receive_ids) else .empty;
        try soar_levels.append(arena, .{
            .SoarLevelPlatId = row.LevelPlayId,
            .HistorySoarScore = history_score,
            .ReceiveIds = receive_ids,
        });
    }

    const max_level = if (config) |cfg| cfg.max_level else 0;
    const level = std.math.clamp(state.level, 0, @max(max_level, 0));
    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monster_gain,
        .GetFullReward = state.full_reward_received,
        .MapTravelLevel = level,
        .UnlockAreas = areas,
        .SoarLevels = soar_levels,
    };
}
