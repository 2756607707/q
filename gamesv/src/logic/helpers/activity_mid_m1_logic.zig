const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const condition_eval = @import("condition_eval.zig");
const simple_activity2 = @import("simple_activity2.zig");

const log = std.log.scoped(.activity_mid_m1);

const DataField = @FieldType(pb.ActivityData, "Data");

// State group ids (2100-2199) inside ActivityProgressInfo.
pub const group_cornice_score: i32 = 2100;
pub const group_cornice_remain: i32 = 2101;
pub const group_cornice_rewarded: i32 = 2102;
pub const group_motor_develop_claimed: i32 = 2110;
pub const group_motor_linkage_claimed: i32 = 2120;
pub const group_motor_decal_claimed: i32 = 2130;
pub const group_line_cross_claimed: i32 = 2140;
pub const group_encircle_passed: i32 = 2150;
pub const group_encircle_min_step: i32 = 2151;
pub const group_golem_crack_finished: i32 = 2160;
pub const group_avignon_claimed: i32 = 2170;

fn optionalChild(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .optional => |opt| opt.child,
        else => T,
    };
}

const golem_state_wrap_type = optionalChild(@FieldType(pb.GolemCrackLevelInfo, "NlC"));
const golem_time_wrap_type = optionalChild(@FieldType(pb.GolemCrackLevelInfo, "VlC"));

pub fn clampI32(value: i64) i32 {
    if (value <= 0) return 0;
    if (value > std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(value);
}

fn activityTypeMatches(assets: *const Assets, activity_id: i32, expected: pb.ActivityType) bool {
    if (activity_id <= 0) return false;
    const cfg = assets.tables.activity.getDataById(activity_id) orelse return false;
    const actual = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse return false;
    return actual == expected;
}

fn findActivityIdByType(assets: *const Assets, expected: pb.ActivityType) i32 {
    var fallback: i32 = 0;
    for (assets.tables.activity.items) |cfg| {
        const actual = std.enums.fromInt(pb.ActivityType, cfg.Type) orelse continue;
        if (actual != expected) continue;
        if (!cfg.HideActivity) return cfg.Id;
        if (fallback == 0) fallback = cfg.Id;
    }
    return fallback;
}

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    var data: DataField = null;
    switch (activity_type) {
        .CorniceMeeting => data = .{ .ActivityCorniceMeetingData = try buildCorniceMeeting(ctx) },
        .MotorDevelop => data = .{ .MotorDevelopActivityData = try buildMotorDevelop(ctx) },
        .MotorcycleIpLink => data = .{ .MotorCycleIpActivityData = try buildMotorLinkage(ctx) },
        .MotorDecalActivity => data = .{ .MotorDecalActivityData = try buildMotorDecal(ctx) },
        .LineCross => data = .{ .ActivityLineCrossData = try buildLineCross(ctx) },
        .Encircle => data = .{ .EncircleActivityPb = try buildEncircle(ctx) },
        .GolemCrackActivity => data = .{ .GolemCrackActivityInfo = try buildGolemCrack(ctx) },
        .Avignon => data = .{ .ActivityAvignon = try buildAvignon(ctx) },
        else => {},
    }
    return data;
}

// ===== 2.2 CorniceMeeting =====

pub fn buildCorniceMeeting(ctx: simple_activity2.BuildContext) !pb.ActivityCorniceMeetingData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityCorniceMeetingData = .{ .UnlockTime = 0 };
    for (ctx.assets.tables.cornice_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, group_cornice_score, row.Id));
        const remain = clampI32(simple_activity2.getValue(info, ctx.activity_id, group_cornice_remain, row.Id));
        const mask = simple_activity2.getValue(info, ctx.activity_id, group_cornice_rewarded, row.Id);
        var entry: pb.ActivityCorniceMeetingLevelEntryData = .{
            .MaxScore = score,
            .RemainTime = remain,
            .UnlockTime = 0,
        };
        for (0..row.RewardList.len) |i| {
            if (i >= 62) break;
            const bit: i64 = @as(i64, 1) << @as(u6, @intCast(i));
            if ((mask & bit) != 0) {
                try entry.RewardedMap.append(ctx.allocator, @intCast(i));
            }
        }
        try data.LevelEntryData.append(ctx.allocator, .{ .key = row.Id, .value = entry });
    }
    return data;
}

