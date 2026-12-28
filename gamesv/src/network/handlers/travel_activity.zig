const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const travel = @import("../../logic/helpers/travel_activity.zig");
const reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.travel_activity);

const LevelUpOutcome = struct {
    code: pb.ErrorCode = .Success,
    reward_id: i32 = 0,
};

const TaskBatchOutcome = struct {
    code: pb.ErrorCode = .Success,
    response_ids: std.ArrayList(i32) = .empty,
    newly_claimed: []const i32 = &.{},
};

const FinalOutcome = struct {
    code: pb.ErrorCode = .Success,
    reward_id: i32 = 0,
    should_grant: bool = false,
};

const ChallengeBatchOutcome = struct {
    code: pb.ErrorCode = .Success,
    response_ids: std.ArrayList(i32) = .empty,
    newly_reward_ids: []const i32 = &.{},
    claims: []const travel.ChallengeClaim = &.{},
};

fn invalidTaskError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RequestParamError,
        .road_book => .RoadBookCfgErr,
        .map_travel => .MapTravelConfigErr,
    };
}

/// No dedicated "area locked" code exists in this protocol; the per-kind
/// config error is what the client renders as "condition not met".
fn lockedAreaError(kind: travel.TravelKind) pb.ErrorCode {
    return invalidTaskError(kind);
}

fn configError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityDataNotFind,
        .road_book => .RoadBookCfgErr,
        .map_travel => .MapTravelConfigErr,
    };
}

fn levelConfigError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityDataNotFind,
        .road_book => .RoadBookCfgErr,
        .map_travel => .MapTravelLevelUpCfgErr,
    };
}

fn maxLevelError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RealmBetweenOverMaxLevel,
        .road_book => .RoadBookOverMaxLevel,
        .map_travel => .MapTravelMaxLevel,
    };
}

fn lackExpError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskLock,
        .road_book => .RoadBookTaskLock,
        .map_travel => .MapTravelLackExp,
    };
}

fn finalLockedError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskLock,
        .road_book => .RoadBookTaskCannotReward,
        .map_travel => .MapTravelCannotReward,
    };
}

fn challengeLockedError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .ActivityTaskLock,
        .road_book => .RoadBookTaskLock,
        .map_travel => .MapTravelAreaLock,
    };
}

fn challengeScoreError(kind: travel.TravelKind) pb.ErrorCode {
    return switch (kind) {
        .realm_between => .RequestParamError,
        .road_book => .RoadBookChallengeScoreErr,
        .map_travel => .MapTravelCannotReward,
    };
}

fn activityIdForKind(kind: travel.TravelKind) i32 {
    return switch (kind) {
        .realm_between => travel.realm_between_activity_id,
        .road_book => travel.road_book_activity_id,
        .map_travel => travel.map_travel_activity_id,
    };
}

fn performLevelUp(
    kind: travel.TravelKind,
    activity_id: i32,
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *const PlayerInventoryComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !LevelUpOutcome {
    const config = travel.getConfig(kind, assets, activity_id) orelse return .{ .code = configError(kind) };
    const state = ActivityExtraInfo.themeTravelState(activity_extra.info, activity_id);

    if (state.level >= config.max_level) return .{ .code = maxLevelError(kind) };

    const required_exp = travel.requiredExpForLevelUp(kind, assets, activity_id, state.level) orelse
        return .{ .code = levelConfigError(kind) };
    const item_count: i32 = if (config.exp_item_id > 0)
        inventory_comp.info.normalItemCount(config.exp_item_id)
    else
        0;
    if (item_count < required_exp) return .{ .code = lackExpError(kind) };

    const reward_id = travel.levelUpRewardId(kind, assets, activity_id, state.level) orelse 0;
    const next = try travel.buildNextInfo(
        alloc.arena,
        activity_extra.info,
        activity_id,
        state.level + 1,
        null,
        &.{},
        &.{},
    );
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save travel level up for {d}: {t}", .{ activity_extra.player_id, err });
        return .{ .code = .InternalError };
    };
    return .{ .code = .Success, .reward_id = reward_id };
}

