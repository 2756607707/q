const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const simple_activity2 = @import("simple_activity2.zig");
const condition_eval = @import("condition_eval.zig");
const moon_building = @import("moon_building.zig");
const moon_team = @import("moon_team.zig");
const MoonTeamInfo = @import("../../fs/MoonTeamInfo.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const BuildingInfo = @import("../../fs/BuildingInfo.zig");

const log = std.log.scoped(.activity_mid_m2);

const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");

pub const day_seconds: i64 = 24 * 60 * 60;
pub const activity_window_seconds: i64 = 365 * day_seconds;

// ActivityProgressInfo group ids for this batch (valid range 2200-2299).
pub const group_through_train: i32 = 2200;
pub const group_anniversary_personal: i32 = 2201;
pub const group_anniversary_world: i32 = 2202;
pub const group_total_topup_claimed: i32 = 2203;
pub const group_total_topup_score: i32 = 2204;
pub const group_total_topup_goods: i32 = 2205;
pub const group_total_topup_recharge: i32 = 2206;
pub const group_consumptive_claimed: i32 = 2207;
pub const group_consumptive_score: i32 = 2208;
pub const group_longshan_claimed: i32 = 2209;
pub const group_longshan_score_claimed: i32 = 2210;
pub const group_trackmoon_target_claimed: i32 = 2211;
pub const group_trackmoon_handbook_claimed: i32 = 2212;
pub const group_trackmoon_memory: i32 = 2213;
pub const group_trackmoon_progress: i32 = 2214;
// Memory panel record slots (15206 cases 7/8/9): a {s5n, D8n} pair per slot.
pub const group_trackmoon_memory_delegation: i32 = 2218;
pub const group_trackmoon_memory_edit_team: i32 = 2219;
pub const group_trackmoon_memory_trained_role: i32 = 2220;
pub const group_trackmoon_delegation_done: i32 = 2221;
// One-shot invest bit per delegation id. Without it a successful invest refunds
// the whole stake (Gold=invest) and can be repeated for +EV infinite money; the
// client only invests once per accepted trip, so a per-row bit matches it.
pub const group_trackmoon_invested: i32 = 2222;
pub const group_blackcoast_task_claimed: i32 = 2215;
pub const group_blackcoast_progress_claimed: i32 = 2216;

const anniversary_personal_item_id: i32 = 74;

// ---------------------------------------------------------------------------
// Generic helpers
// ---------------------------------------------------------------------------

fn clampI32(value: i64) i32 {
    if (value <= 0) return 0;
    if (value >= @as(i64, std.math.maxInt(i32))) return std.math.maxInt(i32);
    return @intCast(value);
}

fn loadBuildInfo(ctx: simple_activity2.BuildContext) ActivityProgressInfo {
    return simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
}

fn loadCtxInfo(ctx: simple_activity2.Ctx) ActivityProgressInfo {
    return simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
}

fn activityExistsType(assets: *const Assets, activity_id: i32, want: pb.ActivityType) bool {
    if (activity_id <= 0) return false;
    const cfg = assets.tables.activity.getDataById(activity_id) orelse return false;
    return cfg.Type == @intFromEnum(want);
}

fn findActivityIdByType(assets: *const Assets, want: pb.ActivityType, fallback: i32) i32 {
    const want_int = @intFromEnum(want);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == want_int) return cfg.Id;
    }
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Type == want_int) return cfg.Id;
    }
    return fallback;
}

// ---------------------------------------------------------------------------
// Builder
// ---------------------------------------------------------------------------

pub fn build(ctx: simple_activity2.BuildContext, activity_type: pb.ActivityType) !?@FieldType(pb.ActivityData, "Data") {
    const Data = @FieldType(pb.ActivityData, "Data");
    var data: Data = null;
    switch (activity_type) {
        .ThroughTrain => data = .{ .ThroughTrainActivityData = try buildThroughTrain(ctx) },
        .ThroughTrainSummary => data = .{ .ThroughTrainSummaryActivityData = try buildThroughTrainSummary(ctx) },
        .AnniversaryTheme => data = .{ .ThemeCelebration = try buildAnniversary(ctx) },
        .TotalTopUp => data = .{ .TotalTopUpActivityInfo = try buildTotalTopUp(ctx) },
        .ConsumptiveActivity => data = .{ .CumulativeShopData = try buildConsumptive(ctx) },
        .LongShanMainActivity => data = .{ .ActivityLongShanMain = try buildLongShan(ctx) },
        .TrackMoonActivity => data = .{ .TrackMoonActivityTaskData = try buildTrackMoon(ctx) },
        .BlackCoastTheme => data = .{ .ActivityBlackCoastData = try buildBlackCoast(ctx) },
        else => return null,
    }
    return data;
}

// ---------------------------------------------------------------------------
// 2.21 ThroughTrain / ThroughTrainSummary
// ---------------------------------------------------------------------------

fn directTrainMainId(assets: *const Assets) i32 {
    for (assets.tables.direct_train_main.items) |row| {
        if (row.ActivityId > 0) return row.ActivityId;
    }
    return 110700001;
}

fn throughTrainSubFinished(
    assets: *const Assets,
    info: ActivityProgressInfo,
    quest_comp: ?*const PlayerQuestComponent,
    side_quest_comp: ?*const PlayerSideQuestComponent,
    activity_id: i32,
) bool {
    const main_id = directTrainMainId(assets);
    if (simple_activity2.isClaimed(info, main_id, group_through_train, activity_id)) return true;
    if (assets.tables.direct_train_activity.getDataById(activity_id)) |row| {
        if (row.SkipQuestId > 0 and simple_activity2.questFinished(quest_comp, side_quest_comp, row.SkipQuestId)) {
            return true;
        }
    }
    return false;
}

fn buildThroughTrain(ctx: simple_activity2.BuildContext) !pb.ThroughTrainActivityData {
    const info = loadBuildInfo(ctx);
    return .{
        .IsFinish = throughTrainSubFinished(
            ctx.assets,
            info,
            ctx.quest_comp,
            ctx.side_quest_comp,
            ctx.activity_id,
        ),
    };
}

fn buildThroughTrainSummary(ctx: simple_activity2.BuildContext) !pb.ThroughTrainSummaryActivityData {
    const info = loadBuildInfo(ctx);
    var data: pb.ThroughTrainSummaryActivityData = .{};
    if (ctx.assets.tables.direct_train_main.getDataById(ctx.activity_id)) |main| {
        for (main.SubActivityIds) |sub_id| {
            try data.ActivityIds.append(ctx.allocator, sub_id);
            if (throughTrainSubFinished(
                ctx.assets,
                info,
                ctx.quest_comp,
                ctx.side_quest_comp,
                sub_id,
            )) {
                try data.CompletedActivityIds.append(ctx.allocator, sub_id);
            }
        }
    }
    return data;
}