pub fn enterCorniceChallenge(ctx: simple_activity2.Ctx, challenge_id: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.cornice_challenge.getDataById(challenge_id) orelse return .NoPlayIdCorniceReward;
    if (!activityTypeMatches(ctx.assets, row.ActivityId, .CorniceMeeting)) return .ActivityNoOpenCorniceReward;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const target_score: i64 = @max(row.MaxScore, 0);
    const old_score = simple_activity2.getValue(info, row.ActivityId, group_cornice_score, row.Id);
    const new_score = @max(old_score, target_score);
    info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_cornice_score, row.Id, new_score);
    const remain = clampI32(simple_activity2.getValue(info, row.ActivityId, group_cornice_remain, row.Id));
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    const score_i32 = clampI32(new_score);
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act18364Notify{
        .F2 = true,
        .F8 = remain,
        .F12 = score_i32,
        .F13 = true,
        .F15 = row.Id,
    }) catch |err| {
        log.warn("failed to push cornice challenge notify {d}: {t}", .{ row.Id, err });
    };
    return .Success;
}

pub const CorniceClaimResult = struct {
    code: pb.ErrorCode,
    granted: std.ArrayList(pb.MapEntry(i32, pb.ActPb_pem)) = .empty,
};

const CornicePendingGrant = struct {
    drop_id: i32,
};

pub fn claimCorniceRewards(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    entries: []const pb.MapEntry(i32, pb.ActPb_pem),
) !CorniceClaimResult {
    if (activity_id <= 0) return .{ .code = .RequestParamError };
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return .{ .code = .ActivityNoOpenCorniceReward };
    if (cfg.Type != @intFromEnum(pb.ActivityType.CorniceMeeting)) return .{ .code = .ActivityNoOpenCorniceReward };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending: std.ArrayList(CornicePendingGrant) = .empty;
    var granted: std.ArrayList(pb.MapEntry(i32, pb.ActPb_pem)) = .empty;

    for (entries) |entry| {
        const row = ctx.assets.tables.cornice_challenge.getDataById(entry.key) orelse return .{ .code = .NoPlayIdCorniceReward };
        if (row.ActivityId != activity_id) return .{ .code = .ActivityNoOpenCorniceReward };
        const score = simple_activity2.getValue(info, row.ActivityId, group_cornice_score, row.Id);
        var mask = simple_activity2.getValue(info, row.ActivityId, group_cornice_rewarded, row.Id);
        var pem: pb.ActPb_pem = .{};
        for (entry.value.F1.items) |raw_index| {
            if (raw_index < 0) return .{ .code = .NoPlayIdCorniceReward };
            const index: usize = @intCast(raw_index);
            if (index >= row.RewardList.len or index >= 62) return .{ .code = .NoPlayIdCorniceReward };
            const reward_entry = row.RewardList[index];
            const bit: i64 = @as(i64, 1) << @as(u6, @intCast(index));
            if ((mask & bit) != 0) return .{ .code = .RewardedCorniceReward };
            if (score < @as(i64, reward_entry.Item1)) return .{ .code = .ScoreLimitCorniceReward };
            if (reward_entry.Item2 <= 0) return .{ .code = .NoPlayIdCorniceReward };
            mask |= bit;
            try pending.append(ctx.alloc.arena, .{ .drop_id = reward_entry.Item2 });
            try pem.F1.append(ctx.alloc.arena, raw_index);
        }
        if (pem.F1.items.len != 0) {
            try granted.append(ctx.alloc.arena, .{ .key = row.Id, .value = pem });
            info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_cornice_rewarded, row.Id, mask);
        }
    }

    if (pending.items.len == 0) {
        return .{ .code = .Success, .granted = granted };
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (pending.items) |item| {
        if (item.drop_id > 0) try drop_ids.append(ctx.alloc.arena, item.drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError };
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit cornice: {t}", .{err});
        return .{ .code = .InternalError };
    };
    return .{ .code = .Success, .granted = granted };
}

// ===== 2.16 MotorDevelop =====

pub fn buildMotorDevelop(ctx: simple_activity2.BuildContext) !pb.MotorDevelopActivityData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.MotorDevelopActivityData = .{};
    for (ctx.assets.tables.motor_develop_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (row.TaskId <= 0) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, group_motor_develop_claimed, row.TaskId);
        const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
        try data.Task.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = state,
        });
    }
    return data;
}

