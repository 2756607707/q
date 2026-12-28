const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerMapComponent = @import("../component/player/PlayerMapComponent.zig");
const PlayerRegionalActivityComponent = @import("../component/player/PlayerRegionalActivityComponent.zig");
const RegionActivityInfo = @import("../../fs/RegionActivityInfo.zig");
const file_util = @import("../../fs/file_util.zig");
const reward = @import("reward.zig");
const condition_eval = @import("condition_eval.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.region_activity);

pub const Kind = RegionActivityInfo.Kind;

pub const ConfigView = struct {
    activity_id: i32,
    max_level: i32,
    exp_item_id: i32,
    final_reward_id: i32,
};

const ChallengeRow = struct {
    id: i32,
    level_play_id: i32,
    need_score: i32,
    reward_id: i32,
    unlock_travel_level: i32,
    unlock_quest_id: i32,
};

const PlayGate = struct {
    unlock_level: i32,
    unlock_quest_id: i32,
};

pub fn configForKind(assets: *const Assets, kind: Kind) ?ConfigView {
    switch (kind) {
        .realm_between => {
            if (assets.tables.realm_between_config.items.len == 0) return null;
            const row = assets.tables.realm_between_config.items[0];
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .road_book => {
            if (assets.tables.road_book_config.items.len == 0) return null;
            const row = assets.tables.road_book_config.items[0];
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .map_travel => {
            if (assets.tables.map_travel_config.items.len == 0) return null;
            const row = assets.tables.map_travel_config.items[0];
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
    }
}

pub fn configForActivity(assets: *const Assets, kind: Kind, activity_id: i32) ?ConfigView {
    switch (kind) {
        .realm_between => {
            const row = assets.tables.realm_between_config.getDataById(activity_id) orelse return null;
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .road_book => {
            const row = assets.tables.road_book_config.getDataById(activity_id) orelse return null;
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
        .map_travel => {
            const row = assets.tables.map_travel_config.getDataById(activity_id) orelse return null;
            return .{
                .activity_id = row.ActivityId,
                .max_level = row.MaxLevel,
                .exp_item_id = row.ExpItemId,
                .final_reward_id = row.FinalRewardId,
            };
        },
    }
}

pub fn buildRealmBetweenActivityData(
    alloc: mem.Alloc,
    assets: *const Assets,
    regional_comp: *const PlayerRegionalActivityComponent,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
    activity_id: i32,
) !pb.RealmBetweenActivityInfo {
    const progress = regional_comp.info.progressConst(.realm_between);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.realm_between_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const status: pb.ConditionTaskState = if (progress.containsTask(row.TaskId))
            .ConditionTaskTaken
        else
            .ConditionTaskFinish;
        try tasks.append(alloc.arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = status,
        });
    }

    var monsters: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_phantom_gain.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!progress.containsPhantom(row.Id)) continue;
        try monsters.append(alloc.arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!areaUnlockedRaw(assets, progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
        try areas.append(alloc.arena, row.Id);
    }

    var plays: std.ArrayList(pb.RealmBetweenMotorcycleInfo) = .empty;
    var play_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.realm_between_challenge.items) |row| {
        if (row.LevelPlayId <= 0) continue;
        if (RegionActivityInfo.containsInt(play_ids.items, row.LevelPlayId)) continue;
        try play_ids.append(alloc.arena, row.LevelPlayId);
    }
    for (play_ids.items) |play_id| {
        const gate = challengePlayGate(assets, .realm_between, play_id) orelse continue;
        if (!challengePlayUnlocked(progress, ctx, gate)) continue;
        var receive: std.ArrayList(i32) = .empty;
        for (assets.tables.realm_between_challenge.items) |row| {
            if (row.LevelPlayId != play_id) continue;
            if (!progress.containsChallengeReward(row.Id)) continue;
            try receive.append(alloc.arena, row.Id);
        }
        try plays.append(alloc.arena, .{
            .MotorcyclePlayId = play_id,
            .HistorySoarScore = progress.bestScore(play_id),
            .ReceiveIds = receive,
        });
    }

    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monsters,
        .GetFullReward = progress.final_reward_taken,
        .RealmBetweenLevel = progress.level,
        .UnLockAreas = areas,
        .SoarLevels = plays,
    };
}

pub fn buildRoadBookActivityData(
    alloc: mem.Alloc,
    assets: *const Assets,
    regional_comp: *const PlayerRegionalActivityComponent,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
    activity_id: i32,
) !pb.RoadBookActivityInfo {
    const progress = regional_comp.info.progressConst(.road_book);

    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.road_book_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const status: pb.ConditionTaskState = if (progress.containsTask(row.TaskId))
            .ConditionTaskTaken
        else
            .ConditionTaskFinish;
        try tasks.append(alloc.arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = status,
        });
    }

    var monsters: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_phantom_gain.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!progress.containsPhantom(row.Id)) continue;
        try monsters.append(alloc.arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.road_book_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!areaUnlockedRaw(assets, progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
        try areas.append(alloc.arena, row.Id);
    }

    var plays: std.ArrayList(pb.RoadBookMotorcycleInfo) = .empty;
    var play_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.motorcycle_challenge.items) |row| {
        if (row.LevelPlayId <= 0) continue;
        if (RegionActivityInfo.containsInt(play_ids.items, row.LevelPlayId)) continue;
        try play_ids.append(alloc.arena, row.LevelPlayId);
    }
    for (play_ids.items) |play_id| {
        const gate = challengePlayGate(assets, .road_book, play_id) orelse continue;
        if (!challengePlayUnlocked(progress, ctx, gate)) continue;
        var receive: std.ArrayList(i32) = .empty;
        for (assets.tables.motorcycle_challenge.items) |row| {
            if (row.LevelPlayId != play_id) continue;
            if (!progress.containsChallengeReward(row.Id)) continue;
            try receive.append(alloc.arena, row.Id);
        }
        try plays.append(alloc.arena, .{
            .MotorcyclePlayId = play_id,
            .HistorySoarScore = progress.bestScore(play_id),
            .ReceiveIds = receive,
        });
    }

    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monsters,
        .GetFullReward = progress.final_reward_taken,
        .RoadBookLevel = progress.level,
        .UnLockAreas = areas,
        .SoarLevels = plays,
    };
}