pub fn markThroughTrainFinished(ctx: simple_activity2.Ctx, activity_id: i32) !pb.ErrorCode {
    const known_row = ctx.assets.tables.direct_train_activity.getDataById(activity_id) != null;
    const known_act = activityExistsType(ctx.assets, activity_id, .ThroughTrain);
    if (!known_row and !known_act) return .DirectTrainActivityConfigNotFind;
    if (activity_id <= 0) return .DirectTrainActivityConfigNotFind;

    var info = loadCtxInfo(ctx);
    const main_id = directTrainMainId(ctx.assets);
    if (!simple_activity2.isClaimed(info, main_id, group_through_train, activity_id)) {
        info = try activity_progress.set(ctx.alloc.arena, info, main_id, group_through_train, activity_id, 1);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    }
    return .Success;
}

// ---------------------------------------------------------------------------
// 2.22 AnniversaryTheme
// ---------------------------------------------------------------------------

fn buildAnniversary(ctx: simple_activity2.BuildContext) !pb.ThemeCelebration {
    const info = loadBuildInfo(ctx);
    const activity_id = findActivityIdByType(ctx.assets, .AnniversaryTheme, 109700001);
    var data: pb.ThemeCelebration = .{};
    const begin = ctx.now - day_seconds;

    for (ctx.assets.tables.person_progress_curve.items) |row| {
        if (simple_activity2.isClaimed(info, activity_id, group_anniversary_personal, row.Id)) {
            try data.PersonalRewardIds.append(ctx.allocator, row.Id);
        }
    }
    for (ctx.assets.tables.world_progress_curve.items) |row| {
        if (simple_activity2.isClaimed(info, activity_id, group_anniversary_world, row.Id)) {
            try data.WorldRewardIds.append(ctx.allocator, row.Id);
        }
    }
    for (ctx.assets.tables.anniversary_entrance.items) |row| {
        try data.SubActivityTimes.append(ctx.allocator, .{
            .Id = row.Id,
            .BeginTime = begin,
        });
    }
    return data;
}

fn anniversaryDropId(assets: *const Assets, world: bool, reward_id: i32) i32 {
    if (world) {
        const row = assets.tables.world_progress_curve.getDataById(reward_id) orelse return 0;
        return row.DropId;
    }
    const row = assets.tables.person_progress_curve.getDataById(reward_id) orelse return 0;
    return row.DropId;
}

pub fn claimAnniversaryRewards(ctx: simple_activity2.Ctx, world: bool, reward_ids: []const i32) !pb.ErrorCode {
    if (reward_ids.len == 0) return .RequestParamError;
    const activity_id = findActivityIdByType(ctx.assets, .AnniversaryTheme, 109700001);
    const group = if (world) group_anniversary_world else group_anniversary_personal;
    var info = loadCtxInfo(ctx);
    const progress = ctx.inventory_comp.info.normalItemCount(anniversary_personal_item_id);

    var seen: std.ArrayList(i32) = .empty;
    for (reward_ids) |rid| {
        if (world) {
            const row = ctx.assets.tables.world_progress_curve.getDataById(rid) orelse return .RequestParamError;
            if (row.DropId <= 0) return .RequestParamError;
            if (progress < row.PersonalScore) return .ActivityTaskLock;
        } else {
            const row = ctx.assets.tables.person_progress_curve.getDataById(rid) orelse return .RequestParamError;
            if (row.DropId <= 0) return .RequestParamError;
            if (progress < row.Progress) return .ActivityTaskLock;
        }
        for (seen.items) |existing| {
            if (existing == rid) return .ActivityTaskRewardRepeat;
        }
        if (simple_activity2.isClaimed(info, activity_id, group, rid)) return .ActivityTaskRewardRepeat;
        try seen.append(ctx.alloc.arena, rid);
    }

    for (seen.items) |rid| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, rid, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (seen.items) |rid| {
        const drop_id = anniversaryDropId(ctx.assets, world, rid);
        if (drop_id > 0) try drop_ids.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit anniversary reward: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// ---------------------------------------------------------------------------
// 2.24 TotalTopUp
// ---------------------------------------------------------------------------

fn totalTopUpThreshold(assets: *const Assets, activity_id: i32, reward_id: i32) i32 {
    var index: i32 = 0;
    for (assets.tables.total_top_up_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.Id == reward_id) return index * 100;
        index += 1;
    }
    return 0;
}

fn buildTotalTopUp(ctx: simple_activity2.BuildContext) !pb.TotalTopUpActivityInfo {
    const info = loadBuildInfo(ctx);
    const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, group_total_topup_score, 0));
    var data: pb.TotalTopUpActivityInfo = .{ .Score = score };

    var index: i32 = 0;
    for (ctx.assets.tables.total_top_up_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const threshold = index * 100;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, group_total_topup_claimed, row.Id);
        const status: i32 = if (claimed) 2 else if (score >= threshold) 1 else 0;
        try data.TotalTopUpRewardInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .Score = threshold,
            .Status = status,
        });
        index += 1;
    }
    return data;
}

pub fn claimTotalTopUp(ctx: simple_activity2.Ctx, reward_id: i32, selected_ids: []const i32) !pb.ErrorCode {
    _ = selected_ids;
    const row = ctx.assets.tables.total_top_up_reward.getDataById(reward_id) orelse return .RequestParamError;
    const activity_id = row.ActivityId;
    if (!activityExistsType(ctx.assets, activity_id, .TotalTopUp)) return .TotalTopUpNoActivityConfig;

    var info = loadCtxInfo(ctx);
    if (simple_activity2.isClaimed(info, activity_id, group_total_topup_claimed, reward_id)) {
        return .TotalTopUpRewarded;
    }
    const score = clampI32(simple_activity2.getValue(info, activity_id, group_total_topup_score, 0));
    const threshold = totalTopUpThreshold(ctx.assets, activity_id, reward_id);
    if (score < threshold) return .TotalTopUpNoFinish;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_total_topup_claimed, reward_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    // The exported TotalTopUpReward table has no reward-content / drop column.
    // State is still recorded so status/progress stays consistent.
    log.warn("total top up reward {d} claimed; reward content is not present in TotalTopUpReward table", .{reward_id});

    var list: std.ArrayList(pb.ActPb_vRf) = .empty;
    list.append(ctx.alloc.arena, .{
        .F1 = row.Id,
        .F2 = threshold,
        .F4 = 2,
    }) catch |err| {
        log.warn("failed to build total top up notify: {t}", .{err});
        return .Success;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act17958Notify{ .F7 = list }) catch |err| {
        log.warn("failed to push total top up reward notify: {t}", .{err});
    };
    return .Success;
}

