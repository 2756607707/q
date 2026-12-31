const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const FileSystem = common.FileSystem;
const activity_progress = @import("activity_progress.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const activity_reward = @import("activity_reward.zig");
const simple_activity2 = @import("simple_activity2.zig");
const item_txn = @import("item_txn.zig");
const file_util = @import("../../fs/file_util.zig");
const log_capture = @import("../../log_capture.zig");
const condition_eval = @import("condition_eval.zig");

const log = std.log.scoped(.activity_leftover_l1);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 4400-4499 (TowerDefence / TowerGuide / Artemis / InfrTheme).

// =====================================================================
// TowerDefence (ActivityType 19)
// =====================================================================

const grp_td_instance_score: i32 = 4402;
const grp_td_instance_pass_time: i32 = 4403;
const grp_td_instance_claimed: i32 = 4404;
const grp_td_score_claimed: i32 = 4405;
const grp_td_total_score: i32 = 4406;
const grp_td_show_name: i32 = 4407;

const grp_tg_claimed: i32 = 4410;
const grp_artemis_rewarded: i32 = 4412;
const grp_infr_task_claimed: i32 = 4414;

fn clampI32(v: i64) i32 {
    if (v > std.math.maxInt(i32)) return std.math.maxInt(i32);
    if (v < std.math.minInt(i32)) return std.math.minInt(i32);
    return @intCast(v);
}

pub fn buildTowerDefence(ctx: simple_activity2.BuildContext) !pb.TowerDefenseActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.TowerDefenseActivityInfo = .{};

    for (assets.tables.tower_defence_instance.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_instance_score, row.Id));
        const pass_time = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_instance_pass_time, row.Id));
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_td_instance_claimed, row.Id) > 0;
        const passed = score > 0 or claimed;
        try data.InstanceInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .Score = score,
            .Rewarded = claimed,
            .IsPassed = passed,
            .UnlockTime = ctx.now - 86400,
            .MaxScore = row.RewardScore,
            .PassTime = pass_time,
        });
    }

    // RewardedScoreIds carries the ids still claimable (the client removes one
    // from its cache when its claim succeeds).
    for (assets.tables.tower_defence_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.isClaimed(info, ctx.activity_id, grp_td_score_claimed, row.Id)) continue;
        try data.RewardedScoreIds.append(ctx.allocator, row.Id);
    }
    data.TotalScore = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_td_total_score, 0));
    data.ShowName = simple_activity2.getValue(info, ctx.activity_id, grp_td_show_name, 0) == 0;
    return data;
}

fn towerDefenceInstanceById(assets: *const Assets, activity_id: i32, inst_id: i32) ?Assets.DataTables.TowerDefenceInstance {
    for (assets.tables.tower_defence_instance.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.Id == inst_id) return row;
    }
    return null;
}

fn towerDefenceActivityOpen(assets: *const Assets, activity_id: i32) bool {
    const type_int = @intFromEnum(pb.ActivityType.TowerDefenceActivity);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.Id != activity_id) continue;
        return cfg.Type == type_int;
    }
    return false;
}

pub fn towerDefenceActivityId(assets: *const Assets, hint: i32) i32 {
    if (hint > 0 and towerDefenceActivityOpen(assets, hint)) return hint;
    const type_int = @intFromEnum(pb.ActivityType.TowerDefenceActivity);
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return hint;
}