pub fn buildMapTravelActivityData(
    alloc: mem.Alloc,
    assets: *const Assets,
    regional_comp: *const PlayerRegionalActivityComponent,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
    activity_id: i32,
) !pb.MapTravelActivityData {
    const progress = regional_comp.info.progressConst(.map_travel);

    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.travel_task.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const status: pb.ActivityTaskState = if (progress.containsTask(row.TaskId))
            .ActivityTaskTaken
        else
            .ActivityTaskFinish;
        try tasks.append(alloc.arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = status,
        });
    }

    var monsters: std.ArrayList(i32) = .empty;
    for (assets.tables.phantom_gain.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!progress.containsPhantom(row.Id)) continue;
        try monsters.append(alloc.arena, row.Id);
    }

    var areas: std.ArrayList(i32) = .empty;
    for (assets.tables.travel_task_area.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (!areaUnlockedRaw(assets, progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
        try areas.append(alloc.arena, row.Id);
    }

    var plays: std.ArrayList(pb.SoarLevelPlayInfo) = .empty;
    var play_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.soar_challenge.items) |row| {
        if (row.LevelPlayId <= 0) continue;
        if (RegionActivityInfo.containsInt(play_ids.items, row.LevelPlayId)) continue;
        try play_ids.append(alloc.arena, row.LevelPlayId);
    }
    for (play_ids.items) |play_id| {
        const gate = challengePlayGate(assets, .map_travel, play_id) orelse continue;
        if (!challengePlayUnlocked(progress, ctx, gate)) continue;
        var receive: std.ArrayList(i32) = .empty;
        for (assets.tables.soar_challenge.items) |row| {
            if (row.LevelPlayId != play_id) continue;
            if (!progress.containsChallengeReward(row.Id)) continue;
            try receive.append(alloc.arena, row.Id);
        }
        try plays.append(alloc.arena, .{
            .SoarLevelPlatId = play_id,
            .HistorySoarScore = progress.bestScore(play_id),
            .ReceiveIds = receive,
        });
    }

    return .{
        .ActivityTasks = tasks,
        .MonsterGain = monsters,
        .GetFullReward = progress.final_reward_taken,
        .MapTravelLevel = progress.level,
        .UnlockAreas = areas,
        .SoarLevels = plays,
    };
}