fn prepareTaskClaim(
    kind: travel.TravelKind,
    activity_id: i32,
    requested: []const i32,
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !TaskBatchOutcome {
    if (requested.len == 0 or requested.len > 512) {
        return .{ .code = invalidTaskError(kind) };
    }

    const state = ActivityExtraInfo.themeTravelState(activity_extra.info, activity_id);
    var new_ids: std.ArrayList(i32) = .empty;
    var response_ids: std.ArrayList(i32) = .empty;

    for (requested) |task_id| {
        if (travel.findTaskReward(kind, assets, activity_id, task_id) == null) {
            return .{ .code = invalidTaskError(kind) };
        }
        // Areas unlock in ascending AreaId order, so a task from a later area
        // must stay locked until every earlier-area task is claimed.
        const gate = travel.taskAreaGate(kind, assets, activity_id, task_id, state);
        if (gate.locked_area != 0) {
            return .{ .code = lockedAreaError(kind) };
        }
        try response_ids.append(alloc.arena, task_id);
        if (!ActivityExtraInfo.containsId(state.claimed_tasks, task_id) and
            !ActivityExtraInfo.containsId(new_ids.items, task_id))
        {
            try new_ids.append(alloc.arena, task_id);
        }
    }

    if (new_ids.items.len != 0) {
        const next = try travel.buildNextInfo(
            alloc.arena,
            activity_extra.info,
            activity_id,
            null,
            null,
            new_ids.items,
            &.{},
        );
        activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
            log.err("failed to save travel task claim for {d}: {t}", .{ activity_extra.player_id, err });
            return .{ .code = .InternalError };
        };
    }

    return .{
        .code = .Success,
        .response_ids = response_ids,
        .newly_claimed = new_ids.items,
    };
}

fn grantTaskRewards(
    kind: travel.TravelKind,
    activity_id: i32,
    claimed_ids: []const i32,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
) void {
    for (claimed_ids) |task_id| {
        const reward_id = travel.findTaskReward(kind, assets, activity_id, task_id) orelse continue;
        reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id) catch |err| {
            log.err("failed to grant travel task {d} reward {d}: {t}", .{ task_id, reward_id, err });
        };
    }
}

fn pushTaskClaimNotify(
    kind: travel.TravelKind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    task_id: i32,
) !void {
    switch (kind) {
        .realm_between => try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
            .Task = .{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ConditionTaskTaken,
            },
        }),
        .road_book => try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
            .Task = .{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ConditionTaskTaken,
            },
        }),
        .map_travel => try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
            .Task = .{
                .Id = task_id,
                .Current = 1,
                .Target = 1,
                .Status = .ActivityTaskTaken,
            },
        }),
    }
}

fn performFinalClaim(
    kind: travel.TravelKind,
    activity_id: i32,
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !FinalOutcome {
    const config = travel.getConfig(kind, assets, activity_id) orelse return .{ .code = configError(kind) };
    const state = ActivityExtraInfo.themeTravelState(activity_extra.info, activity_id);
    if (state.full_reward_received) return .{ .code = .Success };

    if (!travel.allTasksClaimedKind(kind, assets, activity_id, state)) {
        return .{ .code = finalLockedError(kind) };
    }

    const next = try travel.buildNextInfo(
        alloc.arena,
        activity_extra.info,
        activity_id,
        null,
        true,
        &.{},
        &.{},
    );
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save travel final reward for {d}: {t}", .{ activity_extra.player_id, err });
        return .{ .code = .InternalError };
    };
    return .{
        .code = .Success,
        .reward_id = config.final_reward_id,
        .should_grant = true,
    };
}

fn prepareChallengeClaim(
    kind: travel.TravelKind,
    requested: []const i32,
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !ChallengeBatchOutcome {
    if (requested.len == 0 or requested.len > 512) {
        return .{ .code = invalidTaskError(kind) };
    }

    const activity_id = activityIdForKind(kind);
    const state = ActivityExtraInfo.themeTravelState(activity_extra.info, activity_id);
    var new_ids: std.ArrayList(i32) = .empty;
    var response_ids: std.ArrayList(i32) = .empty;

    for (requested) |reward_id| {
        const challenge = travel.findChallenge(kind, assets, reward_id) orelse {
            return .{ .code = configError(kind) };
        };
        if (state.level < challenge.unlock_level) {
            return .{ .code = challengeLockedError(kind) };
        }
        if (travel.maxScoreForPlay(kind, assets, challenge.play_id) < challenge.need_score) {
            return .{ .code = challengeScoreError(kind) };
        }
        try response_ids.append(alloc.arena, reward_id);
        if (!travel.isChallengeClaimed(state, challenge.play_id, reward_id) and
            !ActivityExtraInfo.containsId(new_ids.items, reward_id))
        {
            try new_ids.append(alloc.arena, reward_id);
        }
    }

    if (new_ids.items.len == 0) {
        return .{ .code = .Success, .response_ids = response_ids };
    }

    var claims: std.ArrayList(travel.ChallengeClaim) = .empty;
    var seen_plays: std.ArrayList(i32) = .empty;
    for (new_ids.items) |reward_id| {
        const challenge = travel.findChallenge(kind, assets, reward_id) orelse continue;
        if (ActivityExtraInfo.containsId(seen_plays.items, challenge.play_id)) continue;
        try seen_plays.append(alloc.arena, challenge.play_id);

        var ids_for_play: std.ArrayList(i32) = .empty;
        for (new_ids.items) |other_id| {
            const other = travel.findChallenge(kind, assets, other_id) orelse continue;
            if (other.play_id == challenge.play_id) {
                try ids_for_play.append(alloc.arena, other_id);
            }
        }
        try claims.append(alloc.arena, .{
            .play_id = challenge.play_id,
            .score = travel.maxScoreForPlay(kind, assets, challenge.play_id),
            .receive_ids = try alloc.arena.dupe(i32, ids_for_play.items),
        });
    }

    const next = try travel.buildNextInfo(
        alloc.arena,
        activity_extra.info,
        activity_id,
        null,
        null,
        &.{},
        claims.items,
    );
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save travel challenge claim for {d}: {t}", .{ activity_extra.player_id, err });
        return .{ .code = .InternalError };
    };

    return .{
        .code = .Success,
        .response_ids = response_ids,
        .newly_reward_ids = new_ids.items,
        .claims = claims.items,
    };
}

