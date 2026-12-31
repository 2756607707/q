const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const QuestInfo = @import("../../fs/QuestInfo.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const truth = @import("travel_task_truth.zig");

/// Re-exported so the shared tests40 suite can reach the completion predicate
/// from either tree: only this tree defines it, and a test picks it up with
/// @hasDecl(travel, "task_truth").
pub const task_truth = truth;

const Allocator = std.mem.Allocator;
const ThemeTravelState = ActivityExtraInfo.ThemeTravelState;
const ChallengeProgress = ActivityExtraInfo.ChallengeProgress;

/// A task the player cannot evidence yet reports its own status instead of a
/// hard-coded "finish". Claimed wins over done so a repeat claim is rejected by
/// the same predicate the crate reads. ConditionTask and ActivityTask carry
/// distinct state enums, so each has its own mapper.
fn conditionTaskStatus(task_done: bool, claimed: bool) pb.ConditionTaskState {
    if (claimed) return .ConditionTaskTaken;
    return if (task_done) .ConditionTaskFinish else .ConditionTaskRunning;
}

fn activityTaskStatus(task_done: bool, claimed: bool) pb.ActivityTaskState {
    if (claimed) return .ActivityTaskTaken;
    return if (task_done) .ActivityTaskFinish else .ActivityTaskRunning;
}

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
    quest_info: *const QuestInfo,
    teleport_state: *const TeleportState,
) !pb.RealmBetweenActivityInfo {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.realm_between, assets, activity_id);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.realm_between_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        const done = truth.taskDone(assets, quest_info, teleport_state, activity_id, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = if (done or claimed) 1 else 0,
            .Target = 1,
            .Status = conditionTaskStatus(done, claimed),
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    // Only areas the player has evidenced are pushed. UnLockAreas=all would
    // unlock every gated region on a fresh account.
    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!truth.areaUnlocked(assets, teleport_state, row.UnLockCondition)) continue;
        try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.RealmBetweenMotorcycleInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        // HistorySoarScore is the player's own best score, never the target.
        // Reporting the target would mark every tier claimable for a player
        // who never played.
        const history_score: i32 = if (progress) |p| p.history_score else 0;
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
    quest_info: *const QuestInfo,
    teleport_state: *const TeleportState,
) !pb.RoadBookActivityInfo {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.road_book, assets, activity_id);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.road_book_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        const done = truth.taskDone(assets, quest_info, teleport_state, activity_id, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = if (done or claimed) 1 else 0,
            .Target = 1,
            .Status = conditionTaskStatus(done, claimed),
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!truth.areaUnlocked(assets, teleport_state, row.UnLockCondition)) continue;
        try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.RoadBookMotorcycleInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.motorcycle_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        // HistorySoarScore is the player's OWN best score. The challenge's
        // NeedScore is the target that score must beat, not a stand-in for it:
        // reporting the target as history would mark every tier 0 (claimable)
        // and hand out rewards nobody earned. A play with no record is 0.
        const history_score: i32 = if (progress) |p| p.history_score else 0;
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
    quest_info: *const QuestInfo,
    teleport_state: *const TeleportState,
) !pb.MapTravelActivityData {
    const state = ActivityExtraInfo.themeTravelState(info, activity_id);
    const config = getConfig(.map_travel, assets, activity_id);

    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.travel_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = ActivityExtraInfo.containsId(state.claimed_tasks, row.TaskId);
        const done = truth.taskDone(assets, quest_info, teleport_state, activity_id, row.TaskId);
        try tasks.append(arena, .{
            .Id = row.TaskId,
            .Current = if (done or claimed) 1 else 0,
            .Target = 1,
            .Status = activityTaskStatus(done, claimed),
        });
    }

    var monster_gain: std.ArrayList(i32) = .empty;
    for (assets.tables.phantom_gain.items) |row| {
        if (row.ActivityId == activity_id) try monster_gain.append(arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.travel_task_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!truth.areaUnlocked(assets, teleport_state, row.UnLockCondition)) continue;
        try areas.append(arena, row.Id);
    }

    var soar_levels: std.ArrayList(pb.SoarLevelPlayInfo) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (assets.tables.soar_challenge.items) |row| {
        if (ActivityExtraInfo.containsId(seen_plays.items, row.LevelPlayId)) continue;
        try seen_plays.append(arena, row.LevelPlayId);
        const progress = challengeProgressFor(state, row.LevelPlayId);
        // HistorySoarScore is the player's own best score, never the target.
        const history_score: i32 = if (progress) |p| p.history_score else 0;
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