pub fn syncUnlockedAreas(
    regional_comp: *PlayerRegionalActivityComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
) void {
    var next = regional_comp.info.clone(alloc.gpa) catch |err| {
        log.err("failed to clone region activity state for area sync: {t}", .{err});
        return;
    };
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }

    var changed = false;
    const kinds = [_]Kind{ .realm_between, .road_book, .map_travel };
    for (kinds) |kind| {
        const config = configForKind(assets, kind) orelse continue;
        const old_progress = regional_comp.info.progressConst(kind);
        const next_progress = next.progressPtr(kind);
        switch (kind) {
            .realm_between => {
                for (assets.tables.realm_between_area.items) |row| {
                    if (row.ActivityId != config.activity_id) continue;
                    if (!areaUnlockedRaw(assets, old_progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
                    const appended = RegionActivityInfo.appendInt(alloc.gpa, &next_progress.unlocked_area_ids, row.Id) catch |err| {
                        log.err("failed to append unlocked area {d}: {t}", .{ row.Id, err });
                        return;
                    };
                    if (appended) changed = true;
                }
            },
            .road_book => {
                for (assets.tables.road_book_area.items) |row| {
                    if (row.ActivityId != config.activity_id) continue;
                    if (!areaUnlockedRaw(assets, old_progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
                    const appended = RegionActivityInfo.appendInt(alloc.gpa, &next_progress.unlocked_area_ids, row.Id) catch |err| {
                        log.err("failed to append unlocked area {d}: {t}", .{ row.Id, err });
                        return;
                    };
                    if (appended) changed = true;
                }
            },
            .map_travel => {
                for (assets.tables.travel_task_area.items) |row| {
                    if (row.ActivityId != config.activity_id) continue;
                    if (!areaUnlockedRaw(assets, old_progress, row.Id, row.UnLockCondition, map_comp, ctx)) continue;
                    const appended = RegionActivityInfo.appendInt(alloc.gpa, &next_progress.unlocked_area_ids, row.Id) catch |err| {
                        log.err("failed to append unlocked area {d}: {t}", .{ row.Id, err });
                        return;
                    };
                    if (appended) changed = true;
                }
            },
        }
    }

    if (!changed) return;
    regional_comp.commit(alloc.gpa, fs, alloc.arena, next) catch |err| {
        log.err("failed to persist region activity unlocked areas: {t}", .{err});
        return;
    };
    committed = true;
}

pub fn handleLevelUp(
    kind: Kind,
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    regional_comp: *PlayerRegionalActivityComponent,
) !void {
    const config = configForKind(assets, kind) orelse {
        txn.respond(.{ .ErrorCode = cfgError(kind) });
        return;
    };
    const progress = regional_comp.info.progressConst(kind);
    const current_level = progress.level;
    if (current_level >= config.max_level) {
        txn.respond(.{ .ErrorCode = maxLevelError(kind) });
        return;
    }
    const threshold = levelThreshold(assets, kind, config.activity_id, current_level) orelse {
        txn.respond(.{ .ErrorCode = levelCfgError(kind) });
        return;
    };
    const item_count = inventory_comp.info.normalItemCount(config.exp_item_id);
    if (item_count < threshold) {
        txn.respond(.{ .ErrorCode = lackExpError(kind) });
        return;
    }
    const level_reward = levelRewardDropId(assets, kind, config.activity_id, current_level);

    var next = regional_comp.info.clone(alloc.gpa) catch |err| {
        log.err("failed to clone region activity state for level up: {t}", .{err});
        txn.respond(.{ .ErrorCode = dataError(kind) });
        return;
    };
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    next_progress.level = current_level + 1;
    regional_comp.commit(alloc.gpa, fs, alloc.arena, next) catch |err| {
        log.err("failed to persist region activity level up: {t}", .{err});
        txn.respond(.{ .ErrorCode = dataError(kind) });
        return;
    };
    committed = true;

    if (level_reward > 0) {
        reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, level_reward) catch |err| {
            log.err("failed to grant region activity level {d} reward {d}: {t}", .{ current_level, level_reward, err });
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn handleTaskClaim(
    kind: Kind,
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    regional_comp: *PlayerRegionalActivityComponent,
) !void {
    const config = configForKind(assets, kind) orelse {
        respondTaskError(txn, cfgError(kind));
        return;
    };
    if (txn.message.TaskIds.items.len == 0) {
        respondTaskError(txn, .RequestParamError);
        return;
    }

    const progress = regional_comp.info.progressConst(kind);
    var claimed: std.ArrayList(i32) = .empty;
    for (txn.message.TaskIds.items) |task_id| {
        if (RegionActivityInfo.containsInt(claimed.items, task_id)) {
            respondTaskError(txn, .RequestParamError);
            return;
        }
        if (taskRewardId(assets, kind, config.activity_id, task_id) == null) {
            respondTaskError(txn, cannotRewardError(kind));
            return;
        }
        if (progress.containsTask(task_id)) {
            respondTaskError(txn, alreadyClaimedError(kind));
            return;
        }
        try claimed.append(alloc.arena, task_id);
    }

    var next = regional_comp.info.clone(alloc.gpa) catch |err| {
        log.err("failed to clone region activity state for task claim: {t}", .{err});
        respondTaskError(txn, dataError(kind));
        return;
    };
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    for (claimed.items) |task_id| {
        _ = RegionActivityInfo.appendInt(alloc.gpa, &next_progress.taken_task_ids, task_id) catch |err| {
            log.err("failed to append taken task {d}: {t}", .{ task_id, err });
            respondTaskError(txn, dataError(kind));
            return;
        };
    }
    regional_comp.commit(alloc.gpa, fs, alloc.arena, next) catch |err| {
        log.err("failed to persist region activity task claim: {t}", .{err});
        respondTaskError(txn, dataError(kind));
        return;
    };
    committed = true;

    for (claimed.items) |task_id| {
        if (taskRewardId(assets, kind, config.activity_id, task_id)) |reward_id| {
            if (reward_id > 0) {
                reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, reward_id) catch |err| {
                    log.err("failed to grant task {d} reward {d}: {t}", .{ task_id, reward_id, err });
                };
            }
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .TaskIds = claimed,
    });
    for (claimed.items) |task_id| {
        pushTaskNotify(kind, txn.conn, alloc, io, task_id) catch |err| {
            log.err("failed to push region activity task notify {d}: {t}", .{ task_id, err });
        };
    }
}

pub fn handleFinalReward(
    kind: Kind,
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    regional_comp: *PlayerRegionalActivityComponent,
) !void {
    const config = configForKind(assets, kind) orelse {
        txn.respond(.{ .ErrorCode = cfgError(kind) });
        return;
    };
    const progress = regional_comp.info.progressConst(kind);
    if (progress.final_reward_taken) {
        txn.respond(.{ .ErrorCode = alreadyClaimedError(kind) });
        return;
    }
    if (!allTasksTaken(assets, kind, config.activity_id, progress)) {
        txn.respond(.{ .ErrorCode = cannotRewardError(kind) });
        return;
    }
    if (config.final_reward_id <= 0) {
        txn.respond(.{ .ErrorCode = cfgError(kind) });
        return;
    }

    var next = regional_comp.info.clone(alloc.gpa) catch |err| {
        log.err("failed to clone region activity state for final reward: {t}", .{err});
        txn.respond(.{ .ErrorCode = dataError(kind) });
        return;
    };
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    next_progress.final_reward_taken = true;
    regional_comp.commit(alloc.gpa, fs, alloc.arena, next) catch |err| {
        log.err("failed to persist region activity final reward: {t}", .{err});
        txn.respond(.{ .ErrorCode = dataError(kind) });
        return;
    };
    committed = true;

    reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, config.final_reward_id) catch |err| {
        log.err("failed to grant region activity final reward {d}: {t}", .{ config.final_reward_id, err });
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn handleChallengeClaim(
    kind: Kind,
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    regional_comp: *PlayerRegionalActivityComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
) !void {
    if (configForKind(assets, kind) == null) {
        respondChallengeError(txn, cfgError(kind));
        return;
    }
    if (txn.message.RewardIds.items.len == 0) {
        respondChallengeError(txn, .RequestParamError);
        return;
    }

    const progress = regional_comp.info.progressConst(kind);
    var claimed: std.ArrayList(i32) = .empty;
    for (txn.message.RewardIds.items) |reward_row_id| {
        if (RegionActivityInfo.containsInt(claimed.items, reward_row_id)) {
            respondChallengeError(txn, duplicateChallengeError(kind));
            return;
        }
        const row = challengeRowById(assets, kind, reward_row_id) orelse {
            respondChallengeError(txn, cannotRewardError(kind));
            return;
        };
        if (progress.containsChallengeReward(reward_row_id)) {
            respondChallengeError(txn, duplicateChallengeError(kind));
            return;
        }
        if (progress.level < row.unlock_travel_level) {
            respondChallengeError(txn, lockedError(kind));
            return;
        }
        if (row.unlock_quest_id != 0 and !questFinished(quest_comp, side_quest_comp, row.unlock_quest_id)) {
            respondChallengeError(txn, lockedError(kind));
            return;
        }
        if (progress.bestScore(row.level_play_id) < row.need_score) {
            respondChallengeError(txn, scoreError(kind));
            return;
        }
        try claimed.append(alloc.arena, reward_row_id);
    }

    var next = regional_comp.info.clone(alloc.gpa) catch |err| {
        log.err("failed to clone region activity state for challenge claim: {t}", .{err});
        respondChallengeError(txn, dataError(kind));
        return;
    };
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    for (claimed.items) |reward_row_id| {
        _ = RegionActivityInfo.appendInt(alloc.gpa, &next_progress.taken_challenge_reward_ids, reward_row_id) catch |err| {
            log.err("failed to append challenge reward {d}: {t}", .{ reward_row_id, err });
            respondChallengeError(txn, dataError(kind));
            return;
        };
    }
    regional_comp.commit(alloc.gpa, fs, alloc.arena, next) catch |err| {
        log.err("failed to persist region activity challenge claim: {t}", .{err});
        respondChallengeError(txn, dataError(kind));
        return;
    };
    committed = true;

    var affected_plays: std.ArrayList(i32) = .empty;
    for (claimed.items) |reward_row_id| {
        const row = challengeRowById(assets, kind, reward_row_id) orelse continue;
        if (!RegionActivityInfo.containsInt(affected_plays.items, row.level_play_id)) {
            affected_plays.append(alloc.arena, row.level_play_id) catch |err| {
                log.err("failed to append affected challenge play {d}: {t}", .{ row.level_play_id, err });
            };
        }
        if (row.reward_id > 0) {
            reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, row.reward_id) catch |err| {
                log.err("failed to grant challenge reward {d} drop {d}: {t}", .{ reward_row_id, row.reward_id, err });
            };
        }
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .RewardIds = claimed,
    });
    const committed_progress = regional_comp.info.progressConst(kind);
    for (affected_plays.items) |play_id| {
        pushChallengeNotify(kind, txn.conn, alloc, io, assets, play_id, committed_progress) catch |err| {
            log.err("failed to push region activity challenge notify {d}: {t}", .{ play_id, err });
        };
    }
}

pub fn recordChallengeScore(
    regional_comp: *PlayerRegionalActivityComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    kind: Kind,
    play_id: i32,
    score: i32,
    conn: ?*Connection,
    io: std.Io,
) !bool {
    if (!challengePlayExists(assets, kind, play_id)) return false;
    const progress = regional_comp.info.progressConst(kind);
    if (progress.bestScore(play_id) >= score) return false;

    var next = try regional_comp.info.clone(alloc.gpa);
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    _ = try RegionActivityInfo.recordScore(alloc.gpa, &next_progress.challenge_scores, play_id, score);
    try regional_comp.commit(alloc.gpa, fs, alloc.arena, next);
    committed = true;

    if (conn) |c| {
        pushChallengeNotify(kind, c, alloc, io, assets, play_id, regional_comp.info.progressConst(kind)) catch |err| {
            log.warn("failed to push challenge score notify {d}: {t}", .{ play_id, err });
        };
    }
    return true;
}

pub fn unlockArea(
    regional_comp: *PlayerRegionalActivityComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    kind: Kind,
    activity_id: i32,
    area_id: i32,
    conn: ?*Connection,
    io: std.Io,
) !bool {
    if (!areaRowExists(assets, kind, activity_id, area_id)) return false;
    if (regional_comp.info.progressConst(kind).containsArea(area_id)) return false;

    var next = try regional_comp.info.clone(alloc.gpa);
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    _ = try RegionActivityInfo.appendInt(alloc.gpa, &next_progress.unlocked_area_ids, area_id);
    try regional_comp.commit(alloc.gpa, fs, alloc.arena, next);
    committed = true;

    if (conn) |c| {
        pushAreaNotify(kind, c, alloc, io, area_id) catch |err| {
            log.warn("failed to push unlocked area notify {d}: {t}", .{ area_id, err });
        };
    }
    return true;
}

pub fn unlockPhantomById(
    regional_comp: *PlayerRegionalActivityComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    kind: Kind,
    activity_id: i32,
    phantom_id: i32,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) !bool {
    const unlock_reward = phantomUnlockReward(assets, kind, activity_id, phantom_id) orelse return false;
    if (regional_comp.info.progressConst(kind).containsPhantom(phantom_id)) return false;

    var next = try regional_comp.info.clone(alloc.gpa);
    var committed = false;
    defer {
        if (!committed) next.deinitOwned(alloc.gpa);
    }
    const next_progress = next.progressPtr(kind);
    _ = try RegionActivityInfo.appendInt(alloc.gpa, &next_progress.unlocked_phantom_ids, phantom_id);
    try regional_comp.commit(alloc.gpa, fs, alloc.arena, next);
    committed = true;

    if (unlock_reward > 0) {
        reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, unlock_reward) catch |err| {
            log.err("failed to grant phantom {d} unlock reward {d}: {t}", .{ phantom_id, unlock_reward, err });
        };
    }
    pushPhantomNotify(kind, conn, alloc, io, phantom_id) catch |err| {
        log.warn("failed to push phantom unlock notify {d}: {t}", .{ phantom_id, err });
    };
    return true;
}

pub fn unlockPhantomsForMonsterInfo(
    regional_comp: *PlayerRegionalActivityComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    assets: *const Assets,
    io: std.Io,
    capture_id: i32,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) !usize {
    var unlocked_count: usize = 0;
    const kinds = [_]Kind{ .realm_between, .road_book, .map_travel };
    for (kinds) |kind| {
        const config = configForKind(assets, kind) orelse continue;
        switch (kind) {
            .realm_between => {
                for (assets.tables.realm_between_phantom_gain.items) |row| {
                    // The table's own Id is the monster capture id (the
                    // VisionCaptureComponent id on the monster template).
                    if (row.Id != capture_id or row.ActivityId != config.activity_id) continue;
                    if (try unlockPhantomById(
                        regional_comp,
                        fs,
                        alloc,
                        assets,
                        io,
                        kind,
                        config.activity_id,
                        row.Id,
                        basic_comp,
                        inventory_comp,
                        conn,
                    )) unlocked_count += 1;
                }
            },
            .road_book => {
                for (assets.tables.road_book_phantom_gain.items) |row| {
                    if (row.Id != capture_id or row.ActivityId != config.activity_id) continue;
                    if (try unlockPhantomById(
                        regional_comp,
                        fs,
                        alloc,
                        assets,
                        io,
                        kind,
                        config.activity_id,
                        row.Id,
                        basic_comp,
                        inventory_comp,
                        conn,
                    )) unlocked_count += 1;
                }
            },
            .map_travel => {
                for (assets.tables.phantom_gain.items) |row| {
                    if (row.Id != capture_id or row.ActivityId != config.activity_id) continue;
                    if (try unlockPhantomById(
                        regional_comp,
                        fs,
                        alloc,
                        assets,
                        io,
                        kind,
                        config.activity_id,
                        row.Id,
                        basic_comp,
                        inventory_comp,
                        conn,
                    )) unlocked_count += 1;
                }
            },
        }
    }
    return unlocked_count;
}

/// Capture-path entry: loads the region activity state from disk, unlocks
/// any PhantomGain rows whose Id equals the captured monster's vision-capture
/// id, then persists. Used by the echo-capture handler, which has no player
/// component storage at hand.
pub fn unlockPhantomsForCaptureId(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    fs: *FileSystem,
    assets: *const Assets,
    io: std.Io,
    player_id: i32,
    capture_id: i32,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
) usize {
    if (capture_id <= 0) return 0;

    const loaded = file_util.loadZon(
        RegionActivityInfo,
        gpa,
        arena,
        fs,
        "player/{}/{s}",
        .{ player_id, RegionActivityInfo.data_path },
    ) catch |err| {
        log.warn("failed to load region activity state for capture {d}: {t}", .{ capture_id, err });
        return 0;
    };

    var comp: PlayerRegionalActivityComponent = .{
        .player_id = player_id,
        .info = loaded orelse .{},
    };
    defer comp.info.deinit(gpa);

    const alloc_for_ops: mem.Alloc = .{ .gpa = gpa, .arena = arena };
    return unlockPhantomsForMonsterInfo(
        &comp,
        fs,
        alloc_for_ops,
        assets,
        io,
        capture_id,
        basic_comp,
        inventory_comp,
        conn,
    ) catch |err| {
        log.err("failed to unlock phantom for capture {d}: {t}", .{ capture_id, err });
        return 0;
    };
}

fn levelThreshold(assets: *const Assets, kind: Kind, activity_id: i32, current_level: i32) ?i32 {
    switch (kind) {
        .realm_between => {
            var accumulate: i32 = 0;
            for (assets.tables.realm_between_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) return accumulate +| row.NeedExp;
                accumulate = accumulate +| row.NeedExp;
            }
        },
        .road_book => {
            var accumulate: i32 = 0;
            for (assets.tables.road_book_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) return accumulate +| row.NeedExp;
                accumulate = accumulate +| row.NeedExp;
            }
        },
        .map_travel => {
            var accumulate: i32 = 0;
            for (assets.tables.map_level_exp.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.Level == current_level) return accumulate +| row.NeedExp;
                accumulate = accumulate +| row.NeedExp;
            }
        },
    }
    return null;
}