fn grantChallengeRewards(
    kind: travel.TravelKind,
    reward_ids: []const i32,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
) void {
    for (reward_ids) |reward_id| {
        const challenge = travel.findChallenge(kind, assets, reward_id) orelse continue;
        reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, challenge.reward) catch |err| {
            log.err("failed to grant travel challenge {d} reward {d}: {t}", .{ reward_id, challenge.reward, err });
        };
    }
}

fn pushChallengeNotify(
    kind: travel.TravelKind,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    play_id: i32,
    history_score: i32,
    receive_ids: []const i32,
) !void {
    var ids: std.ArrayList(i32) = .empty;
    try ids.appendSlice(alloc.arena, receive_ids);
    switch (kind) {
        .realm_between => try conn.push(alloc.gpa, io, pb.RealmBetweenUpdateNotify{
            .MotorcycleInfo = .{
                .MotorcyclePlayId = play_id,
                .HistorySoarScore = history_score,
                .ReceiveIds = ids,
            },
        }),
        .road_book => try conn.push(alloc.gpa, io, pb.RoadBookUpdateNotify{
            .MotorcycleInfo = .{
                .MotorcyclePlayId = play_id,
                .HistorySoarScore = history_score,
                .ReceiveIds = ids,
            },
        }),
        .map_travel => try conn.push(alloc.gpa, io, pb.MapTravelUpdateNotify{
            .SoarLevel = .{
                .SoarLevelPlatId = play_id,
                .HistorySoarScore = history_score,
                .ReceiveIds = ids,
            },
        }),
    }
}

fn pushChallengeNotifiesForClaims(
    kind: travel.TravelKind,
    activity_extra: *const PlayerActivityExtraComponent,
    claims: []const travel.ChallengeClaim,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) void {
    const activity_id = activityIdForKind(kind);
    const state = ActivityExtraInfo.themeTravelState(activity_extra.info, activity_id);
    for (claims) |claim| {
        const progress = travel.challengeProgressFor(state, claim.play_id) orelse continue;
        const history_score = @max(progress.history_score, claim.score);
        pushChallengeNotify(
            kind,
            conn,
            alloc,
            io,
            claim.play_id,
            history_score,
            progress.receive_ids,
        ) catch |err| {
            log.err("failed to push travel challenge notify for {d}: {t}", .{ claim.play_id, err });
        };
    }
}

fn pushTaskNotifies(
    kind: travel.TravelKind,
    new_ids: []const i32,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) void {
    for (new_ids) |task_id| {
        pushTaskClaimNotify(kind, conn, alloc, io, task_id) catch |err| {
            log.err("failed to push travel task notify for {d}: {t}", .{ task_id, err });
        };
    }
}

fn grantLevelUpReward(
    reward_id: i32,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    alloc: mem.Alloc,
    io: std.Io,
) void {
    if (reward_id <= 0) return;
    reward.grantReward(fs, conn, io, alloc, assets, inventory_comp, basic_comp, reward_id) catch |err| {
        log.err("failed to grant travel level reward {d}: {t}", .{ reward_id, err });
    };
}

// ---------------- RealmBetween handlers ----------------