// 18725 gzs {11 BVn ids} -> 15411 fzs {2 Q4n}
pub fn claimTowerDefenceScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = towerDefenceActivityId(ctx.assets, activity_id_hint);
    if (!towerDefenceActivityOpen(ctx.assets, activity_id)) return .ErrTowerDefenceActivityNotOpen;
    if (reward_ids.len == 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.TowerDefenceReward) = .empty;
    for (reward_ids) |reward_id| {
        const row = ctx.assets.tables.tower_defence_reward.getDataById(reward_id) orelse {
            return .ErrTowerDefenceScoreRewardNotEnough;
        };
        if (row.ActivityId != activity_id) return .ErrTowerDefenceScoreRewardNotEnough;
        for (rows.items) |existing| {
            if (existing.Id == row.Id) return .RequestParamError;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_td_score_claimed, row.Id)) {
            return .RequestParamError;
        }
        const total = clampI32(simple_activity2.getValue(info, activity_id, grp_td_total_score, 0));
        if (total < row.Score) return .ErrTowerDefenceScoreRewardNotEnough;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_score_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.RewardId > 0) try drop_ids.append(ctx.alloc.arena, row.RewardId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit tower_defence_score: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// 23941 mzs {11 BVn instanceIds} -> 20681 Czs {1 Q4n}
pub fn claimTowerDefenceInstance(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    instance_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = towerDefenceActivityId(ctx.assets, activity_id_hint);
    if (!towerDefenceActivityOpen(ctx.assets, activity_id)) return .ErrTowerDefenceActivityNotOpen;
    if (instance_ids.len == 0) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.TowerDefenceInstance) = .empty;
    for (instance_ids) |inst_id| {
        const row = towerDefenceInstanceById(ctx.assets, activity_id, inst_id) orelse {
            return .ErrTowerDefenceInstanceNotFound;
        };
        for (rows.items) |existing| {
            if (existing.Id == row.Id) return .RequestParamError;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_td_instance_claimed, row.Id)) {
            return .RequestParamError;
        }
        const score = clampI32(simple_activity2.getValue(info, activity_id, grp_td_instance_score, row.Id));
        if (score < row.RewardScore) return .ErrTowerDefenceInstScoreNotEnough;
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_instance_claimed, row.Id, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.RewardId > 0) try drop_ids.append(ctx.alloc.arena, row.RewardId);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit tower_defence_instance: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// 16285 anc {12 lnc show} -> 17528 hnc {8 Q4n}
pub fn setTowerDefenceShowName(ctx: simple_activity2.Ctx, show: bool) !pb.ErrorCode {
    const activity_id = towerDefenceActivityId(ctx.assets, 0);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_td_show_name, 0, if (show) 2 else 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// Rank entries: one OneTowerDefencePassInfo per cleared instance, carrying
// the player's best score. Best score is what the client ranks by.
fn towerDefenceSelfRankEntry(assets: *const Assets, activity_id: i32, info: ActivityProgressInfo, player_id: i32) ?pb.OneTowerDefencePassInfo {
    var best_id: i32 = 0;
    var best_score: i32 = 0;
    for (assets.tables.tower_defence_instance.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, activity_id, grp_td_instance_score, row.Id));
        if (score <= 0) continue;
        if (score > best_score or best_id == 0) {
            best_id = row.Id;
            best_score = score;
        }
    }
    if (best_id == 0) return null;
    return .{
        .ChallengeId = best_id,
        .IsSingle = true,
        .PassInfo = .{
            .PassTime = 0,
            .OwnerId = player_id,
            .Score = best_score,
            .PlayerPassInfo = .empty,
        },
    };
}

// 23544 RandList {Id challenge/activity id} -> 15681 {Friends, Self, ShowName}
pub fn towerDefenceSelfRank(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
) !std.ArrayList(pb.OneTowerDefencePassInfo) {
    var out: std.ArrayList(pb.OneTowerDefencePassInfo) = .empty;
    const activity_id = towerDefenceActivityId(ctx.assets, activity_id_hint);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (towerDefenceSelfRankEntry(ctx.assets, activity_id, info, ctx.player_id)) |entry| {
        try out.append(ctx.alloc.arena, entry);
    }
    return out;
}

pub const TowerDefenceRankList = struct {
    code: pb.ErrorCode = .Success,
    self_entries: std.ArrayList(pb.OneTowerDefencePassInfo) = .empty,
    friend_entries: std.ArrayList(pb.OneTowerDefencePassInfo) = .empty,
    show_name: bool = true,
};

pub fn towerDefenceRankList(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
) !TowerDefenceRankList {
    var result: TowerDefenceRankList = .{};
    result.self_entries = try towerDefenceSelfRank(ctx, activity_id_hint);
    const activity_id = towerDefenceActivityId(ctx.assets, activity_id_hint);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // Stored 2 = shown, 1 = hidden; 0 means "never set", which the client's own
    // ctor also treats as shown.
    result.show_name = simple_activity2.getValue(info, activity_id, grp_td_show_name, 0) != 1;
    return result;
}

pub const TowerDefenceQuit = struct { code: pb.ErrorCode = .Success, score: i32 = 0 };