fn levelRewardDropId(assets: *const Assets, kind: Kind, activity_id: i32, level: i32) i32 {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == level) return row.RewardDropId;
            }
        },
        .road_book => {
            for (assets.tables.road_book_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == level) return row.RewardDropId;
            }
        },
        .map_travel => {
            for (assets.tables.map_level_exp.items) |row| {
                if (row.ActivityId == activity_id and row.Level == level) return row.RewardDropId;
            }
        },
    }
    return 0;
}

fn taskRewardId(assets: *const Assets, kind: Kind, activity_id: i32, task_id: i32) ?i32 {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_task.items) |row| {
                if (row.TaskId == task_id and row.ActivityId == activity_id) return row.TaskReward;
            }
        },
        .road_book => {
            for (assets.tables.road_book_task.items) |row| {
                if (row.TaskId == task_id and row.ActivityId == activity_id) return row.TaskReward;
            }
        },
        .map_travel => {
            for (assets.tables.travel_task.items) |row| {
                if (row.TaskId == task_id and row.ActivityId == activity_id) return row.TaskReward;
            }
        },
    }
    return null;
}

fn allTasksTaken(
    assets: *const Assets,
    kind: Kind,
    activity_id: i32,
    progress: *const RegionActivityInfo.Progress,
) bool {
    var count: usize = 0;
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                count += 1;
                if (!progress.containsTask(row.TaskId)) return false;
            }
        },
        .road_book => {
            for (assets.tables.road_book_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                count += 1;
                if (!progress.containsTask(row.TaskId)) return false;
            }
        },
        .map_travel => {
            for (assets.tables.travel_task.items) |row| {
                if (row.ActivityId != activity_id) continue;
                count += 1;
                if (!progress.containsTask(row.TaskId)) return false;
            }
        },
    }
    return count > 0;
}