pub const TotalTopUpScoreResult = struct {
    code: pb.ErrorCode = .Success,
    entries: std.ArrayList(pb.ActPb_yRf) = .empty,
};

pub fn queryTotalTopUpScores(ctx: simple_activity2.Ctx, activity_id: i32) !TotalTopUpScoreResult {
    var result: TotalTopUpScoreResult = .{};
    if (!activityExistsType(ctx.assets, activity_id, .TotalTopUp)) {
        result.code = .TotalTopUpNoActivityConfig;
        return result;
    }
    const info = loadCtxInfo(ctx);
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id) continue;
        if (entry.group != group_total_topup_goods and entry.group != group_total_topup_recharge) continue;
        if (entry.value == 0) continue;
        const typ: i32 = if (entry.group == group_total_topup_goods) 1 else 0;
        try result.entries.append(ctx.alloc.arena, .{
            .F1 = 0,
            .F2 = entry.key,
            .F3 = typ,
            .F4 = clampI32(entry.value),
        });
    }
    return result;
}

// ---------------------------------------------------------------------------
// 2.23 ConsumptiveActivity / CumulativeShop
// ---------------------------------------------------------------------------

fn activeConsumptiveActivityId(assets: *const Assets) i32 {
    for (assets.tables.consumptive_activity.items) |row| {
        if (row.Id > 0 and assets.tables.activity.getDataById(row.Id) != null) return row.Id;
    }
    for (assets.tables.consumptive_activity.items) |row| {
        if (row.Id > 0) return row.Id;
    }
    return 0;
}

fn consumptiveTaskSlice(assets: *const Assets, activity_id: i32) ?[]const Assets.DataTables.ConsumptiveTask {
    const acts = assets.tables.consumptive_activity.items;
    if (acts.len == 0) return null;
    var act_index: usize = 0;
    var found = false;
    for (acts, 0..) |row, idx| {
        if (row.Id == activity_id) {
            act_index = idx;
            found = true;
            break;
        }
    }
    if (!found) return null;
    const tasks = assets.tables.consumptive_task.items;
    if (tasks.len == 0) return tasks;
    const chunk = (tasks.len + acts.len - 1) / acts.len;
    if (chunk == 0) return null;
    const start = act_index * chunk;
    if (start >= tasks.len) return tasks[tasks.len..];
    const end = @min(start + chunk, tasks.len);
    return tasks[start..end];
}

const ConsumptiveTaskState = struct {
    required: i32,
    progress: i32,
    claimable: i32,
    claimed: bool,
    task_type: pb.ConsumptiveTaskType,
};

fn consumptiveTaskState(
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.ConsumptiveTask,
    points: i32,
) ConsumptiveTaskState {
    const required = @max(row.MaxFinishCount, 1);
    const claimed = simple_activity2.isClaimed(info, activity_id, group_consumptive_claimed, row.Id);
    const raw_points = @max(points, 0);
    const progress = if (claimed) required else @min(raw_points, required);
    const claimable: i32 = if (!claimed and raw_points >= required) 1 else 0;
    const task_type: pb.ConsumptiveTaskType = if (row.MaxFinishCount > 1) .Cycle else .Single;
    return .{
        .required = required,
        .progress = progress,
        .claimable = claimable,
        .claimed = claimed,
        .task_type = task_type,
    };
}

fn ym1FromState(row_id: i32, st: ConsumptiveTaskState) pb.ActPb_Ym1 {
    return .{
        .F1 = row_id,
        .F2 = @intFromEnum(st.task_type),
        .F3 = .{ .F1 = st.progress, .F2 = st.required },
        .F4 = .{ .F1 = st.progress, .F2 = st.claimable, .F3 = st.required },
    };
}

fn buildConsumptive(ctx: simple_activity2.BuildContext) !pb.CumulativeShopData {
    const info = loadBuildInfo(ctx);
    const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, group_consumptive_score, 0));
    var data: pb.CumulativeShopData = .{ .ActivityId = ctx.activity_id, .TotalScore = score };

    const row_opt = ctx.assets.tables.consumptive_activity.getDataById(ctx.activity_id);
    const item_id: i32 = if (row_opt) |row| row.ScoreItemId else 0;
    const points: i32 = if (ctx.inventory_comp) |inv|
        (if (item_id > 0) inv.info.normalItemCount(item_id) else 0)
    else
        0;

    if (consumptiveTaskSlice(ctx.assets, ctx.activity_id)) |tasks| {
        for (tasks) |row| {
            const st = consumptiveTaskState(info, ctx.activity_id, row, points);
            try data.TaskData.append(ctx.allocator, .{
                .Id = row.Id,
                .Type = st.task_type,
                .CumulativeShopTaskData = .{ .Current = st.progress, .TargetProgress = st.required },
                .CumulativeShopSubTaskData = .{
                    .CanGetReward = st.progress,
                    .ProgressCount = st.claimable,
                    .TotalProgressCount = st.required,
                },
            });
        }
    }
    return data;
}

pub fn buildConsumptiveVm1(ctx: simple_activity2.Ctx) !pb.ActPb_Vm1 {
    const activity_id = activeConsumptiveActivityId(ctx.assets);
    const info = loadCtxInfo(ctx);
    const score = clampI32(simple_activity2.getValue(info, activity_id, group_consumptive_score, 0));
    var vm: pb.ActPb_Vm1 = .{ .F2 = activity_id, .F4 = score };

    const row_opt = ctx.assets.tables.consumptive_activity.getDataById(activity_id);
    const item_id: i32 = if (row_opt) |row| row.ScoreItemId else 0;
    const points: i32 = if (item_id > 0) ctx.inventory_comp.info.normalItemCount(item_id) else 0;
    if (consumptiveTaskSlice(ctx.assets, activity_id)) |tasks| {
        for (tasks) |row| {
            const st = consumptiveTaskState(info, activity_id, row, points);
            try vm.F3.append(ctx.alloc.arena, ym1FromState(row.Id, st));
        }
    }
    return vm;
}