fn findMotorDevelopTask(assets: *const Assets, task_id: i32) ?Assets.DataTables.MotorDevelopTask {
    for (assets.tables.motor_develop_task.items) |row| {
        if (row.TaskId == task_id) return row;
    }
    return null;
}

pub fn claimMotorDevelopTasks(ctx: simple_activity2.Ctx, task_ids: []const i32) !pb.ErrorCode {
    if (task_ids.len == 0) return .ErrMotorDevelopRequestParam;

    var seen: std.ArrayList(i32) = .empty;
    var rows: std.ArrayList(Assets.DataTables.MotorDevelopTask) = .empty;
    for (task_ids) |task_id| {
        if (task_id <= 0) return .ErrMotorDevelopRequestParam;
        for (seen.items) |existing| {
            if (existing == task_id) return .ErrMotorDevelopParamDuplicate;
        }
        try seen.append(ctx.alloc.arena, task_id);
        const row = findMotorDevelopTask(ctx.assets, task_id) orelse return .ErrMotorDevelopTaskNotFound;
        if (!activityTypeMatches(ctx.assets, row.ActivityId, .MotorDevelop)) return .ErrMotorDevelopActivityNotOpen;
        try rows.append(ctx.alloc.arena, row);
    }

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (rows.items) |row| {
        if (simple_activity2.isClaimed(info, row.ActivityId, group_motor_develop_claimed, row.TaskId)) {
            return .ErrMotorDevelopParamDuplicate;
        }
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_motor_develop_claimed, row.TaskId, 1);
    }
    var items: std.ArrayList(activity_reward.ItemGrant) = .empty;
    var notify_tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (rows.items) |row| {
        var it = row.TaskReward.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
            try items.append(ctx.alloc.arena, .{ .id = entry.key_ptr.*, .count = entry.value_ptr.* });
        }
        const taken: pb.ConditionTaskState = .ConditionTaskTaken;
        try notify_tasks.append(ctx.alloc.arena, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = taken,
        });
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), items.items, &.{save}) catch |err| {
        log.err("failed to grant motor develop rewards: {t}", .{err});
        return .InternalError;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act27674Notify{ .F4 = notify_tasks }) catch |err| {
        log.warn("failed to push motor develop notify: {t}", .{err});
    };
    return .Success;
}

// ===== 2.14 MotorcycleIpLink / MotoLinkage =====

pub fn buildMotorLinkage(ctx: simple_activity2.BuildContext) !pb.MotorCycleIpActivityData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.MotorCycleIpActivityData = .{};
    for (ctx.assets.tables.motor_linkage_quest.items) |row| {
        if (row.TaskId <= 0) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, group_motor_linkage_claimed, row.TaskId);
        const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
        try data.TaskDataList.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = state,
        });
    }
    return data;
}

pub const IdListResult = struct {
    code: pb.ErrorCode,
    ids: std.ArrayList(i32) = .empty,
};

fn collectRewardItems(
    arena: std.mem.Allocator,
    out: *std.ArrayList(activity_reward.ItemGrant),
    map: anytype,
) !void {
    var copy = map;
    var it = copy.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
        try out.append(arena, .{ .id = entry.key_ptr.*, .count = entry.value_ptr.* });
    }
}

pub fn claimMotorLinkageRewards(ctx: simple_activity2.Ctx, ip_id: i32) !IdListResult {
    if (ip_id <= 0) return .{ .code = .MotorcycleMotorIpErr };
    if (ctx.assets.tables.motor_linkage_ip.getDataById(ip_id) == null) return .{ .code = .MotorcycleMotorIpErr };
    const state_activity_id = findActivityIdByType(ctx.assets, .MotorcycleIpLink);
    if (state_activity_id <= 0) return .{ .code = .RequestParamError };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.MotorLinkageQuest) = .empty;
    for (ctx.assets.tables.motor_linkage_quest.items) |row| {
        if (row.Ip != ip_id) continue;
        if (simple_activity2.isClaimed(info, state_activity_id, group_motor_linkage_claimed, row.TaskId)) continue;
        try rows.append(ctx.alloc.arena, row);
    }
    if (rows.items.len == 0) return .{ .code = .MotorcycleRewardEmpty };

    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, state_activity_id, group_motor_linkage_claimed, row.TaskId, 1);
    }
    var result: IdListResult = .{ .code = .Success };
    var items: std.ArrayList(activity_reward.ItemGrant) = .empty;
    for (rows.items) |row| {
        try result.ids.append(ctx.alloc.arena, row.TaskId);
        try collectRewardItems(ctx.alloc.arena, &items, row.RewardInfo.map);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError };
    };
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), items.items, &.{save}) catch |err| {
        log.err("failed to grant motor linkage rewards for ip {d}: {t}", .{ ip_id, err });
        return .{ .code = .InternalError };
    };
    for (result.ids.items) |task_id| {
        const taken: pb.ConditionTaskState = .ConditionTaskTaken;
        const task: pb.ConditionTask = .{
            .Id = task_id,
            .Current = 1,
            .Target = 1,
            .Status = taken,
        };
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act20545Notify{ .F5 = task }) catch |err| {
            log.warn("failed to push motor linkage task notify {d}: {t}", .{ task_id, err });
        };
    }
    return result;
}