fn challengeRowById(assets: *const Assets, kind: Kind, id: i32) ?ChallengeRow {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.Id == id) {
                    return .{
                        .id = row.Id,
                        .level_play_id = row.LevelPlayId,
                        .need_score = row.NeedScore,
                        .reward_id = row.Reward,
                        .unlock_travel_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
        .road_book => {
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.Id == id) {
                    return .{
                        .id = row.Id,
                        .level_play_id = row.LevelPlayId,
                        .need_score = row.NeedScore,
                        .reward_id = row.Reward,
                        .unlock_travel_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
        .map_travel => {
            for (assets.tables.soar_challenge.items) |row| {
                if (row.Id == id) {
                    return .{
                        .id = row.Id,
                        .level_play_id = row.LevelPlayId,
                        .need_score = row.NeedScore,
                        .reward_id = row.Reward,
                        .unlock_travel_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
    }
    return null;
}

fn challengePlayExists(assets: *const Assets, kind: Kind, play_id: i32) bool {    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.LevelPlayId == play_id) return true;
            }
        },
        .road_book => {
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.LevelPlayId == play_id) return true;
            }
        },
        .map_travel => {
            for (assets.tables.soar_challenge.items) |row| {
                if (row.LevelPlayId == play_id) return true;
            }
        },
    }
    return false;
}