pub const ConsumptiveClaimResult = struct {
    code: pb.ErrorCode,
    entries: std.ArrayList(pb.ActPb_Ym1) = .empty,
};

pub fn claimConsumptiveTasks(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    task_ids: []const i32,
) !ConsumptiveClaimResult {
    const act_row = ctx.assets.tables.consumptive_activity.getDataById(activity_id) orelse {
        return .{ .code = .ErrConsumptiveActivityNotFound };
    };
    if (!activityExistsType(ctx.assets, activity_id, .ConsumptiveActivity)) {
        return .{ .code = .ErrConsumptiveActivityNotFound };
    }
    if (task_ids.len == 0) return .{ .code = .RequestParamError };

    var info = loadCtxInfo(ctx);
    const item_id = act_row.ScoreItemId;
    const points: i32 = if (item_id > 0) ctx.inventory_comp.info.normalItemCount(item_id) else 0;

    var seen: std.ArrayList(i32) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.consumptive_task.getDataById(task_id) orelse {
            return .{ .code = .ErrConsumptiveTaskNotFound };
        };
        const tasks = consumptiveTaskSlice(ctx.assets, activity_id) orelse {
            return .{ .code = .ErrConsumptiveTaskNotFound };
        };
        var owns = false;
        for (tasks) |candidate| {
            if (candidate.Id == task_id) {
                owns = true;
                break;
            }
        }
        if (!owns) return .{ .code = .ErrConsumptiveTaskNotFound };
        for (seen.items) |existing| {
            if (existing == task_id) return .{ .code = .ErrConsumptiveTaskRewarded };
        }
        if (simple_activity2.isClaimed(info, activity_id, group_consumptive_claimed, task_id)) {
            return .{ .code = .ErrConsumptiveTaskRewarded };
        }
        const required = @max(row.MaxFinishCount, 1);
        if (points < required) return .{ .code = .ErrConsumptiveTaskNotFinish };
        try seen.append(ctx.alloc.arena, task_id);
    }

    var total_score: i64 = simple_activity2.getValue(info, activity_id, group_consumptive_score, 0);
    for (seen.items) |task_id| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_consumptive_claimed, task_id, 1);
        if (ctx.assets.tables.consumptive_task.getDataById(task_id)) |row| {
            total_score += row.RewardScore;
        }
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_consumptive_score, 0, total_score);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError };
    }

    var result: ConsumptiveClaimResult = .{ .code = .Success };
    for (seen.items) |task_id| {
        const row = ctx.assets.tables.consumptive_task.getDataById(task_id) orelse continue;
        const st = consumptiveTaskState(info, activity_id, row, points);
        const entry = ym1FromState(row.Id, st);
        try result.entries.append(ctx.alloc.arena, entry);
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22181Notify{ .F5 = entry }) catch |err| {
            log.warn("failed to push consumptive task notify: {t}", .{err});
        };
    }
    const score_i32 = clampI32(total_score);
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22825Notify{ .F8 = score_i32 }) catch |err| {
        log.warn("failed to push consumptive score notify: {t}", .{err});
    };
    return result;
}

pub const ConsumptiveScoreResult = struct {
    code: pb.ErrorCode = .Success,
    score: i32 = 0,
};

pub fn syncConsumptiveScore(ctx: simple_activity2.Ctx, activity_id: i32) !ConsumptiveScoreResult {
    var result: ConsumptiveScoreResult = .{};
    if (ctx.assets.tables.consumptive_activity.getDataById(activity_id) == null or
        !activityExistsType(ctx.assets, activity_id, .ConsumptiveActivity))
    {
        result.code = .ErrConsumptiveActivityNotFound;
        return result;
    }
    const info = loadCtxInfo(ctx);
    result.score = clampI32(simple_activity2.getValue(info, activity_id, group_consumptive_score, 0));
    return result;
}

// ---------------------------------------------------------------------------
// 2.19 LongShanMainActivity
// ---------------------------------------------------------------------------

fn longShanStageUnlocked(cond: ?condition_eval.Ctx, open_condition_id: i32) bool {
    if (open_condition_id <= 0) return true;
    const c = cond orelse return false;
    return condition_eval.evaluateGroup(c, open_condition_id);
}

fn buildLongShanMainCore(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    cond: ?condition_eval.Ctx,
    now: i64,
) !pb.ActivityLongShanMain {
    var data: pb.ActivityLongShanMain = .{};
    const begin = now - day_seconds;
    const end = now + activity_window_seconds;

    for (assets.tables.long_shan_stage.items) |stage| {
        if (stage.ActivityId != activity_id) continue;
        const unlocked = longShanStageUnlocked(cond, stage.OpenConditionId);
        var stage_data: pb.LongShanMainData = .{
            .Id = stage.Id,
            .CanUnlock = unlocked,
            .BeginOpenTime = begin,
            .EndOpenTime = end,
        };
        for (assets.tables.long_shan_task.items) |task| {
            if (task.StageId != stage.Id) continue;
            const taken = simple_activity2.isClaimed(info, activity_id, group_longshan_claimed, task.TaskId);
            const finished = unlocked or taken;
            try stage_data.Tasks.append(allocator, .{
                .Id = task.TaskId,
                .Current = if (finished) 1 else 0,
                .Target = 1,
                .IsFinished = finished,
                .IsTaken = taken,
                .Unlock = unlocked,
            });
        }
        try data.StageData.append(allocator, stage_data);
    }
    for (assets.tables.long_shan_score_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (simple_activity2.isClaimed(info, activity_id, group_longshan_score_claimed, row.Id)) {
            try data.ScoreRewardedId.append(allocator, row.Id);
        }
    }
    return data;
}

fn buildLongShan(ctx: simple_activity2.BuildContext) !pb.ActivityLongShanMain {
    const info = loadBuildInfo(ctx);
    var cond_opt: ?condition_eval.Ctx = null;
    if (ctx.basic_comp) |basic| {
        cond_opt = simple_activity2.buildConditionCtx(
            ctx.assets,
            basic,
            ctx.inventory_comp,
            ctx.quest_comp,
            ctx.side_quest_comp,
            ctx.echo_comp,
        );
    }
    return buildLongShanMainCore(
        ctx.allocator,
        ctx.assets,
        info,
        ctx.activity_id,
        cond_opt,
        ctx.now,
    );
}