// ===== 2.15 MotorDecalActivity / MotorDecalLink =====

fn motorDecalStateActivityId(assets: *const Assets, fallback: i32) i32 {
    const found = findActivityIdByType(assets, .MotorDecalActivity);
    return if (found > 0) found else fallback;
}

fn motorDecalIpMatchesActivity(_: Assets.DataTables.MotorDecalIp, _: i32) bool {
    // The registered MotorDecalIp schema only exposes Id/IpStickerList; all IP
    // rows are valid candidates and the client falls back to its first IP when
    // a returned id does not belong to the current activity's IP list.
    return true;
}

pub fn buildMotorDecal(ctx: simple_activity2.BuildContext) !pb.MotorDecalActivityData {
    const state_activity_id = motorDecalStateActivityId(ctx.assets, ctx.activity_id);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.MotorDecalActivityData = .{};
    for (ctx.assets.tables.motor_decal_quest.items) |row| {
        if (row.TaskId <= 0) continue;
        const claimed = simple_activity2.isClaimed(info, state_activity_id, group_motor_decal_claimed, row.TaskId);
        const state: pb.ConditionTaskState = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = state,
        });
    }
    return data;
}

pub const I32Result = struct {
    code: pb.ErrorCode,
    value: i32 = 0,
};

pub fn requestMotorDecalIp(ctx: simple_activity2.Ctx, activity_id: i32) I32Result {
    if (!activityTypeMatches(ctx.assets, activity_id, .MotorDecalActivity)) {
        return .{ .code = .RequestParamError };
    }
    const rows = ctx.assets.tables.motor_decal_ip.items;
    if (rows.len == 0) return .{ .code = .MotorcycleMotorIpErr };

    var candidate_count: usize = 0;
    for (rows) |row| {
        if (motorDecalIpMatchesActivity(row, activity_id)) candidate_count += 1;
    }
    if (candidate_count == 0) return .{ .code = .MotorcycleMotorIpErr };

    const seed: i64 = @as(i64, ctx.player_id) + simple_activity2.nowSeconds(ctx.io);
    var pick: i64 = @mod(seed, @as(i64, @intCast(candidate_count)));
    for (rows) |row| {
        if (!motorDecalIpMatchesActivity(row, activity_id)) continue;
        if (pick == 0) return .{ .code = .Success, .value = row.Id };
        pick -= 1;
    }
    return .{ .code = .MotorcycleMotorIpErr };
}

pub fn claimMotorDecalRewards(ctx: simple_activity2.Ctx, ip_id: i32) !IdListResult {
    if (ip_id <= 0) return .{ .code = .MotorcycleMotorIpErr };
    if (ctx.assets.tables.motor_decal_ip.getDataById(ip_id) == null) return .{ .code = .MotorcycleMotorIpErr };
    const state_activity_id = motorDecalStateActivityId(ctx.assets, 0);
    if (state_activity_id <= 0) return .{ .code = .RequestParamError };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.MotorDecalQuest) = .empty;
    for (ctx.assets.tables.motor_decal_quest.items) |row| {
        if (row.Ip != ip_id) continue;
        if (simple_activity2.isClaimed(info, state_activity_id, group_motor_decal_claimed, row.TaskId)) continue;
        try rows.append(ctx.alloc.arena, row);
    }
    if (rows.items.len == 0) return .{ .code = .MotorcycleRewardEmpty };

    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, state_activity_id, group_motor_decal_claimed, row.TaskId, 1);
    }
    var result: IdListResult = .{ .code = .Success };
    var items: std.ArrayList(activity_reward.ItemGrant) = .empty;
    for (rows.items) |row| {
        try result.ids.append(ctx.alloc.arena, row.TaskId);
        try collectRewardItems(ctx.alloc.arena, &items, row.RewardInfo.map);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError };
    };
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), items.items, &.{save}) catch |err| {
        log.err("failed to grant motor decal rewards for ip {d}: {t}", .{ ip_id, err });
        return .{ .code = .InternalError };
    };
    for (result.ids.items) |task_id| {
        const taken: pb.ConditionTaskState = .ConditionTaskTaken;
        const task: pb.ConditionTask = .{
            .Id = task_id,
            .Current = 1,
            .Target = 1,
            .Status = taken,
        };
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act20711Notify{ .F2 = task }) catch |err| {
            log.warn("failed to push motor decal task notify {d}: {t}", .{ task_id, err });
        };
    }
    return result;
}