fn challengePlayGate(assets: *const Assets, kind: Kind, play_id: i32) ?PlayGate {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.LevelPlayId == play_id) {
                    return .{
                        .unlock_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
        .road_book => {
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.LevelPlayId == play_id) {
                    return .{
                        .unlock_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
        .map_travel => {
            for (assets.tables.soar_challenge.items) |row| {
                if (row.LevelPlayId == play_id) {
                    return .{
                        .unlock_level = row.UnlockTravelLevel,
                        .unlock_quest_id = row.UnlockQuestId,
                    };
                }
            }
        },
    }
    return null;
}

fn challengePlayUnlocked(
    progress: *const RegionActivityInfo.Progress,
    ctx: condition_eval.Ctx,
    gate: PlayGate,
) bool {
    if (progress.level < gate.unlock_level) return false;
    if (gate.unlock_quest_id != 0) {
        var done = false;
        if (ctx.quest_comp) |quest_comp| done = quest_comp.info.hasFinished(gate.unlock_quest_id);
        if (!done) {
            if (ctx.side_quest_comp) |side_comp| done = side_comp.quest.info.hasFinished(gate.unlock_quest_id);
        }
        if (!done) return false;
    }
    return true;
}

fn areaRowExists(assets: *const Assets, kind: Kind, activity_id: i32, area_id: i32) bool {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_area.items) |row| {
                if (row.Id == area_id and row.ActivityId == activity_id) return true;
            }
        },
        .road_book => {
            for (assets.tables.road_book_area.items) |row| {
                if (row.Id == area_id and row.ActivityId == activity_id) return true;
            }
        },
        .map_travel => {
            for (assets.tables.travel_task_area.items) |row| {
                if (row.Id == area_id and row.ActivityId == activity_id) return true;
            }
        },
    }
    return false;
}