// 27718 xZv {} -> 16362 BZv {7 Q4n, 14 SMs total score}
pub fn towerDefenceQuit(ctx: simple_activity2.Ctx) !TowerDefenceQuit {
    const activity_id = towerDefenceActivityId(ctx.assets, 0);
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return .{
        .code = .Success,
        .score = clampI32(simple_activity2.getValue(info, activity_id, grp_td_total_score, 0)),
    };
}

// =====================================================================
// TowerGuide (Type 3 / TowerGuideNew Type 21)
// =====================================================================

fn towerGuideActivityConfig(assets: *const Assets, hint: i32) ?*const Assets.DataTables.Activity {
    const t3 = @intFromEnum(pb.ActivityType.TowerGuide);
    const t21 = @intFromEnum(pb.ActivityType.TowerGuideNew);
    if (hint > 0) {
        for (assets.tables.activity.items) |*cfg| {
            if (cfg.Id != hint) continue;
            if (cfg.Type == t3 or cfg.Type == t21) return cfg;
            return null;
        }
        return null;
    }
    var best: ?*const Assets.DataTables.Activity = null;
    for (assets.tables.activity.items) |*cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type != t3 and cfg.Type != t21) continue;
        if (best == null or cfg.Id > best.?.Id) best = cfg;
    }
    return best;
}

// The client renders its own difficulty list; the server only reports which
// difficulties were already rewarded.
pub fn towerGuideRewarded(ctx: simple_activity2.Ctx, activity_id_hint: i32) !std.ArrayList(i32) {
    var out: std.ArrayList(i32) = .empty;
    const cfg = towerGuideActivityConfig(ctx.assets, activity_id_hint) orelse return out;
    if (cfg.PreConditionGroupId != 0 and !condition_eval.evaluateGroup(ctx.conditionCtx(), cfg.PreConditionGroupId)) return out;
    const activity_id = cfg.Id;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (ctx.assets.tables.tower_guide.items) |row| {
        if (simple_activity2.isClaimed(info, activity_id, grp_tg_claimed, row.Difficulty)) {
            try out.append(ctx.alloc.arena, row.Difficulty);
        }
    }
    return out;
}

// 16778 d0s {4 i8n difficulty} -> 22907 m0s {14 Q4n}
pub fn claimTowerGuide(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    difficulty: i32,
) !pb.ErrorCode {
    const cfg = towerGuideActivityConfig(ctx.assets, activity_id_hint) orelse return .ErrActivityNotOpenTip;
    if (cfg.PreConditionGroupId != 0 and !condition_eval.evaluateGroup(ctx.conditionCtx(), cfg.PreConditionGroupId)) {
        return .ErrActivityNotOpenTip;
    }
    const activity_id = cfg.Id;
    var row: ?Assets.DataTables.TowerGuide = null;
    for (ctx.assets.tables.tower_guide.items) |entry| {
        if (entry.Difficulty == difficulty) {
            row = entry;
            break;
        }
    }
    const guide = row orelse return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, grp_tg_claimed, difficulty)) {
        return .RequestParamError;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_tg_claimed, difficulty, 1);
    var grants: std.ArrayList(item_txn.Item) = .empty;
    var it = guide.RewardItem.map.iterator();
    while (it.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try grants.append(ctx.alloc.arena, .{ .id = item_id, .count = count });
    }
    const save = FileSystem.Save{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.player_id, ActivityProgressInfo.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, info),
    };
    const extra_saves = [_]FileSystem.Save{save};
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &.{},
        grants.items,
        extra_saves[0..],
    ) catch |err| {
        log_capture.err(.activity_leftover_l1, "tower guide reward save failed: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// =====================================================================
// Artemis (Type 73)
// =====================================================================

pub fn buildArtemis(ctx: simple_activity2.BuildContext) !pb.AdvertisingPageInfo {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.AdvertisingPageInfo = .{ .ActivityId = ctx.activity_id };
    var last_index: i32 = 0;
    for (ctx.assets.tables.artemis.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (row.Id > last_index) last_index = row.Id;
    }
    data.UnlockIndex = last_index;
    data.RewardedIndex = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_artemis_rewarded, 0));
    return data;
}

pub const ArtemisClaim = struct {
    code: pb.ErrorCode = .Success,
    rewarded_index: i32 = 0,
    unlock_index: i32 = 0,
};