fn longShanStageInfosForCtx(ctx: simple_activity2.Ctx, activity_id: i32) !std.ArrayList(pb.ActPb_Sks) {
    const info = loadCtxInfo(ctx);
    const cond = ctx.conditionCtx();
    const now = simple_activity2.nowSeconds(ctx.io);
    const main = try buildLongShanMainCore(
        ctx.alloc.arena,
        ctx.assets,
        info,
        activity_id,
        cond,
        now,
    );
    var stages: std.ArrayList(pb.ActPb_Sks) = .empty;
    for (main.StageData.items) |stage| {
        var tasks: std.ArrayList(pb.ActPb_Eks) = .empty;
        for (stage.Tasks.items) |task| {
            try tasks.append(ctx.alloc.arena, .{
                .F1 = task.Id,
                .F2 = task.Current,
                .F3 = task.Target,
                .F4 = task.IsFinished,
                .F5 = task.IsTaken,
                .F6 = task.Unlock,
                .F7 = task.FinishConditions,
                .F8 = task.ConditionId,
                .F9 = task.ConditionGroupId,
                .F10 = task.UnlockConditionFinish,
            });
        }
        try stages.append(ctx.alloc.arena, .{
            .F1 = stage.Id,
            .F2 = tasks,
            .F3 = stage.CanUnlock,
            .F4 = stage.BeginOpenTime,
            .F5 = stage.EndOpenTime,
        });
    }
    return stages;
}

fn pushLongShanNotify(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const stages = longShanStageInfosForCtx(ctx, activity_id) catch |err| {
        log.warn("failed to build longshan notify for {d}: {t}", .{ activity_id, err });
        return;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act22723Notify{ .F8 = stages }) catch |err| {
        log.warn("failed to push longshan notify for {d}: {t}", .{ activity_id, err });
    };
}

pub fn claimLongShanTasks(ctx: simple_activity2.Ctx, task_ids: []const i32) !pb.ErrorCode {
    if (task_ids.len == 0) return .RequestParamError;
    const cond = ctx.conditionCtx();
    var info = loadCtxInfo(ctx);
    var seen: std.ArrayList(i32) = .empty;

    for (task_ids) |task_id| {
        const task = ctx.assets.tables.long_shan_task.getDataById(task_id) orelse return .ErrLongShanTaskNotFound;
        const stage = ctx.assets.tables.long_shan_stage.getDataById(task.StageId) orelse return .ErrLongShanTaskNotFound;
        if (stage.ActivityId <= 0 or ctx.assets.tables.activity.getDataById(stage.ActivityId) == null) {
            return .ErrLongShanActivityClosed;
        }
        for (seen.items) |existing| {
            if (existing == task_id) return .ErrLongShanTaskRewarded;
        }
        if (simple_activity2.isClaimed(info, stage.ActivityId, group_longshan_claimed, task_id)) {
            return .ErrLongShanTaskRewarded;
        }
        if (!longShanStageUnlocked(cond, stage.OpenConditionId)) return .ErrLongShanStageLocked;
        try seen.append(ctx.alloc.arena, task_id);
    }

    for (seen.items) |task_id| {
        const task = ctx.assets.tables.long_shan_task.getDataById(task_id) orelse continue;
        const stage = ctx.assets.tables.long_shan_stage.getDataById(task.StageId) orelse continue;
        info = try activity_progress.set(ctx.alloc.arena, info, stage.ActivityId, group_longshan_claimed, task_id, 1);
    }
    var affected: std.ArrayList(i32) = .empty;
    var items: std.ArrayList(activity_reward.ItemGrant) = .empty;
    for (seen.items) |task_id| {
        const task = ctx.assets.tables.long_shan_task.getDataById(task_id) orelse continue;
        const stage = ctx.assets.tables.long_shan_stage.getDataById(task.StageId) orelse continue;
        var present = false;
        for (affected.items) |act_id| {
            if (act_id == stage.ActivityId) {
                present = true;
                break;
            }
        }
        if (!present) try affected.append(ctx.alloc.arena, stage.ActivityId);

        var it = task.TaskReward.map.iterator();
        while (it.next()) |entry| {
            if (entry.key_ptr.* <= 0 or entry.value_ptr.* <= 0) continue;
            try items.append(ctx.alloc.arena, .{
                .id = entry.key_ptr.*,
                .count = entry.value_ptr.*,
            });
        }
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), items.items, &.{save}) catch |err| {
        log.err("failed to commit longshan task rewards: {t}", .{err});
        return .InternalError;
    };
    for (affected.items) |act_id| pushLongShanNotify(ctx, act_id);
    return .Success;
}

pub const LongShanScoreResult = struct {
    code: pb.ErrorCode,
    claimed_ids: std.ArrayList(i32) = .empty,
};

pub fn claimLongShanScoreRewards(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    reward_ids: []const i32,
) !LongShanScoreResult {
    if (!activityExistsType(ctx.assets, activity_id, .LongShanMainActivity)) {
        return .{ .code = .ErrLongShanScoreRewardActivity };
    }
    if (reward_ids.len == 0) return .{ .code = .RequestParamError };

    var info = loadCtxInfo(ctx);
    var seen: std.ArrayList(i32) = .empty;
    for (reward_ids) |rid| {
        const row = ctx.assets.tables.long_shan_score_reward.getDataById(rid) orelse {
            return .{ .code = .ErrLongShanScoreRewardConfig };
        };
        if (row.ActivityId != activity_id) return .{ .code = .ErrLongShanScoreRewardActivity };
        for (seen.items) |existing| {
            if (existing == rid) return .{ .code = .ErrLongShanScoreRewarded };
        }
        if (simple_activity2.isClaimed(info, activity_id, group_longshan_score_claimed, rid)) {
            return .{ .code = .ErrLongShanScoreRewarded };
        }
        const count: i32 = if (row.ItemId > 0) ctx.inventory_comp.info.normalItemCount(row.ItemId) else 0;
        if (count < row.Score) return .{ .code = .ErrLongShanScoreNotEnough };
        try seen.append(ctx.alloc.arena, rid);
    }

    for (seen.items) |rid| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_longshan_score_claimed, rid, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    var result: LongShanScoreResult = .{ .code = .Success };
    for (seen.items) |rid| {
        const row = ctx.assets.tables.long_shan_score_reward.getDataById(rid) orelse continue;
        if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
        try result.claimed_ids.append(ctx.alloc.arena, rid);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError };
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit longshan score reward: {t}", .{err});
        return .{ .code = .InternalError };
    };
    return result;
}

// ---------------------------------------------------------------------------
// 2.25 TrackMoonActivity (target / handbook / memory)
// ---------------------------------------------------------------------------