// ===== 2.28 LineCross =====

fn lineCrossGroupComplete(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    group_id: i32,
) bool {
    const group = assets.tables.line_cross_group.getDataById(group_id) orelse return false;
    for (group.ChallengeList) |challenge_id| {
        if (!simple_activity2.isClaimed(info, activity_id, group_line_cross_claimed, challenge_id)) return false;
    }
    return true;
}

fn lineCrossPreChallengeState(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    group_id: i32,
) bool {
    const group = assets.tables.line_cross_group.getDataById(group_id) orelse return false;
    for (group.NeedFinishGroup) |need_group_id| {
        if (!lineCrossGroupComplete(assets, info, activity_id, need_group_id)) return false;
    }
    return true;
}

pub fn buildLineCross(ctx: simple_activity2.BuildContext) !pb.ActivityLineCrossData {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityLineCrossData = .{};
    for (ctx.assets.tables.line_cross_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, group_line_cross_claimed, row.Id);
        try data.Challenges.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .CanGetReward = claimed,
            .OpenTime = 0,
            .RewardDataId = row.RewardId,
            .EntityConfigId = row.EntityConfigId,
            .IsPreChallengeState = lineCrossPreChallengeState(ctx.assets, info, ctx.activity_id, row.GroupId),
        });
    }
    return data;
}

pub const LineCrossClaimResult = struct {
    code: pb.ErrorCode,
    entry: ?pb.ActPb_Eed = null,
    notify: bool = false,
};

pub fn claimLineCrossChallenge(ctx: simple_activity2.Ctx, challenge_id: i32) !LineCrossClaimResult {
    const row = ctx.assets.tables.line_cross_challenge.getDataById(challenge_id) orelse {
        return .{ .code = .ErrLineCrossChallengeNotFound };
    };
    if (!activityTypeMatches(ctx.assets, row.ActivityId, .LineCross)) {
        return .{ .code = .ErrLineCrossChallengeNotFound };
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const pre_ok = lineCrossPreChallengeState(ctx.assets, info, row.ActivityId, row.GroupId);
    if (!pre_ok) return .{ .code = .ErrLineCrossChallengeNotFound };

    const already = simple_activity2.isClaimed(info, row.ActivityId, group_line_cross_claimed, row.Id);
    if (!already) {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_line_cross_claimed, row.Id, 1);
        const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
            return .{ .code = .InternalError };
        };
        _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.RewardId > 0) row.RewardId else 0, &.{save}) catch |err| {
            log.err("failed to commit line_cross: {t}", .{err});
            return .{ .code = .InternalError };
        };
    }

    const entry: pb.ActPb_Eed = .{
        .F1 = row.Id,
        .F2 = true,
        .F3 = 0,
        .F4 = row.RewardId,
        .F5 = row.EntityConfigId,
        .F6 = true,
    };
    return .{ .code = .Success, .entry = entry, .notify = true };
}

// ===== 2.27 Encircle =====

pub fn buildEncircle(ctx: simple_activity2.BuildContext) !pb.EncircleActivityPb {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.EncircleActivityPb = .{};
    for (ctx.assets.tables.encircle_challenge_group.items) |group| {
        if (group.ActivityId != ctx.activity_id) continue;
        for (group.Challenges) |challenge_id| {
            if (challenge_id <= 0) continue;
            if (ctx.assets.tables.encircle_challenge.getDataById(challenge_id) == null) continue;
            var duplicate = false;
            for (data.Challenges.items) |existing| {
                if (existing.ChallengeId == challenge_id) {
                    duplicate = true;
                    break;
                }
            }
            if (duplicate) continue;
            const pass = simple_activity2.isClaimed(info, ctx.activity_id, group_encircle_passed, challenge_id);
            const min_step = clampI32(simple_activity2.getValue(info, ctx.activity_id, group_encircle_min_step, challenge_id));
            try data.Challenges.append(ctx.allocator, .{
                .ChallengeId = challenge_id,
                .OpenTime = 0,
                .Pass = pass,
                .MinStep = min_step,
            });
        }
    }
    return data;
}