// 26355 XEm {4 c5n index, 14 w6n activityId} -> 18649 YEm {12 fMs}
pub fn claimArtemis(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    index: i32,
) !ArtemisClaim {
    var result: ArtemisClaim = .{};
    var activity_id = activity_id_hint;
    if (activity_id <= 0) {
        const type_int = @intFromEnum(pb.ActivityType.ArtemisActivity);
        for (ctx.assets.tables.activity.items) |cfg| {
            if (cfg.HideActivity) continue;
            if (cfg.Type == type_int) {
                activity_id = cfg.Id;
                break;
            }
        }
    }
    var row: ?Assets.DataTables.Artemis = null;
    for (ctx.assets.tables.artemis.items) |entry| {
        if (entry.ActivityId != activity_id) continue;
        if (entry.Id == index) {
            row = entry;
            break;
        }
    }
    const artemis = row orelse {
        result.code = .RequestParamError;
        return result;
    };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const rewarded = clampI32(simple_activity2.getValue(info, activity_id, grp_artemis_rewarded, 0));
    if (index <= rewarded) {
        result.code = .RequestParamError;
        result.rewarded_index = rewarded;
        return result;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_artemis_rewarded, 0, index);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (artemis.DropId > 0) artemis.DropId else 0, &.{save}) catch |err| {
        log.err("failed to commit artemis: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    result.rewarded_index = index;
    result.unlock_index = index;
    return result;
}

// =====================================================================
// InfrTheme (Type 68 / InfrThemeV2 Type 92)
// =====================================================================

pub fn buildInfrTheme(ctx: simple_activity2.BuildContext) !pb.InfrThemeActivityPb {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (ctx.assets.tables.infr_activity_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.isClaimed(info, ctx.activity_id, grp_infr_task_claimed, row.TaskId);
        try tasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
        });
    }
    return .{ .ActivityTaskData = .{ .ActivityTasks = tasks } };
}

fn infrThemeActivityId(assets: *const Assets, hint: i32) i32 {
    const t68 = @intFromEnum(pb.ActivityType.InfrTheme);
    const t92 = @intFromEnum(pb.ActivityType.InfrThemeV2);
    if (hint > 0) {
        for (assets.tables.activity.items) |cfg| {
            if (cfg.Id != hint) continue;
            if (cfg.Type == t68 or cfg.Type == t92) return hint;
            break;
        }
    }
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == t68 or cfg.Type == t92) return cfg.Id;
    }
    return hint;
}

// Infr theme claims all take ActivityId either implicitly (single InfrTheme
// activity) or as the first request field; task ids come from the request.
pub fn claimInfrThemeTasks(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    if (task_ids.len == 0) return .RequestParamError;
    const activity_id = infrThemeActivityId(ctx.assets, activity_id_hint);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var rows: std.ArrayList(Assets.DataTables.InfrActivityTask) = .empty;
    for (task_ids) |task_id| {
        const row = ctx.assets.tables.infr_activity_task.getDataById(task_id) orelse {
            return .RequestParamError;
        };
        if (row.ActivityId != activity_id) return .RequestParamError;
        for (rows.items) |existing| {
            if (existing.TaskId == row.TaskId) return .RequestParamError;
        }
        if (simple_activity2.isClaimed(info, activity_id, grp_infr_task_claimed, row.TaskId)) {
            return .RequestParamError;
        }
        try rows.append(ctx.alloc.arena, row);
    }
    for (rows.items) |row| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_infr_task_claimed, row.TaskId, 1);
    }
    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        if (row.TaskReward > 0) try drop_ids.append(ctx.alloc.arena, row.TaskReward);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), drop_ids.items, &.{save}) catch |err| {
        log.err("failed to commit infr_theme: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

// =====================================================================
// builder dispatch
// =====================================================================

pub fn build(
    ctx: simple_activity2.BuildContext,
    activity_type: pb.ActivityType,
) !?DataField {
    switch (activity_type) {
        .TowerDefenceActivity => {
            const out: DataField = .{ .TowerDefenseActivityInfo = try buildTowerDefence(ctx) };
            return out;
        },
        .ArtemisActivity => {
            const out: DataField = .{ .AdvertisingPageInfo = try buildArtemis(ctx) };
            return out;
        },
        .InfrTheme => {
            const out: DataField = .{ .InfrThemeActivityPb = try buildInfrTheme(ctx) };
            return out;
        },
        else => return null,
    }
}