/// Finished TrackMoon entrust ids, the ledger CheckMoonEntrust reads. Mirrors
/// the delegation-done scan in `queryTrackMoonMemory` / the settle handler.
pub fn trackMoonEntrustDone(
    assets: *const Assets,
    info: ActivityProgressInfo,
    arena: std.mem.Allocator,
    canonical: i32,
) []const i32 {
    var done: std.ArrayList(i32) = .empty;
    for (assets.tables.track_moon_entrust.items) |row| {
        if (simple_activity2.isClaimed(info, canonical, group_trackmoon_delegation_done, row.Id)) {
            done.append(arena, row.Id) catch return done.items;
        }
    }
    return done.items;
}
pub fn trackMoonCanonicalId(assets: *const Assets) i32 {
    return findActivityIdByType(assets, .TrackMoonActivity, 101700001);
}

fn buildTrackMoon(ctx: simple_activity2.BuildContext) !pb.ActivityTaskData {
    const info = loadBuildInfo(ctx);
    const canonical = trackMoonCanonicalId(ctx.assets);
    // The panel must agree with the claim gate: an unclaimed target shows
    // Finish only when its ConditionGroup evaluates, else Running. The
    // previous "unclaimed means Finish" painted every button blue while the
    // claim answered ErrMoonActivityReward.
    var cond = simple_activity2.buildConditionCtx(
        ctx.assets,
        ctx.basic_comp orelse return error.MissingBasic,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
    cond.dungeon_comp = ctx.dungeon_comp;
    cond.building_info = if (moon_building.readInfo(ctx.allocator, ctx.fs, ctx.player_id)) |bld|
        blk: {
            const slot = ctx.allocator.create(BuildingInfo) catch break :blk null;
            slot.* = bld;
            break :blk slot;
        }
    else
        null;
    cond.moon_team_info = if (moon_team.readInfo(ctx.allocator, ctx.fs, ctx.player_id)) |team|
        blk: {
            const slot = ctx.allocator.create(MoonTeamInfo) catch break :blk null;
            slot.* = team;
            break :blk slot;
        }
    else
        null;
    cond.entrust_done = trackMoonEntrustDone(ctx.assets, info, ctx.allocator, canonical);
    cond.world_comp = blk: {
        const comp = PlayerWorldComponent.init(ctx.allocator, ctx.fs, ctx.player_id) catch break :blk null;
        const slot = ctx.allocator.create(PlayerWorldComponent) catch break :blk null;
        slot.* = comp;
        break :blk slot;
    };
    var data: pb.ActivityTaskData = .{};
    for (ctx.assets.tables.track_moon_target.items) |row| {
        const claimed = simple_activity2.isClaimed(info, canonical, group_trackmoon_target_claimed, row.Id);
        const done = if (claimed)
            true
        else if (trackMoonTargetConditionGroup(row)) |cg_id|
            condition_eval.evaluateGroup(cond, cg_id)
        else
            false;
        const status: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (done)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try data.ActivityTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (done) 1 else 0,
            .Target = 1,
            .Status = status,
        });
    }
    return data;
}

fn pushTrackMoonTargets(ctx: simple_activity2.Ctx) void {
    const info = loadCtxInfo(ctx);
    const canonical = trackMoonCanonicalId(ctx.assets);
    var list: std.ArrayList(pb.TrackMoonTarget) = .empty;
    var claimed_count: i32 = 0;
    for (ctx.assets.tables.track_moon_target.items) |row| {
        const claimed = simple_activity2.isClaimed(info, canonical, group_trackmoon_target_claimed, row.Id);
        if (claimed) claimed_count += 1;
        // Reflect the real condition group so a locked target shows as running
        // (progress 0/1) instead of Finish; the claim gate above uses the same
        // predicate, keeping the panel and the server in lockstep.
        const done = if (trackMoonTargetConditionGroup(row)) |cg_id|
            condition_eval.evaluateGroup(ctx.conditionCtx(), cg_id)
        else
            false;
        const status: pb.TrackMoonTargetState = if (claimed)
            .TrackMoonTargetTaken
        else if (done)
            .TrackMoonTargetFinish
        else
            .TrackMoonTargetRunning;
        list.append(ctx.alloc.arena, .{
            .Id = row.Id,
            .Current = if (claimed or done) 1 else 0,
            .Target = 1,
            .Status = status,
        }) catch |err| {
            log.warn("failed to build trackmoon target list: {t}", .{err});
            return;
        };
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.TrackMoonTargetUpdateNotify{ .TrackMoonTargets = list }) catch |err| {
        log.warn("failed to push trackmoon target notify: {t}", .{err});
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.MoonChasingTargetGetCountNotify{
        .TargetGetCount = claimed_count,
    }) catch |err| {
        log.warn("failed to push trackmoon target count notify: {t}", .{err});
    };
}

fn claimTrackMoonTargetCore(ctx: simple_activity2.Ctx, target_id: i32, require_activity: i32) !pb.ErrorCode {
    const row = ctx.assets.tables.track_moon_target.getDataById(target_id) orelse return .ErrMoonActivityReward;
    if (require_activity > 0 and !activityExistsType(ctx.assets, require_activity, .TrackMoonActivity)) {
        return .ErrMoonActivityOpen;
    }
    // TrackMoonTarget.TargetName is "ConditionGroup_<id>" and each row resolves
    // to a real ConditionGroup whose members are all IsClient=false, i.e.
    // server-owned. Every type those 53 groups use now has an evaluator
    // (quest state, item ownership, moon buildings, moon team level/attrs,
    // finished entrusts, popularity band, LevelPlayComplete), so the group is
    // the completion gate for both the claim and the panel status below.
    if (trackMoonTargetConditionGroup(row)) |cg_id| {
        if (!condition_eval.evaluateGroup(ctx.conditionCtx(), cg_id)) return .ErrMoonActivityReward;
    }
    const canonical = trackMoonCanonicalId(ctx.assets);
    var info = loadCtxInfo(ctx);
    if (simple_activity2.isClaimed(info, canonical, group_trackmoon_target_claimed, target_id)) {
        return .ErrMoonActivityReward;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, canonical, group_trackmoon_target_claimed, target_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.TargetReward > 0) row.TargetReward else 0, &.{save}) catch |err| {
        log.err("failed to commit trackmoon target reward: {t}", .{err});
        return .InternalError;
    };
    pushTrackMoonTargets(ctx);
    return .Success;
}