const EncircleResolved = struct {
    challenge: Assets.DataTables.EncircleChallenge,
    group: Assets.DataTables.EncircleChallengeGroup,
};

fn encircleResolve(assets: *const Assets, challenge_id: i32) ?EncircleResolved {
    if (challenge_id <= 0) return null;
    const challenge = assets.tables.encircle_challenge.getDataById(challenge_id) orelse return null;
    for (assets.tables.encircle_challenge_group.items) |group| {
        var found = false;
        for (group.Challenges) |cid| {
            if (cid == challenge_id) {
                found = true;
                break;
            }
        }
        if (!found) continue;
        if (!activityTypeMatches(assets, group.ActivityId, .Encircle)) return null;
        return .{ .challenge = challenge, .group = group };
    }
    return null;
}

pub fn enterEncircleChallenge(ctx: simple_activity2.Ctx, challenge_id: i32) !pb.ErrorCode {
    const resolved = encircleResolve(ctx.assets, challenge_id) orelse return .EncircleChallengeCfgNotFound;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (resolved.challenge.PreId != 0 and
        !simple_activity2.isClaimed(info, resolved.group.ActivityId, group_encircle_passed, resolved.challenge.PreId))
    {
        return .EncirclePreChallengeNotPass;
    }
    return .Success;
}

pub fn completeEncircleChallenge(
    ctx: simple_activity2.Ctx,
    challenge_id: i32,
    result: i32,
    score: i32,
) !pb.ErrorCode {
    const resolved = encircleResolve(ctx.assets, challenge_id) orelse return .EncircleChallengeCfgNotFound;
    if (score < 0) return .EncircleChallengeStepErr;
    const activity_id = resolved.group.ActivityId;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (result != 1) return .Success;
    if (resolved.challenge.PreId != 0 and
        !simple_activity2.isClaimed(info, activity_id, group_encircle_passed, resolved.challenge.PreId))
    {
        return .EncirclePreChallengeNotPass;
    }

    const old_pass = simple_activity2.isClaimed(info, activity_id, group_encircle_passed, challenge_id);
    const old_min = clampI32(simple_activity2.getValue(info, activity_id, group_encircle_min_step, challenge_id));
    var new_min = old_min;
    if (score > 0 and (old_min <= 0 or score < old_min)) new_min = score;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_encircle_passed, challenge_id, 1);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_encircle_min_step, challenge_id, new_min);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    const drop_id: i32 = if (!old_pass and resolved.challenge.RewardId > 0) resolved.challenge.RewardId else 0;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), drop_id, &.{save}) catch |err| {
        log.err("failed to commit encircle: {t}", .{err});
        return .InternalError;
    };
    const update: pb.ActPb_ryg = .{
        .F1 = challenge_id,
        .F2 = 0,
        .F3 = true,
        .F5 = new_min,
    };
    var updates: std.ArrayList(pb.ActPb_ryg) = .empty;
    try updates.append(ctx.alloc.arena, update);
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act21412Notify{ .F4 = updates }) catch |err| {
        log.warn("failed to push encircle notify {d}: {t}", .{ challenge_id, err });
    };
    return .Success;
}

// ===== 2.10 GolemCrackActivity =====

fn golemLevelUnlocked(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.GolemCrack,
) bool {
    if (row.UnlockId == 0 or row.UnlockId == row.Id) return true;
    if (assets.tables.golem_crack.getDataById(row.UnlockId) == null) return true;
    return simple_activity2.isClaimed(info, activity_id, group_golem_crack_finished, row.UnlockId);
}