fn phantomUnlockReward(assets: *const Assets, kind: Kind, activity_id: i32, phantom_id: i32) ?i32 {
    switch (kind) {
        .realm_between => {
            for (assets.tables.realm_between_phantom_gain.items) |row| {
                if (row.Id == phantom_id and row.ActivityId == activity_id) return row.UnLockReward;
            }
        },
        .road_book => {
            for (assets.tables.road_book_phantom_gain.items) |row| {
                if (row.Id == phantom_id and row.ActivityId == activity_id) return row.UnLockReward;
            }
        },
        .map_travel => {
            for (assets.tables.phantom_gain.items) |row| {
                if (row.Id == phantom_id and row.ActivityId == activity_id) return row.UnLockReward;
            }
        },
    }
    return null;
}

fn questFinished(
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    quest_id: i32,
) bool {
    if (quest_comp.info.hasFinished(quest_id)) return true;
    return side_quest_comp.quest.info.hasFinished(quest_id);
}

fn areaUnlockedRaw(
    assets: *const Assets,
    progress: *const RegionActivityInfo.Progress,
    area_id: i32,
    unlock_condition: i32,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
) bool {
    if (unlock_condition == 0) return true;
    if (progress.containsArea(area_id)) return true;
    return conditionGroupSatisfied(assets, unlock_condition, map_comp, ctx);
}

fn conditionGroupSatisfied(
    assets: *const Assets,
    group_id: i32,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
) bool {
    if (group_id == 0) return true;
    if (assets.tables.condition_group.items.len == 0 or assets.tables.condition.items.len == 0) return false;
    const group = assets.tables.condition_group.getDataById(group_id) orelse return false;
    if (group.GroupId.len == 0) return true;

    var satisfied: usize = 0;
    for (group.GroupId) |condition_id| {
        if (conditionSatisfied(assets, condition_id, map_comp, ctx)) satisfied += 1;
    }
    return switch (group.Relation) {
        0 => satisfied == group.GroupId.len,
        1 => satisfied > 0,
        else => false,
    };
}

fn conditionSatisfied(
    assets: *const Assets,
    condition_id: i32,
    map_comp: ?*const PlayerMapComponent,
    ctx: condition_eval.Ctx,
) bool {
    const condition = assets.tables.condition.getDataById(condition_id) orelse return false;
    if (std.mem.eql(u8, condition.Type, "CheckTeleportStatus")) {
        const teleport_id = paramInt(condition.LimitParams, "TeleportId") orelse return false;
        const state = paramInt(condition.LimitParams, "State") orelse 1;
        if (state != 1) return false;
        const mc = map_comp orelse return false;
        const teleporter = assets.tables.teleporter.getDataById(teleport_id) orelse return false;
        const fog = assets.tables.map_fog.getDataById(teleporter.FogId) orelse return false;
        if (fog.AreaId <= 0) return false;
        return mc.info.isAreaVisited(fog.AreaId) or mc.info.areaPercent(fog.AreaId) > 0;
    }
    return condition_eval.evaluateCondition(ctx, condition_id, 0);
}

fn paramInt(params: std.json.Value, key: []const u8) ?i32 {
    if (params != .object) return null;
    const value = params.object.get(key) orelse return null;
    return switch (value) {
        .string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        .integer => |number| std.math.cast(i32, number),
        .float => |number| @intFromFloat(number),
        .number_string => |text| std.fmt.parseInt(i32, text, 10) catch null,
        else => null,
    };
}