/// Parse "ConditionGroup_<id>_<free>" (TargetName) into the ConditionGroup id,
/// or null when the name is not in that form.
fn trackMoonTargetConditionGroup(row: Assets.DataTables.TrackMoonTarget) ?i32 {
    const name = row.TargetName;
    const prefix = "ConditionGroup_";
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    var idx: usize = prefix.len;
    var value: i64 = 0;
    var any = false;
    while (idx < name.len) : (idx += 1) {
        const c = name[idx];
        if (c < '0' or c > '9') break;
        any = true;
        value = value * 10 + @as(i64, c - '0');
        if (value > std.math.maxInt(i32)) return null;
    }
    if (!any) return null;
    return std.math.cast(i32, value);
}

pub fn claimTrackMoonTarget(ctx: simple_activity2.Ctx, target_id: i32) !pb.ErrorCode {
    return claimTrackMoonTargetCore(ctx, target_id, 0);
}

pub fn claimTrackMoonActivityTarget(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    target_id: i32,
) !pb.ErrorCode {
    return claimTrackMoonTargetCore(ctx, target_id, activity_id);
}

pub const TrackMoonHandbookResult = struct {
    claimed: std.ArrayList(i32) = .empty,
};

pub fn claimTrackMoonHandbook(
    ctx: simple_activity2.Ctx,
    reward_ids: []const i32,
) !TrackMoonHandbookResult {
    var result: TrackMoonHandbookResult = .{};
    if (reward_ids.len == 0) return result;
    const canonical = trackMoonCanonicalId(ctx.assets);
    var info = loadCtxInfo(ctx);
    var seen: std.ArrayList(i32) = .empty;

    for (reward_ids) |rid| {
        _ = ctx.assets.tables.track_moon_handbook_reward.getDataById(rid) orelse continue;
        var dup = false;
        for (seen.items) |existing| {
            if (existing == rid) {
                dup = true;
                break;
            }
        }
        if (dup) continue;
        if (simple_activity2.isClaimed(info, canonical, group_trackmoon_handbook_claimed, rid)) continue;
        try seen.append(ctx.alloc.arena, rid);
        info = try activity_progress.set(ctx.alloc.arena, info, canonical, group_trackmoon_handbook_claimed, rid, 1);
        try result.claimed.append(ctx.alloc.arena, rid);
    }
    if (seen.items.len == 0) return result;
    var drop_ids: std.ArrayList(i32) = .empty;
    for (seen.items) |rid| {
        const row = ctx.assets.tables.track_moon_handbook_reward.getDataById(rid) orelse continue;
        if (row.RewardInfo > 0) try drop_ids.append(ctx.alloc.arena, row.RewardInfo);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.claimed = .empty;
        return result;
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit trackmoon handbook reward: {t}", .{err});
        result.claimed = .empty;
        return result;
    };
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.MoonChasingTrackMoonHandbookRewardNotify{
        .Ids = result.claimed,
    }) catch |err| {
        log.warn("failed to push trackmoon handbook notify: {t}", .{err});
    };
    return result;
}

pub const TrackMoonMemoryResult = struct {
    code: pb.ErrorCode = .Success,
    memory_value: i32 = 0,
    handbook_claimed: i32 = 0,
    delegation_count: i32 = 0,
    delegation_done: i32 = 0,
};

pub fn queryTrackMoonMemory(ctx: simple_activity2.Ctx) TrackMoonMemoryResult {
    const canonical = trackMoonCanonicalId(ctx.assets);
    const info = loadCtxInfo(ctx);
    var result: TrackMoonMemoryResult = .{
        .code = .Success,
        .memory_value = clampI32(simple_activity2.getValue(info, canonical, group_trackmoon_memory, 0)),
    };
    for (ctx.assets.tables.track_moon_handbook_reward.items) |row| {
        if (simple_activity2.isClaimed(info, canonical, group_trackmoon_handbook_claimed, row.Id)) {
            result.handbook_claimed += 1;
        }
    }
    for (ctx.assets.tables.track_moon_entrust.items) |row| {
        if (simple_activity2.isClaimed(info, canonical, group_trackmoon_delegation_done, row.Id)) {
            result.delegation_done += 1;
        }
    }
    result.delegation_count = @intCast(ctx.assets.tables.track_moon_entrust.items.len);
    return result;
}

/// The three `e$s{F1=s5n, F2=D8n}` slots the memory panel shows (cases 7/8/9).
pub const TrackMoonMemoryRecords = struct {
    delegation: ?pb.ActPb_eDs = null,
    edit_team: ?pb.ActPb_eDs = null,
    trained_role: ?pb.ActPb_eDs = null,
};

pub fn trackMoonMemoryRecords(ctx: simple_activity2.Ctx) TrackMoonMemoryRecords {
    const canonical = trackMoonCanonicalId(ctx.assets);
    const info = loadCtxInfo(ctx);
    return .{
        .delegation = recordAt(info, canonical, group_trackmoon_memory_delegation),
        .edit_team = recordAt(info, canonical, group_trackmoon_memory_edit_team),
        .trained_role = recordAt(info, canonical, group_trackmoon_memory_trained_role),
    };
}

fn recordAt(info: ActivityProgressInfo, canonical: i32, group: i32) ?pb.ActPb_eDs {
    const id = simple_activity2.getValue(info, canonical, group, 0);
    const value = simple_activity2.getValue(info, canonical, group, 1);
    if (id == 0) return null;
    return .{ .F1 = clampI32(id), .F2 = clampI32(value) };
}

// ---------------------------------------------------------------------------
// 2.3 BlackCoastTheme
// ---------------------------------------------------------------------------

fn blackCoastProgressItemId(assets: *const Assets, activity_id: i32) i32 {
    if (assets.tables.black_coast_theme_config.getDataById(activity_id)) |cfg| {
        if (cfg.ItemId > 0) return cfg.ItemId;
    }
    return 24;
}

fn blackCoastStageTarget(assets: *const Assets, stage_id: i32, activity_id: i32) i32 {
    var stage_index: i32 = 0;
    for (assets.tables.black_coast_theme_stage_re.items) |stage| {
        if (stage.ActivityId != activity_id) continue;
        if (stage.Id <= stage_id) stage_index += 1;
    }
    var max_active: i32 = 0;
    for (assets.tables.black_coast_theme_reward_re.items) |row| {
        if (row.ActivityId == activity_id and row.Active > max_active) max_active = row.Active;
    }
    var target: i32 = @max(stage_index, 1) * 20;
    if (max_active > 0 and target > max_active) target = max_active;
    if (target <= 0) target = 20;
    return target;
}