pub fn buildGolemCrack(ctx: simple_activity2.BuildContext) !pb.GolemCrackActivityInfo {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.GolemCrackActivityInfo = .{};
    for (ctx.assets.tables.golem_crack.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const finished = simple_activity2.isClaimed(info, ctx.activity_id, group_golem_crack_finished, row.Id);
        const state: pb.GolemCrackState = if (finished)
            .GolemCrackFinished
        else if (golemLevelUnlocked(ctx.assets, info, ctx.activity_id, row))
            .GolemCrackUnlocked
        else
            .GolemCrackLocked;
        var level_info: pb.GolemCrackLevelInfo = .{ .id = row.Id };
        level_info.NlC = @unionInit(golem_state_wrap_type, "state", @as(?pb.GolemCrackState, state));
        level_info.VlC = @unionInit(golem_time_wrap_type, "UnlockTime", @as(i64, 0));
        try data.GolemCrackLevelInfos.append(ctx.allocator, level_info);
    }
    return data;
}

pub fn reportGolemCrackLevel(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    level_info: ?pb.ActPb_LRp,
) !pb.ErrorCode {
    const lrp = level_info orelse return .ErrGolemCrackLevelConfigNotExist;
    if (lrp.F1 <= 0) return .ErrGolemCrackLevelConfigNotExist;
    const row = ctx.assets.tables.golem_crack.getDataById(lrp.F1) orelse return .ErrGolemCrackLevelConfigNotExist;
    if (activity_id != 0 and activity_id != row.ActivityId) return .ErrActivityNotMatchGolemCrackLevel;
    if (!activityTypeMatches(ctx.assets, row.ActivityId, .GolemCrackActivity)) return .ErrGolemCrackActivityDataNotFound;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (!simple_activity2.isClaimed(info, row.ActivityId, group_golem_crack_finished, row.Id)) {
        info = try activity_progress.set(ctx.alloc.arena, info, row.ActivityId, group_golem_crack_finished, row.Id, 1);
        const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
        _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.DropId > 0) row.DropId else 0, &.{save}) catch |err| {
            log.err("failed to commit golem_crack: {t}", .{err});
            return .InternalError;
        };
    }
    return .Success;
}

// ===== 2.20 Avignon =====

fn avignonStageUnlocked(ctx: simple_activity2.BuildContext, open_condition_id: i32) bool {
    if (open_condition_id <= 0) return true;
    const basic = ctx.basic_comp orelse return false;
    const cond_ctx = simple_activity2.buildConditionCtx(
        ctx.assets,
        basic,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
    return condition_eval.evaluateGroup(cond_ctx, open_condition_id);
}

pub fn buildAvignon(ctx: simple_activity2.BuildContext) !pb.ActivityAvignon {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (ctx.assets.tables.avignon_task.items) |row| {
        if (row.TaskId <= 0) continue;
        const state: pb.ActivityTaskState = if (simple_activity2.isClaimed(info, ctx.activity_id, group_avignon_claimed, row.TaskId))
            .ActivityTaskTaken
        else
            .ActivityTaskFinish;
        try tasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = state,
        });
    }
    var stages: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.avignon_stage.items) |row| {
        if (avignonStageUnlocked(ctx, row.OpenConditionId)) {
            try stages.append(ctx.allocator, row.Id);
        }
    }
    var data: pb.ActivityAvignon = .{};
    data.RewardData = pb.ActivityTaskData{ .ActivityTasks = tasks };
    data.StageId = stages;
    return data;
}

pub fn claimAvignonTask(ctx: simple_activity2.Ctx, activity_id: i32, task_id: i32) !pb.ErrorCode {
    const cfg = ctx.assets.tables.activity.getDataById(activity_id) orelse return .AvignonNotConfig;
    if (cfg.Type != @intFromEnum(pb.ActivityType.Avignon)) return .AvignonNotOpen;
    if (task_id <= 0) return .AvignonTaskNotData;
    const row = ctx.assets.tables.avignon_task.getDataById(task_id) orelse return .AvignonTaskNotData;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, group_avignon_claimed, task_id)) return .AvignonHadReward;
    if (row.TaskReward <= 0) return .AvignonNotConfig;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_avignon_claimed, task_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.TaskReward > 0) row.TaskReward else 0, &.{save}) catch |err| {
        log.err("failed to commit avignon: {t}", .{err});
        return .InternalError;
    };

    const taken: pb.ActivityTaskState = .ActivityTaskTaken;
    const task: pb.ActivityTask = .{
        .Id = task_id,
        .Current = 1,
        .Target = 1,
        .Status = taken,
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act21154Notify{ .F12 = 0, .F15 = task }) catch |err| {
        log.warn("failed to push avignon task notify {d}: {t}", .{ task_id, err });
    };
    return .Success;
}