pub fn onRealmBetweenLevelUpRequest(
    txn: *Transaction(pb.RealmBetweenLevelUpRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performLevelUp(
        .realm_between,
        travel.realm_between_activity_id,
        activity_extra,
        assets,
        inventory_comp,
        fs,
        alloc,
    );
    if (outcome.code == .Success) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onRealmBetweenMultiTaskRewardRequest(
    txn: *Transaction(pb.RealmBetweenMultiTaskRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareTaskClaim(
        .realm_between,
        travel.realm_between_activity_id,
        txn.message.TaskIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .TaskIds = .empty });
        return;
    }
    grantTaskRewards(
        .realm_between,
        travel.realm_between_activity_id,
        outcome.newly_claimed,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushTaskNotifies(.realm_between, outcome.newly_claimed, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .TaskIds = outcome.response_ids });
}

pub fn onRealmBetweenTakeTaskFinalRewardRequest(
    txn: *Transaction(pb.RealmBetweenTakeTaskFinalRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performFinalClaim(
        .realm_between,
        travel.realm_between_activity_id,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code == .Success and outcome.should_grant) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onRealmBetweenMultiMotorChallengeRewardRequest(
    txn: *Transaction(pb.RealmBetweenMultiMotorChallengeRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareChallengeClaim(
        .realm_between,
        txn.message.RewardIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .RewardIds = .empty });
        return;
    }
    grantChallengeRewards(
        .realm_between,
        outcome.newly_reward_ids,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushChallengeNotifiesForClaims(.realm_between, activity_extra, outcome.claims, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .RewardIds = outcome.response_ids });
}

// ---------------- RoadBook handlers ----------------

pub fn onRoadBookLevelUpRequest(
    txn: *Transaction(pb.RoadBookLevelUpRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performLevelUp(
        .road_book,
        travel.road_book_activity_id,
        activity_extra,
        assets,
        inventory_comp,
        fs,
        alloc,
    );
    if (outcome.code == .Success) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onRoadBookMultiTaskRewardRequest(
    txn: *Transaction(pb.RoadBookMultiTaskRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareTaskClaim(
        .road_book,
        travel.road_book_activity_id,
        txn.message.TaskIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .TaskIds = .empty });
        return;
    }
    grantTaskRewards(
        .road_book,
        travel.road_book_activity_id,
        outcome.newly_claimed,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushTaskNotifies(.road_book, outcome.newly_claimed, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .TaskIds = outcome.response_ids });
}

pub fn onRoadBookTakeTaskFinalRewardRequest(
    txn: *Transaction(pb.RoadBookTakeTaskFinalRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performFinalClaim(
        .road_book,
        travel.road_book_activity_id,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code == .Success and outcome.should_grant) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onRoadBookMultiMotorChallengeRewardRequest(
    txn: *Transaction(pb.RoadBookMultiMotorChallengeRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareChallengeClaim(
        .road_book,
        txn.message.RewardIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .RewardIds = .empty });
        return;
    }
    grantChallengeRewards(
        .road_book,
        outcome.newly_reward_ids,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushChallengeNotifiesForClaims(.road_book, activity_extra, outcome.claims, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .RewardIds = outcome.response_ids });
}

// ---------------- MapTravel handlers ----------------

pub fn onMapTravelLevelUpRequest(
    txn: *Transaction(pb.MapTravelLevelUpRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performLevelUp(
        .map_travel,
        travel.map_travel_activity_id,
        activity_extra,
        assets,
        inventory_comp,
        fs,
        alloc,
    );
    if (outcome.code == .Success) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onMapTravelMultiTaskRewardRequest(
    txn: *Transaction(pb.MapTravelMultiTaskRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareTaskClaim(
        .map_travel,
        travel.map_travel_activity_id,
        txn.message.TaskIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .TaskIds = .empty });
        return;
    }
    grantTaskRewards(
        .map_travel,
        travel.map_travel_activity_id,
        outcome.newly_claimed,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushTaskNotifies(.map_travel, outcome.newly_claimed, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .TaskIds = outcome.response_ids });
}

pub fn onMapTravelTakeTaskFinalRewardRequest(
    txn: *Transaction(pb.MapTravelTakeTaskFinalRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try performFinalClaim(
        .map_travel,
        travel.map_travel_activity_id,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code == .Success and outcome.should_grant) {
        grantLevelUpReward(outcome.reward_id, txn.conn, fs, assets, inventory_comp, basic_comp, alloc, io);
    }
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onMapTravelMultiSoarChallengeRewardRequest(
    txn: *Transaction(pb.MapTravelMultiSoarChallengeRewardRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const outcome = try prepareChallengeClaim(
        .map_travel,
        txn.message.RewardIds.items,
        activity_extra,
        assets,
        fs,
        alloc,
    );
    if (outcome.code != .Success) {
        txn.respond(.{ .ErrorCode = outcome.code, .RewardIds = .empty });
        return;
    }
    grantChallengeRewards(
        .map_travel,
        outcome.newly_reward_ids,
        txn.conn,
        fs,
        assets,
        inventory_comp,
        basic_comp,
        alloc,
        io,
    );
    pushChallengeNotifiesForClaims(.map_travel, activity_extra, outcome.claims, txn.conn, alloc, io);
    txn.respond(.{ .ErrorCode = .Success, .RewardIds = outcome.response_ids });
}