fn buildBlackCoastDataCore(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    progress: i32,
) !pb.ActivityBlackCoastData {
    var data: pb.ActivityBlackCoastData = .{};
    for (assets.tables.black_coast_theme_stage_re.items) |stage| {
        if (stage.ActivityId != activity_id) continue;
        const target = blackCoastStageTarget(assets, stage.Id, activity_id);
        var stage_info: pb.BlackCoastThemeStageInfo = .{ .Id = stage.Id };
        for (assets.tables.black_coast_theme_task_re.items) |task| {
            if (task.StageId != stage.Id) continue;
            const claimed = simple_activity2.isClaimed(info, activity_id, group_blackcoast_task_claimed, task.TaskId);
            const finished = progress >= target;
            const status: pb.ActivityTaskState = if (claimed)
                .ActivityTaskTaken
            else if (finished)
                .ActivityTaskFinish
            else
                .ActivityTaskRunning;
            try stage_info.Tasks.append(allocator, .{
                .Id = task.TaskId,
                .Current = @min(@max(progress, 0), target),
                .Target = target,
                .Status = status,
            });
        }
        try data.StageData.append(allocator, stage_info);
    }
    for (assets.tables.black_coast_theme_reward_re.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (simple_activity2.isClaimed(info, activity_id, group_blackcoast_progress_claimed, row.Id)) {
            try data.RewardIds.append(allocator, row.Id);
        }
    }
    return data;
}

fn buildBlackCoast(ctx: simple_activity2.BuildContext) !pb.ActivityBlackCoastData {
    const info = loadBuildInfo(ctx);
    const item_id = blackCoastProgressItemId(ctx.assets, ctx.activity_id);
    const progress: i32 = if (ctx.inventory_comp) |inv| inv.info.normalItemCount(item_id) else 0;
    return buildBlackCoastDataCore(ctx.allocator, ctx.assets, info, ctx.activity_id, progress);
}

fn blackCoastProgressCtx(ctx: simple_activity2.Ctx, activity_id: i32) i32 {
    const item_id = blackCoastProgressItemId(ctx.assets, activity_id);
    if (item_id <= 0) return 0;
    return ctx.inventory_comp.info.normalItemCount(item_id);
}

fn pushBlackCoastStages(ctx: simple_activity2.Ctx, activity_id: i32) void {
    const info = loadCtxInfo(ctx);
    const progress = blackCoastProgressCtx(ctx, activity_id);
    const data = buildBlackCoastDataCore(ctx.alloc.arena, ctx.assets, info, activity_id, progress) catch |err| {
        log.warn("failed to build blackcoast stage data for {d}: {t}", .{ activity_id, err });
        return;
    };
    var list: std.ArrayList(pb.ActPb_Cw_) = .empty;
    for (data.StageData.items) |stage| {
        list.append(ctx.alloc.arena, .{ .F1 = stage.Id, .F2 = stage.Tasks }) catch |err| {
            log.warn("failed to build blackcoast notify list: {t}", .{err});
            return;
        };
    }
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.Act25531Notify{ .F10 = list }) catch |err| {
        log.warn("failed to push blackcoast notify for {d}: {t}", .{ activity_id, err });
    };
}

pub fn claimBlackCoastTask(ctx: simple_activity2.Ctx, task_id: i32) !pb.ErrorCode {
    const task = ctx.assets.tables.black_coast_theme_task_re.getDataById(task_id) orelse return .BctrewardNoTconfig;
    const stage = ctx.assets.tables.black_coast_theme_stage_re.getDataById(task.StageId) orelse return .BctrewardNoActivity;
    const activity_id = stage.ActivityId;
    if (activity_id <= 0 or !activityExistsType(ctx.assets, activity_id, .BlackCoastTheme)) {
        return .BctrewardNoOpenActivity;
    }
    var info = loadCtxInfo(ctx);
    if (simple_activity2.isClaimed(info, activity_id, group_blackcoast_task_claimed, task_id)) {
        return .BctrewardNoData;
    }
    const progress = blackCoastProgressCtx(ctx, activity_id);
    const target = blackCoastStageTarget(ctx.assets, stage.Id, activity_id);
    if (progress < target) return .BctrewardNoComplete;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_blackcoast_task_claimed, task_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (task.DropId > 0) task.DropId else 0, &.{save}) catch |err| {
        log.err("failed to commit blackcoast task reward: {t}", .{err});
        return .InternalError;
    };
    pushBlackCoastStages(ctx, activity_id);
    return .Success;
}

pub const BlackCoastRewardResult = struct {
    code: pb.ErrorCode,
    claimed_ids: std.ArrayList(i32) = .empty,
};

pub fn claimBlackCoastRewards(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    reward_ids: []const i32,
) !BlackCoastRewardResult {
    if (activity_id <= 0 or !activityExistsType(ctx.assets, activity_id, .BlackCoastTheme)) {
        return .{ .code = .BcarewardNoOpenActivity };
    }
    if (reward_ids.len == 0) return .{ .code = .RequestParamError };

    var info = loadCtxInfo(ctx);
    const progress = blackCoastProgressCtx(ctx, activity_id);
    var seen: std.ArrayList(i32) = .empty;
    for (reward_ids) |rid| {
        const row = ctx.assets.tables.black_coast_theme_reward_re.getDataById(rid) orelse {
            return .{ .code = .BcarewardNoRconfig };
        };
        if (row.ActivityId != activity_id) return .{ .code = .BcarewardDifferActivityId };
        for (seen.items) |existing| {
            if (existing == rid) return .{ .code = .BcarewardRepeatRewardId };
        }
        if (simple_activity2.isClaimed(info, activity_id, group_blackcoast_progress_claimed, rid)) {
            return .{ .code = .Bcarewarded };
        }
        if (progress < row.Active) return .{ .code = .BcarewardNoActive };
        try seen.append(ctx.alloc.arena, rid);
    }

    for (seen.items) |rid| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group_blackcoast_progress_claimed, rid, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    var result: BlackCoastRewardResult = .{ .code = .Success };
    for (seen.items) |rid| {
        const row = ctx.assets.tables.black_coast_theme_reward_re.getDataById(rid) orelse continue;
        if (row.DropId > 0) try drop_ids.append(ctx.alloc.arena, row.DropId);
        try result.claimed_ids.append(ctx.alloc.arena, rid);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        return .{ .code = .InternalError };
    };
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit blackcoast progress reward: {t}", .{err});
        return .{ .code = .InternalError };
    };
    pushBlackCoastStages(ctx, activity_id);
    return result;
}