fn pushTaskNotify(
    kind: Kind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    task_id: i32,
) !void {
    switch (kind) {
        .realm_between => try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
            .Task = pb.ConditionTask{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ConditionTaskTaken,
            },
        }),
        .road_book => try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
            .Task = pb.ConditionTask{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ConditionTaskTaken,
            },
        }),
        .map_travel => try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
            .Task = pb.ActivityTask{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ActivityTaskTaken,
            },
        }),
    }
}

fn pushAreaNotify(
    kind: Kind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    area_id: i32,
) !void {
    switch (kind) {
        .realm_between => try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
            .UnlockedAreaId = area_id,
        }),
        .road_book => try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
            .UnlockedAreaId = area_id,
        }),
        .map_travel => try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
            .UnlockedAreaId = area_id,
        }),
    }
}

fn pushPhantomNotify(
    kind: Kind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    phantom_id: i32,
) !void {
    switch (kind) {
        .realm_between => try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
            .UnlockPhantomId = phantom_id,
        }),
        .road_book => try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
            .UnlockPhantomId = phantom_id,
        }),
        .map_travel => try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
            .UnlockPhantomId = phantom_id,
        }),
    }
}

fn pushChallengeNotify(
    kind: Kind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    play_id: i32,
    progress: *const RegionActivityInfo.Progress,
) !void {
    switch (kind) {
        .realm_between => {
            var receive: std.ArrayList(i32) = .empty;
            for (assets.tables.realm_between_challenge.items) |row| {
                if (row.LevelPlayId != play_id) continue;
                if (!progress.containsChallengeReward(row.Id)) continue;
                try receive.append(alloc.arena, row.Id);
            }
            try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
                .MotorcycleInfo = pb.RealmBetweenMotorcycleInfo{
                    .MotorcyclePlayId = play_id,
                    .HistorySoarScore = progress.bestScore(play_id),
                    .ReceiveIds = receive,
                },
            });
        },
        .road_book => {
            var receive: std.ArrayList(i32) = .empty;
            for (assets.tables.motorcycle_challenge.items) |row| {
                if (row.LevelPlayId != play_id) continue;
                if (!progress.containsChallengeReward(row.Id)) continue;
                try receive.append(alloc.arena, row.Id);
            }
            try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
                .MotorcycleInfo = pb.RoadBookMotorcycleInfo{
                    .MotorcyclePlayId = play_id,
                    .HistorySoarScore = progress.bestScore(play_id),
                    .ReceiveIds = receive,
                },
            });
        },
        .map_travel => {
            var receive: std.ArrayList(i32) = .empty;
            for (assets.tables.soar_challenge.items) |row| {
                if (row.LevelPlayId != play_id) continue;
                if (!progress.containsChallengeReward(row.Id)) continue;
                try receive.append(alloc.arena, row.Id);
            }
            try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
                .SoarLevel = pb.SoarLevelPlayInfo{
                    .SoarLevelPlatId = play_id,
                    .HistorySoarScore = progress.bestScore(play_id),
                    .ReceiveIds = receive,
                },
            });
        },
    }
}

fn respondTaskError(txn: anytype, code: pb.ErrorCode) void {
    const no_ids: std.ArrayList(i32) = .empty;
    txn.respond(.{
        .ErrorCode = code,
        .TaskIds = no_ids,
    });
}

fn respondChallengeError(txn: anytype, code: pb.ErrorCode) void {
    const no_ids: std.ArrayList(i32) = .empty;
    txn.respond(.{
        .ErrorCode = code,
        .RewardIds = no_ids,
    });
}

fn cfgError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RequestParamError,
        .road_book => .RoadBookCfgErr,
        .map_travel => .MapTravelConfigErr,
    };
}

fn dataError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RequestParamError,
        .road_book => .RoadBookNotData,
        .map_travel => .MapTravelDataErr,
    };
}

fn levelCfgError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RequestParamError,
        .road_book => .RoadBookCfgErr,
        .map_travel => .MapTravelLevelCfgErr,
    };
}

fn maxLevelError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RealmBetweenOverMaxLevel,
        .road_book => .RoadBookOverMaxLevel,
        .map_travel => .MapTravelMaxLevel,
    };
}

fn lackExpError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityNoRewardCanGet,
        .road_book => .RoadBookNoRewardGet,
        .map_travel => .MapTravelLackExp,
    };
}

fn cannotRewardError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityNoRewardCanGet,
        .road_book => .RoadBookTaskCannotReward,
        .map_travel => .MapTravelCannotReward,
    };
}

fn alreadyClaimedError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskRewardRepeat,
        .road_book => .RoadBookRewardHad,
        .map_travel => .MapTravelRewardGet,
    };
}

fn duplicateChallengeError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskRewardRepeat,
        .road_book => .RoadBookDuplicateReward,
        .map_travel => .MapTravelRewardGet,
    };
}

fn lockedError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskLock,
        .road_book => .RoadBookTaskLock,
        .map_travel => .ActivityTaskLock,
    };
}

fn scoreError(kind: Kind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityNoRewardCanGet,
        .road_book => .RoadBookChallengeScoreErr,
        .map_travel => .MapTravelCannotReward,
    };
}
