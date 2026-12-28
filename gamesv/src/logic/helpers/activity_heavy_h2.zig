const std = @import("std");
const pb = @import("proto").pb;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const simple_activity2 = @import("simple_activity2.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const condition_eval = @import("condition_eval.zig");
const wallet = @import("wallet.zig");
const comp_util = @import("../component/comp_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");

const log = std.log.scoped(.activity_heavy_h2);
const DataField = @FieldType(pb.ActivityData, "Data");

// State groups 5100-5799: H2 Dango, H3 Trap/Kurotato/Floro, H4 Phantom/Survivors/Rhythm,
// H5 Spring/Pinball/RoverRogue, plus RiskHarvest/NewTowerClimbing.

fn clampI32(v: i64) i32 {
    if (v > std.math.maxInt(i32)) return std.math.maxInt(i32);
    if (v < std.math.minInt(i32)) return std.math.minInt(i32);
    return @intCast(v);
}

pub fn resolveActivityId(assets: *const Assets, hint: i32, activity_type: pb.ActivityType) i32 {
    const type_int = @intFromEnum(activity_type);
    if (hint > 0) {
        for (assets.tables.activity.items) |cfg| {
            if (cfg.Id == hint) {
                if (cfg.Type == type_int) return cfg.Id;
            }
        }
    }
    for (assets.tables.activity.items) |cfg| {
        if (cfg.HideActivity) continue;
        if (cfg.Type == type_int) return cfg.Id;
    }
    return 0;
}

// =====================================================================
// DangoMonopoly (ActivityType 47)
// =====================================================================

const grp_dm_board: i32 = 5101; // current board id at key 0
const grp_dm_grid: i32 = 5102; // current grid id at key 0
const grp_dm_dice: i32 = 5103; // total dice rolls at key 0
const grp_dm_task: i32 = 5104; // claimed task ids (key = task id)
const grp_dm_board_reward: i32 = 5105; // claimed board rewards (key = board id)
const grp_dm_grid_reward: i32 = 5106; // claimed grid reward (key = board id)
const grp_dm_property: i32 = 5107; // property ids acquired (key = property id)

fn dangoMonopolyCfg(assets: *const Assets, activity_id: i32) ?Assets.DataTables.DangoMonopoly {
    for (assets.tables.dango_monopoly.items) |row| {
        if (row.ActivityId == activity_id) return row;
    }
    return null;
}

pub fn buildDangoMonopoly(ctx: simple_activity2.BuildContext) !pb.ActivityDangoMonopolyData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityDangoMonopolyData = .{};
    const cfg = dangoMonopolyCfg(assets, ctx.activity_id) orelse return data;
    const cur_board = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_dm_board, 0));
    const cur_grid = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_dm_grid, 0));
    const dice_rolls = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_dm_dice, 0));
    data.CurrentBoardId = if (cur_board > 0) cur_board else firstBoardOfGroup(assets, cfg.BoardGroupId);
    data.CurrentGridId = cur_grid;
    data.RewardGridId = 0;
    data.UnlockTime = ctx.now - simple_activity2.day_seconds;

    for (assets.tables.dango_monopoly_board.items) |board| {
        if (board.BoardGroupId != cfg.BoardGroupId) continue;
        if (simple_activity2.getValue(info, ctx.activity_id, grp_dm_board_reward, board.BoardId) > 0) {
            try data.BoardRewards.append(ctx.allocator, board.BoardId);
        }
        const prop_ids: std.ArrayList(i32) = .empty;
        try data.BoardMap.append(ctx.allocator, .{
            .key = board.BoardId,
            .value = .{
                .PropertyIds = prop_ids,
                .RecordDiceRollTimes = if (board.BoardId == data.CurrentBoardId) dice_rolls else 0,
                .RecordTriggerMap = .empty,
            },
        });
    }

    for (assets.tables.dango_monopoly_task.items) |row| {
        if (row.TaskGroupId != cfg.TaskGroupId) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_dm_task, row.TaskId) > 0;
        try data.DangoTaskConfig.append(ctx.allocator, .{
            .TaskId = row.TaskId,
            .ActivityTaskState = if (claimed) .HasGet else .NotCompleted,
            .Progress = 1,
            .TargetProgress = 1,
        });
    }
    return data;
}

fn firstBoardOfGroup(assets: *const Assets, group_id: i32) i32 {
    for (assets.tables.dango_monopoly_board.items) |board| {
        if (board.BoardGroupId == group_id) return board.BoardId;
    }
    return 0;
}

pub fn claimDangoMonopolyTask(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_dm_task, task_id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_task, task_id, 1);
        grantDangoMonopolyTask(ctx, task_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

fn grantDangoMonopolyTask(ctx: simple_activity2.Ctx, task_id: i32) void {
    for (ctx.assets.tables.dango_monopoly_task.items) |row| {
        if (row.TaskId != task_id) continue;
        if (row.ItemId <= 0 or row.ItemNum <= 0) return;
        const grant = [_]activity_reward.ItemGrant{.{ .id = row.ItemId, .count = row.ItemNum }};
        _ = activity_reward.grantItems(ctx.reward(), &grant) catch |err| {
            log.err("dango monopoly task reward failed {d}x{d}: {t}", .{ row.ItemId, row.ItemNum, err });
        };
        return;
    }
}

pub fn claimDangoMonopolyBoardReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    board_id: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_dm_board_reward, board_id) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_board_reward, board_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    grantDangoMonopolyBoard(ctx, board_id);
    return .Success;
}

fn grantDangoMonopolyBoard(ctx: simple_activity2.Ctx, board_id: i32) void {
    for (ctx.assets.tables.dango_monopoly_board.items) |row| {
        if (row.BoardId != board_id) continue;
        if (row.ItemId <= 0 or row.ItemNum <= 0) return;
        const grant = [_]activity_reward.ItemGrant{.{ .id = row.ItemId, .count = row.ItemNum }};
        _ = activity_reward.grantItems(ctx.reward(), &grant) catch |err| {
            log.err("dango monopoly board reward failed {d}x{d}: {t}", .{ row.ItemId, row.ItemNum, err });
        };
        return;
    }
}

pub const DiceResult = struct {
    code: pb.ErrorCode,
    rolls: i32,
};

pub fn dangoMonopolyDice(ctx: simple_activity2.Ctx, activity_id_hint: i32) !DiceResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .rolls = 0 };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_dm_dice, 0, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .rolls = 0 };
    }
    return .{ .code = .Success, .rolls = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_dice, 0)) };
}

pub const NextBoardResult = struct {
    code: pb.ErrorCode,
    board_id: i32,
};

pub fn dangoMonopolyNextBoard(ctx: simple_activity2.Ctx, activity_id_hint: i32) !NextBoardResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .board_id = 0 };
    const cfg = dangoMonopolyCfg(ctx.assets, activity_id) orelse return .{ .code = .ErrActivityNotOpenTip, .board_id = 0 };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_board, 0));
    var next: i32 = 0;
    var seen = false;
    for (ctx.assets.tables.dango_monopoly_board.items) |board| {
        if (board.BoardGroupId != cfg.BoardGroupId) continue;
        if (seen and board.BoardId > cur) {
            next = board.BoardId;
            break;
        }
        if (board.BoardId == cur) seen = true;
    }
    if (next == 0) return .{ .code = .ErrActivityNotOpenTip, .board_id = cur };
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_board, 0, next);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_grid, 0, 0);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .board_id = next };
    }
    return .{ .code = .Success, .board_id = next };
}

pub fn dangoMonopolyClaimGrid(ctx: simple_activity2.Ctx, activity_id_hint: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const board = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_board, 0));
    if (simple_activity2.getValue(info, activity_id, grp_dm_grid_reward, board) > 0) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_grid_reward, board, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// DangoAbyss (ActivityType 44) - Abyss tables
// =====================================================================

const grp_ab_pass: i32 = 5121; // challenge passed (key = ChallengeId)
const grp_ab_reward: i32 = 5122; // reward claimed (key = reward id)
const grp_ab_role_level: i32 = 5123; // dango level (key = dango id)
const grp_ab_like: i32 = 5124; // like count at key 0

pub fn buildDangoAbyss(ctx: simple_activity2.BuildContext) !pb.DangoAbyssActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.DangoAbyssActivityData = .{};
    data.StartTime = ctx.now - simple_activity2.day_seconds;
    data.EndTime = std.math.maxInt(i64);
    data.LikeCount = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ab_like, 0));

    for (assets.tables.abyss_little_role.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const level = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ab_role_level, row.Id));
        try data.RoleList.append(ctx.allocator, .{ .Id = row.Id, .Level = level, .EquipItems = .empty });
    }
    for (assets.tables.abyss_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_ab_reward, row.Id) > 0;
        try data.AbyssRewardInfo.append(ctx.allocator, .{
            .Id = row.Id,
            .CanGetReward = !claimed,
            .CurrentProgress = 1,
            .TargetProgress = 1,
            .CanUnlock = true,
        });
    }
    for (assets.tables.abyss_inst.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_ab_pass, row.Id) > 0;
        try data.AbyssChallengeData.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .CanUnlock = true,
            .CanChallenge = true,
            .UnlockTime = ctx.now - simple_activity2.day_seconds,
            .ConditionFinishState = true,
            .MaxProgress = 0,
            .MinPassTime = 0,
            .IsPassed = passed,
        });
        try data.UnlockChallengeIdList.append(ctx.allocator, row.Id);
    }
    return data;
}

pub const LevelUpResult = struct {
    code: pb.ErrorCode,
    level: i32,
};

pub fn abyssDangoLevelUp(ctx: simple_activity2.Ctx, activity_id_hint: i32, dango_id: i32, delta: i32) !LevelUpResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .level = 0 };
    if (delta <= 0) return .{ .code = .RequestParamError, .level = 0 };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_role_level, dango_id));
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_role_level, dango_id, cur + delta);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .level = cur + delta };
    }
    return .{ .code = .Success, .level = cur + delta };
}

pub fn abyssClaimReward(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_ab_reward, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.abyss_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_reward, reward_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        activity_reward.grantDropOrLog(ctx.reward(), pending_drop, "abyss_reward");
    }
    return .Success;
}

pub fn abyssPutPlugin(ctx: simple_activity2.Ctx, activity_id_hint: i32, dango_id: i32, item_id: i32) !pb.ErrorCode {
    _ = dango_id;
    _ = item_id;
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    return .Success;
}

// =====================================================================
// DangoBrawl (ActivityType 113)
// =====================================================================

const grp_db_challenge: i32 = 5141; // passed challenge (key = ChallengeId)
const grp_db_task: i32 = 5142; // claimed reward ids
const grp_db_score: i32 = 5143; // claimed score reward ids
const grp_db_role: i32 = 5144; // unlocked role ids
const grp_db_save: i32 = 5145; // saved match challenge id at key 0

pub fn buildDangoBrawl(ctx: simple_activity2.BuildContext) !pb.DangoBrawlActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.DangoBrawlActivityInfo = .{};
    const activity_id = ctx.activity_id;

    for (assets.tables.dango_brawl_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        data.LimitCoinCost = row.LimitCoinMax;
        for (row.DefaultUnlockRoleId) |role_id| {
            try data.UnlockedRoleIds.append(ctx.allocator, role_id);
        }
        break;
    }
    for (assets.tables.dango_brawl_role.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (simple_activity2.getValue(info, activity_id, grp_db_role, row.Id) > 0) {
            try data.UnlockedRoleIds.append(ctx.allocator, row.Id);
        }
    }
    for (assets.tables.dango_brawl_challenge.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const passed = simple_activity2.getValue(info, activity_id, grp_db_challenge, row.Id) > 0;
        try data.ChallengeInfos.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .State = if (passed) .Passed else .Unlocked,
            .RetryCount = 0,
        });
    }
    for (assets.tables.dango_brawl_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.getValue(info, activity_id, grp_db_task, row.Id) > 0;
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    for (assets.tables.dango_brawl_score_reward.items) |row| {
        if (row.Activity != activity_id) continue;
        if (simple_activity2.getValue(info, activity_id, grp_db_score, row.Id) > 0) {
            try data.RewardScoreIds.append(ctx.allocator, row.Id);
        }
    }
    const save = clampI32(simple_activity2.getValue(info, activity_id, grp_db_save, 0));
    if (save > 0) {
        data.SaveMatchBrief = .{ .ChallengeId = save, .RoundNum = 0, .RoleId = 0 };
    }
    return data;
}

pub fn dangoBrawlClaimTask(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_db_task, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.dango_brawl_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_task, reward_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        activity_reward.grantDropOrLog(ctx.reward(), pending_drop, "dango_brawl_task");
    }
    return .Success;
}

pub fn dangoBrawlClaimScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_db_score, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.dango_brawl_score_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_score, reward_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        activity_reward.grantDropOrLog(ctx.reward(), pending_drop, "dango_brawl_score");
    }
    return .Success;
}

pub fn dangoBrawlFightOver(ctx: simple_activity2.Ctx, activity_id_hint: i32, win: bool) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (!win) return .Success;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_db_save, 0));
    if (cur > 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_challenge, cur, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_save, 0, 0);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// RiskHarvest (ActivityType 23)
// =====================================================================

const grp_rh_score: i32 = 5161; // best score (key = inst id)
const grp_rh_reward: i32 = 5162; // reward taken (key = inst id)
const grp_rh_buff: i32 = 5163; // unlocked buff group ids
// Doc item 13: RiskHarvestBuffReward.json ships 0 rows, so the four-tier
// score ladder (1000/2000/3000/4000) is synthesised here. Each tier pays
// 星声 x80 + 贝币 x30000 + 高级密音筒 x2 (320 星声 in total).
const grp_rh_buff_reward: i32 = 5164;
const rh_buff_reward_tiers = [_]i32{ 1000, 2000, 3000, 4000 };
const rh_buff_reward_star_item: i32 = 3;
const rh_buff_reward_star_count: i32 = 80;
const rh_buff_reward_coin_item: i32 = 2;
const rh_buff_reward_coin_count: i32 = 30_000;
const rh_buff_reward_seal_item: i32 = 36000003; // 高级密音筒
const rh_buff_reward_seal_count: i32 = 2;

pub fn riskHarvestBuffRewardTiers() []const i32 {
    return &rh_buff_reward_tiers;
}

pub fn riskHarvestBuffRewardItems(tier_index: usize, out: *[3]activity_reward.ItemGrant) bool {
    if (tier_index >= rh_buff_reward_tiers.len) return false;
    out[0] = .{ .id = rh_buff_reward_star_item, .count = rh_buff_reward_star_count };
    out[1] = .{ .id = rh_buff_reward_coin_item, .count = rh_buff_reward_coin_count };
    out[2] = .{ .id = rh_buff_reward_seal_item, .count = rh_buff_reward_seal_count };
    return true;
}

/// Claims a synthesised buff-reward tier once the player's best score across
/// every RiskHarvest instance reaches the tier's threshold.
pub fn riskHarvestClaimBuffReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    tier_need_score: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RiskHarvest);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const tier_index = blk: {
        for (rh_buff_reward_tiers, 0..) |score, index| {
            if (score == tier_need_score) break :blk index;
        }
        return .RequestParamError;
    };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.isClaimed(info, activity_id, grp_rh_buff_reward, tier_need_score)) {
        return .ErrRiskHarvestBuffRewarded;
    }
    var best_score: i32 = 0;
    for (ctx.assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, row.Id));
        if (score > best_score) best_score = score;
    }
    if (best_score < tier_need_score) return .ErrRiskHarvestScoreNotEnough;

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_buff_reward, tier_need_score, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    var grants: [3]activity_reward.ItemGrant = undefined;
    if (riskHarvestBuffRewardItems(tier_index, &grants)) {
        _ = activity_reward.grantItems(ctx.reward(), &grants) catch |err| {
            log.warn("failed to grant risk harvester buff reward tier {d}: {t}", .{ tier_need_score, err });
        };
    }
    return .Success;
}


pub fn buildRiskHarvest(ctx: simple_activity2.BuildContext) !pb.RiskHarvestActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.RiskHarvestActivityData = .{};
    for (assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_rh_score, row.Id));
        const rewarded = simple_activity2.getValue(info, ctx.activity_id, grp_rh_reward, row.Id) > 0;
        try data.InstInfos.append(ctx.allocator, .{
            .Id = row.Id,
            .UnlockTime = ctx.now - simple_activity2.day_seconds,
            .IsUnlock = true,
            .Score = score,
            .Rewarded = rewarded,
            .IsFinished = score >= row.RewardScore,
            .StarRewardInfos = .empty,
        });
        if (rewarded) try data.RewardedScores.append(ctx.allocator, row.Id);
    }
    // The buff-reward ladder is synthesised (RiskHarvestBuffReward.json is
    // empty): report each claimed tier plus every tier the score qualifies.
    for (rh_buff_reward_tiers) |tier_score| {
        if (simple_activity2.isClaimed(info, ctx.activity_id, grp_rh_buff_reward, tier_score)) {
            try data.RewardedBuffGroups.append(ctx.allocator, tier_score);
        }
    }
    return data;
}

pub fn riskHarvestClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, inst_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RiskHarvest);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (inst_ids) |inst_id| {
        if (simple_activity2.getValue(info, activity_id, grp_rh_reward, inst_id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.risk_harvest_inst.items) |row| {
            if (row.Id != inst_id) continue;
            drop_id = row.Reward;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_reward, inst_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        activity_reward.grantDropOrLog(ctx.reward(), pending_drop, "risk_harvest");
    }
    return .Success;
}

pub fn riskHarvestSetScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    inst_id: i32,
    score: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RiskHarvest);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, inst_id));
    if (score <= cur) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_score, inst_id, score);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// NewTowerClimbing (ActivityType 77)
// =====================================================================

const grp_nt_cycle: i32 = 5181;
const grp_nt_season: i32 = 5184;
const grp_nt_score: i32 = 5182;
const grp_nt_task: i32 = 5183;

pub fn buildNewTowerClimbing(ctx: simple_activity2.BuildContext) !pb.NewTowerClimbingActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.NewTowerClimbingActivityData = .{};
    data.CycleBeginTime = ctx.now - 7 * simple_activity2.day_seconds;
    data.CycleCloseTime = ctx.now + 7 * simple_activity2.day_seconds;
    data.SeasonBeginTime = ctx.now - simple_activity2.day_seconds;
    data.SeasonCloseTime = ctx.now + 30 * simple_activity2.day_seconds;
    const param = newTowerParam(assets, ctx.activity_id);
    if (param) |p| {
        data.CycleId = p.CycleId;
        data.SeasonId = p.SeasonId;
    }
    for (assets.tables.new_tower_level.items) |row| {
        if (param) |p| {
            if (p.CycleId != 0 and row.Param != p.CycleId) continue;
        }
        const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_nt_score, row.Id));
        try data.Records.append(ctx.allocator, .{
            .LevelId = row.Id,
            .WaveConfigIds = .empty,
            .NextMonsterInfoPreview = null,
            .TeamChallengeInfos = .empty,
            .Score = score,
            .IsUnlock = true,
            .RoleEnergyDict = .empty,
            .HistoryScore = score,
        });
        if (score > 0) {
            try data.ScoreTasks.append(ctx.allocator, row.Id);
        }
    }
    for (assets.tables.new_tower_score_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_nt_task, row.Id) > 0;
        try data.ActivityTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    for (assets.tables.new_tower_season_award.items) |row| {
        if (data.SeasonId != 0 and row.SeasonId != data.SeasonId) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_nt_season, row.Id) > 0;
        try data.SeasonTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    return data;
}

fn newTowerParam(assets: *const Assets, activity_id: i32) ?Assets.DataTables.NewTowerParam {
    for (assets.tables.new_tower_param.items) |row| {
        if (row.ActivityId == activity_id) return row;
    }
    if (assets.tables.new_tower_param.items.len > 0) return assets.tables.new_tower_param.items[0];
    return null;
}

pub fn newTowerClaimTask(ctx: simple_activity2.Ctx, activity_id_hint: i32, task_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .NewTowerClimbing);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_nt_task, task_id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_task, task_id, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn newTowerSetScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    level_id: i32,
    score: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .NewTowerClimbing);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_score, level_id));
    if (score <= cur) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_score, level_id, score);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}


// =====================================================================
// PhantomBattle (ActivityType 52)
// =====================================================================

const grp_pf_task: i32 = 5401; // claimed phantom arena task ids
const grp_pf_badge: i32 = 5402; // claimed badge rewards
const grp_pf_card: i32 = 5403; // claimed card rewards
const grp_pf_master: i32 = 5404; // master level rewards taken

pub fn buildPhantomBattle(ctx: simple_activity2.BuildContext) !pb.PhantomArenaActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.PhantomArenaActivityData = .{};
    data.TimeLimitShopEndTime = ctx.now + 30 * simple_activity2.day_seconds;

    for (assets.tables.phantom_battle_gym.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.PhantomArenaChallengeInfoList.append(ctx.allocator, .{
            .ChallengeInfoId = row.Id,
            .IsUnlock = true,
            .CanReChallenge = false,
            .LastCardRoleId = 0,
            .LastCardGroupIndex = 0,
            .FinishConditions = .empty,
            .IsUncover = true,
            .IsShow = true,
        });
    }
    for (assets.tables.phantom_battle_master_level.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        var master: pb.PhantomArenaMasterInfo = .{
            .MasterLevel = 1,
            .MasterExp = 0,
            .RewardTaken = .empty,
            .MasterWeeklyExp = 0,
            .LastUsedDeckServerId = 0,
            .LastUsedCardRoleId = 0,
        };
        for (assets.tables.phantom_battle_master_level.items) |level_row| {
            if (level_row.ActivityId != ctx.activity_id) continue;
            if (simple_activity2.getValue(info, ctx.activity_id, grp_pf_master, level_row.Id) > 0) {
                try master.RewardTaken.append(ctx.allocator, level_row.Id);
            }
        }
        data.PhantomArenaMasterInfo = master;
        break;
    }
    for (assets.tables.phantom_battle_card.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.CardList.append(ctx.allocator, .{
            .CardId = row.Id,
            .IsUnlock = true,
            .IsCardOutlookUnlock = false,
        });
    }
    for (assets.tables.phantom_battle_badge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.BadgeInfo.append(ctx.allocator, .{
            .BadgeId = row.Id,
            .IsUnlock = true,
        });
    }
    for (assets.tables.phantom_battle_badge_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_badge, row.Id) > 0;
        try data.BadgeReward.append(ctx.allocator, .{
            .BadgeRewardId = row.Id,
            .NeedCount = 0,
            .IsTaken = claimed,
        });
    }
    for (assets.tables.phantom_battle_card_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_card, row.Id) > 0;
        try data.CardReward.append(ctx.allocator, .{
            .CardId = row.Id,
            .NeedCount = 0,
            .IsTaken = claimed,
        });
    }
    for (assets.tables.phantom_battle_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_task, row.TaskId) > 0;
        try data.ActivityTasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    return data;
}

pub fn phantomBattleClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, kind: enum { task, badge, card }, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .PhantomBattle);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    const group: i32 = switch (kind) {
        .task => grp_pf_task,
        .badge => grp_pf_badge,
        .card => grp_pf_card,
    };
    for (ids) |id| {
        var drop_id: i32 = 0;
        switch (kind) {
            .task => for (ctx.assets.tables.phantom_battle_task.items) |row| {
                if (row.TaskId != id) continue;
                drop_id = row.NormalDropId;
                break;
            },
            .badge => for (ctx.assets.tables.phantom_battle_badge_reward.items) |row| {
                if (row.Id != id) continue;
                drop_id = row.DropId;
                break;
            },
            .card => for (ctx.assets.tables.phantom_battle_card_reward.items) |row| {
                if (row.Id != id) continue;
                drop_id = row.DropId;
                break;
            },
        }
        if (simple_activity2.getValue(info, activity_id, group, id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "phantom_battle");
    }
    return .Success;
}

fn grantDropLocal(ctx: simple_activity2.Ctx, drop_id: i32, tag: []const u8) void {
    if (drop_id <= 0) return;
    activity_reward.grantDropOrLog(ctx.reward(), drop_id, tag);
}

pub fn phantomBattleClaimMasterLevel(ctx: simple_activity2.Ctx, activity_id_hint: i32, level_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .PhantomBattle);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (level_ids) |level_id| {
        var drop_id: i32 = 0;
        for (ctx.assets.tables.phantom_battle_master_level.items) |row| {
            if (row.Id != level_id) continue;
            drop_id = row.UnlockDropId;
            break;
        }
        if (simple_activity2.getValue(info, activity_id, grp_pf_master, level_id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pf_master, level_id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "phantom_battle_master_level");
    }
    return .Success;
}


// =====================================================================
// CircumFluence (ActivityType 18) - reuse CircumFluenceTask table
// =====================================================================

const grp_cf_task: i32 = 5501;
const grp_cf_score: i32 = 5502;

pub fn buildCircumFluence(ctx: simple_activity2.BuildContext) !pb.CircumFluenceTaskData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.CircumFluenceTaskData = .{};
    data.NowOpen = true;
    data.EndTime = ctx.now + 14 * simple_activity2.day_seconds;
    data.NextRefreshTime = ctx.now + simple_activity2.day_seconds;
    for (assets.tables.circum_fluence_task.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_cf_task, row.Id) > 0;
        try data.ActivityTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    return data;
}

pub fn circumFluenceClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .H5CircumFluence);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_cf_task, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.circum_fluence_task.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.TargetReward;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_cf_task, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "circum_fluence");
    }
    return .Success;
}

// =====================================================================
// SolarSchool (ActivityType 117)
// =====================================================================

const grp_ss_task: i32 = 5521;

pub fn buildSolarSchool(ctx: simple_activity2.BuildContext) !pb.SolarSchoolActivityPb {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.SolarSchoolActivityPb = .{};
    var last_type: i32 = -1;
    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (assets.tables.solar_school_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (last_type >= 0 and row.TaskType != last_type) {
            try data.TaskType.append(ctx.allocator, .{ .TaskType = last_type, .Task = tasks });
            tasks = .empty;
        }
        last_type = row.TaskType;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_ss_task, row.Id) > 0;
        try tasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ConditionTaskTaken else .ConditionTaskFinish,
        });
    }
    if (last_type >= 0) {
        try data.TaskType.append(ctx.allocator, .{ .TaskType = last_type, .Task = tasks });
    }
    data.GalleryEntryUnlocked = false;
    data.LimitTaskProgressRewarded = false;
    return data;
}

pub fn solarSchoolClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .SolarSchool);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_ss_task, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.solar_school_task.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ss_task, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "solar_school");
    }
    return .Success;
}

// =====================================================================
// Regress (ActivityType 50) - returner player activity
// =====================================================================

const grp_rg_task: i32 = 5541;
const grp_rg_sign: i32 = 5542;
const grp_rg_double: i32 = 5543;
const grp_rg_question: i32 = 5544;

// Regress battle-pass score is INVENTORY ITEM 20, not a private activity slot:
// the client reads it as `InventoryModel.GetCommonItemCount(20)` in
// `GetCurLevelProgressData`, and derives the level from it. Any other storage
// would leave the panel showing level 0 forever.
const regress_bp_score_item: i32 = 20;

/// Level for a score, matching the client exactly:
/// `ActivityRegressData.GetLevelByScore` walks the player's Grade ladder
/// (`GetRegressBonusRewardConfigList(grade)`, sorted ascending by NeedScore)
/// and counts the rows the score reaches. The shipped table holds TWO grades
/// (grade 1 starts at NeedScore 100, grade 2 at 50), so ignoring Grade would
/// report a level from the wrong ladder.
pub fn regressBpLevel(assets: *const Assets, grade: i32, score: i32) i32 {
    var level: i32 = 0;
    var last_need: i32 = 0;
    // The ladder is ascending within a grade; walk it in NeedScore order.
    while (true) {
        var next_need: i32 = std.math.maxInt(i32);
        for (assets.tables.regress_bonus_reward.items) |row| {
            if (row.Grade != grade) continue;
            if (row.NeedScore <= last_need) continue;
            if (row.NeedScore < next_need) next_need = row.NeedScore;
        }
        if (next_need == std.math.maxInt(i32)) break;
        if (score < next_need) break;
        level += 1;
        last_need = next_need;
    }
    return level;
}

/// Score at which the player sits exactly on `level` (the last ladder step
/// reached). Reading it back through regressBpLevel gives the same level.
pub fn regressScoreForLevel(assets: *const Assets, grade: i32, level: i32) i32 {
    var best: i32 = 0;
    var last_need: i32 = 0;
    var reached: i32 = 0;
    while (true) {
        var next_need: i32 = std.math.maxInt(i32);
        for (assets.tables.regress_bonus_reward.items) |row| {
            if (row.Grade != grade) continue;
            if (row.NeedScore <= last_need) continue;
            if (row.NeedScore < next_need) next_need = row.NeedScore;
        }
        if (next_need == std.math.maxInt(i32)) break;
        last_need = next_need;
        reached += 1;
        if (reached <= level) best = next_need;
    }
    return best;
}

pub fn regressBpMaxLevel(assets: *const Assets, grade: i32) i32 {
    var n: i32 = 0;
    for (assets.tables.regress_bonus_reward.items) |row| {
        if (row.Grade != grade) continue;
        if (row.NeedScore <= 0) continue;
        n += 1;
    }
    return n;
}

pub fn buildRegress(ctx: simple_activity2.BuildContext) !pb.ActivityRegressData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.ActivityRegressData = .{};
    data.EndTime = ctx.now + 30 * simple_activity2.day_seconds;
    data.RefreshTime = ctx.now + simple_activity2.day_seconds;
    data.Grade = 1;

    for (assets.tables.regress_quest.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rg_task, row.Id) > 0;
        try data.TaskProgressReward.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = 1,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
            .PreItemMap = .empty,
        });
    }
    for (assets.tables.regress_sign_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rg_sign, row.Id) > 0;
        try data.ClaimedReward.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (claimed) 1 else 0,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskRunning,
            .PreItemMap = .empty,
        });
    }
    for (assets.tables.regress_double_drop.items) |row| {
        if (row.Grade != data.Grade) continue;
        data.BossDoubleDropUnlock = row.BossUnLock != 0;
        data.WeekDoubleDropUnlock = row.WeekUnLock != 0;
        data.BossDoubleDropCount = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_rg_double, row.Id));
        break;
    }
    for (assets.tables.regress_investigation.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_rg_question, row.Id) > 0;
        try data.Questionnaire.append(ctx.allocator, row.Id);
        try data.QuestionaireRewardState.append(ctx.allocator, .{
            .Id = row.Id,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskFinish,
        });
    }
    for (assets.tables.regress_trial_role.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        try data.RoleInfo.append(ctx.allocator, .{ .TrialRoleId = row.Id, .WorldLv = 1 });
    }
    // The pick is a RegressTrialRole slot id (group_support_cur_role); the row
    // actually in effect is whichever TrialRoleInfo row regressPickTrialRole
    // stored under group_trial_active for that slot's group.
    const picked = clampI32(simple_activity2.getValue(info, ctx.activity_id, simple_activity2.group_support_cur_role, ctx.activity_id));
    if (picked > 0) {
        if (assets.tables.regress_trial_role.getDataById(picked)) |slot| {
            const stored = simple_activity2.getValue(info, ctx.activity_id, simple_activity2.group_trial_active, slot.TrialRoleGroupId);
            if (stored > 0) {
                if (assets.tables.trial_role_info.getDataById(@intCast(stored))) |row| {
                    if (row.GroupId == slot.TrialRoleGroupId) {
                        data.CurUseTrialRoleId = picked;
                        data.CurUseRoleInfo = try simple_activity2.buildTrialRoleInfo(ctx.allocator, row);
                    }
                }
            }
        }
    }
    data.DisposableReward = false;
    data.PayRewardUnlock = false;
    return data;
}

pub const RegressTrialPick = struct {
    code: pb.ErrorCode,
    role_id: i32 = 0,
    role_info: ?pb.RoleInfo = null,
};

/// Highest TrialRoleInfo row of `group_id` whose WorldLevel does not exceed the
/// player's origin world level (lowest Id wins a tie). The shipped Regress
/// groups carry one row per world level 1..7, so an unclamped pick would hand
/// the player a level-90 stand-in at world level 1. If every row of the group
/// is above the player's level the LOWEST row is still returned rather than
/// null: a group that ships no row at the player's level must not make the
/// slot permanently unpickable.
pub fn regressTrialRowFor(assets: *const Assets, group_id: i32, origin_world_level: i32) ?Assets.DataTables.TrialRoleInfo {
    var chosen: ?Assets.DataTables.TrialRoleInfo = null;
    var lowest: ?Assets.DataTables.TrialRoleInfo = null;
    for (assets.tables.trial_role_info.items) |row| {
        if (row.GroupId != group_id) continue;
        if (lowest) |l| {
            if (row.WorldLevel < l.WorldLevel or (row.WorldLevel == l.WorldLevel and row.Id < l.Id)) lowest = row;
        } else lowest = row;
        if (row.WorldLevel > origin_world_level) continue;
        if (chosen) |cur| {
            if (row.WorldLevel < cur.WorldLevel or (row.WorldLevel == cur.WorldLevel and row.Id < cur.Id)) continue;
        }
        chosen = row;
    }
    return chosen orelse lowest;
}

/// 27245 RegressSetCurUseTrialRole.  Picking a trial role has to answer with
/// the actual RoleInfo: the client's callback feeds it to
/// `TrialRoleModel.SetCurUseTrialRole(role_id, role_info)`, which only stores
/// the role when that argument is present.  A code-only reply leaves the
/// formation panel on the previous pick.
pub fn regressPickTrialRole(ctx: simple_activity2.Ctx, activity_id_hint: i32, role_id: i32) !RegressTrialPick {
    const assets = ctx.assets;
    const group_row = assets.tables.regress_trial_role.getDataById(role_id) orelse {
        return .{ .code = .ErrActivityNotOpenTip };
    };
    // The pick carries RegressTrialRole.Id (a group slot), not a TrialRoleInfo
    // row: every slot maps to one TrialRoleInfo group with one row per world
    // level, and the client only knows the slot id here.
    const activity_id = if (activity_id_hint > 0)
        resolveActivityId(assets, activity_id_hint, .RegressActivity)
    else
        group_row.ActivityId;
    if (activity_id == 0 or activity_id != group_row.ActivityId) return .{ .code = .ErrActivityNotOpenTip };

    const origin = ctx.basic_comp.info.attributes.origin_world_level;
    const cond = simple_activity2.buildConditionCtx(assets, ctx.basic_comp, ctx.inventory_comp, ctx.quest_comp, ctx.side_quest_comp, ctx.echo_comp);
    if (assets.tables.condition_group.getDataById(group_row.ConditionGroup) != null and
        !condition_eval.evaluateGroup(cond, group_row.ConditionGroup))
    {
        return .{ .code = .ErrActivityNotOpenTip };
    }

    const row = regressTrialRowFor(assets, group_row.TrialRoleGroupId, origin) orelse {
        return .{ .code = .ErrActivityNotOpenTip };
    };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // Same slots buildRegress reads, so the pick survives the next login push.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, simple_activity2.group_trial_active, group_row.TrialRoleGroupId, row.Id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, simple_activity2.group_support_cur_role, activity_id, role_id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };

    return .{
        .code = .Success,
        .role_id = role_id,
        .role_info = try simple_activity2.buildTrialRoleInfo(ctx.alloc.arena, row),
    };
}

/// 16654 RegressTrialRoleLvUp. The request carries the same RegressTrialRole
/// slot id as the pick, so the level step has to look through the slot's
/// group: raise the row in effect (group_trial_active) by one world level and
/// answer with the new RoleInfo. The client's callback is
/// `aNf(e.Q6n, e.l_g)` = `SetGroupTrialRoleId` + `SetCurUseTrialRole`, both of
/// which need the slot id and the row, so a code-only reply silently drops the
/// upgrade.
pub fn regressTrialRoleLvUp(ctx: simple_activity2.Ctx, role_id: i32) !RegressTrialPick {
    const assets = ctx.assets;
    const slot = assets.tables.regress_trial_role.getDataById(role_id) orelse {
        return .{ .code = .ErrActivityNotOpenTip };
    };
    const activity_id = slot.ActivityId;
    const origin = ctx.basic_comp.info.attributes.origin_world_level;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var current: ?Assets.DataTables.TrialRoleInfo = null;
    const stored = simple_activity2.getValue(info, activity_id, simple_activity2.group_trial_active, slot.TrialRoleGroupId);
    if (stored > 0) {
        if (assets.tables.trial_role_info.getDataById(@intCast(stored))) |row| {
            if (row.GroupId == slot.TrialRoleGroupId) current = row;
        }
    }
    // No stored row yet: fall back to the slot's current world-level row, so a
    // level-up right after the pick still moves instead of refusing.
    const cur = current orelse regressTrialRowFor(assets, slot.TrialRoleGroupId, origin) orelse {
        return .{ .code = .ErrActivityNotOpenTip };
    };

    var next: ?Assets.DataTables.TrialRoleInfo = null;
    for (assets.tables.trial_role_info.items) |row| {
        if (row.GroupId != cur.GroupId) continue;
        if (row.WorldLevel <= cur.WorldLevel) continue;
        if (row.WorldLevel > origin) continue;
        if (next) |b| {
            if (row.WorldLevel < b.WorldLevel or (row.WorldLevel == b.WorldLevel and row.Id < b.Id)) continue;
        }
        next = row;
    }
    const upgraded = next orelse return .{ .code = .NewPlayerSupportWorldLvErr };

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, simple_activity2.group_trial_active, slot.TrialRoleGroupId, upgraded.Id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, simple_activity2.group_support_cur_role, activity_id, role_id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };

    return .{
        .code = .Success,
        .role_id = role_id,
        .role_info = try simple_activity2.buildTrialRoleInfo(ctx.alloc.arena, upgraded),
    };
}

pub fn regressClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RegressActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_rg_task, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.regress_quest.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.TargetReward;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rg_task, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "regress_quest");
    }
    return .Success;
}

pub const RegressBpBuyResult = struct {
    code: pb.ErrorCode,
    level: i32 = 0,
};

/// 25368 RegressBuyBattlePassLevel.  The client's buy-level view prices the
/// step from `ActivityRegressConfig.GetRegressDisposableReward(activityId)`:
/// `BuyLvConsumeItem` currency x `BuyLvConsumeNum` per level (in the shipped
/// data item 3 = cash_coin x 100).  The activity's level itself is DERIVED from
/// its battle-pass score (`ActivityRegressData.GetLevelByScore` over
/// RegressBonusReward.NeedScore), so a bought level means "credit enough score
/// to reach level+levels", never a separate level counter.
///
/// A code-only success here charges nothing while the panel shows the levels
/// as bought - that is why the fallback could not stay.
pub fn regressBuyBpLevel(ctx: simple_activity2.Ctx, activity_id_hint: i32, levels: i32) !RegressBpBuyResult {
    if (levels <= 0) return .{ .code = .RequestParamError };
    const assets = ctx.assets;
    const activity_id = resolveActivityId(assets, activity_id_hint, .RegressActivity);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip };

    const price = assets.tables.regress_disposable_reward.getDataById(activity_id) orelse {
        return .{ .code = .ErrActivityNotOpenTip };
    };
    if (price.BuyLvConsumeItem <= 0 or price.BuyLvConsumeNum <= 0) return .{ .code = .ErrActivityNotOpenTip };

    const total_i64 = @as(i64, levels) * @as(i64, price.BuyLvConsumeNum);
    if (total_i64 <= 0 or total_i64 > std.math.maxInt(i32)) return .{ .code = .RequestParamError };
    const total: i32 = @intCast(total_i64);

    // The activity's grade picks which ladder applies; buildRegress pins it to
    // 1, and the client reads it from the same pushed ActivityRegressData.
    const grade: i32 = 1;
    const score = ctx.inventory_comp.info.normalItemCount(regress_bp_score_item);
    const cur_level = regressBpLevel(assets, grade, score);
    const cap = regressBpMaxLevel(assets, grade);
    if (cur_level >= cap) return .{ .code = .ErrActivityNotOpenTip };
    const target_level = @min(cur_level + levels, cap);
    const target_score = @max(regressScoreForLevel(assets, grade, target_level), score);

    // Charge before granting, so a short balance never yields free levels.
    if (!chargeRegressBpCost(ctx, price.BuyLvConsumeItem, total)) return .{ .code = .ErrActivityNotOpenTip };

    // Credit the difference as item 20 (the score currency) rather than
    // replacing the balance, so any score earned in-game is preserved.
    const delta = target_score - score;
    if (delta > 0) {
        ctx.inventory_comp.info.addNormalItem(ctx.alloc.gpa, regress_bp_score_item, delta) catch |err| {
            log.err("failed to credit regress bp score item: {t}", .{err});
            return .{ .code = .InternalError };
        };
        const inventory_path = std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.inventory_comp.player_id, InventoryInfo.data_path }) catch return .{ .code = .InternalError };
        comp_util.saveStruct(ctx.fs, ctx.inventory_comp.info, inventory_path, ctx.alloc.arena) catch |err| {
            log.err("failed to save inventory after regress bp score: {t}", .{err});
            return .{ .code = .InternalError };
        };
        var list: std.ArrayList(pb.NormalItem) = .empty;
        list.append(ctx.alloc.arena, .{
            .Id = regress_bp_score_item,
            .Count = ctx.inventory_comp.info.normalItemCount(regress_bp_score_item),
            .ExpireTime = 0,
        }) catch {};
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{ .NormalItemList = list, .NoTips = false }) catch |err| {
            log.err("failed to push regress bp score item notify: {t}", .{err});
        };
    }

    return .{ .code = .Success, .level = target_level };
}

fn chargeRegressBpCost(ctx: simple_activity2.Ctx, item_id: i32, total: i32) bool {
    if (wallet.isCurrency(item_id)) {
        if (!wallet.deduct(ctx.basic_comp, item_id, total)) return false;
        const basic_path = std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/basic_info", .{ctx.basic_comp.player_id}) catch return false;
        comp_util.saveStruct(ctx.fs, ctx.basic_comp.info, basic_path, ctx.alloc.arena) catch |err| {
            log.err("failed to save basic after regress bp cost: {t}", .{err});
            return false;
        };
        wallet.pushAttr(ctx.conn, ctx.alloc, ctx.io, item_id, wallet.balance(ctx.basic_comp, item_id) orelse 0) catch |err| {
            log.err("failed to push regress bp cost attr: {t}", .{err});
        };
        return true;
    }
    const consumed = InventoryInfo.consumeNormalItem(&ctx.inventory_comp.info, ctx.alloc.gpa, item_id, total) catch |err| {
        log.err("failed to consume regress bp cost item: {t}", .{err});
        return false;
    };
    if (!consumed) return false;
    const inventory_path = std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.inventory_comp.player_id, InventoryInfo.data_path }) catch return false;
    comp_util.saveStruct(ctx.fs, ctx.inventory_comp.info, inventory_path, ctx.alloc.arena) catch |err| {
        log.err("failed to save inventory after regress bp cost: {t}", .{err});
        return false;
    };
    var list: std.ArrayList(pb.NormalItem) = .empty;
    list.append(ctx.alloc.arena, .{ .Id = item_id, .Count = ctx.inventory_comp.info.normalItemCount(item_id), .ExpireTime = 0 }) catch {};
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NormalItemUpdateNotify{ .NormalItemList = list, .NoTips = false }) catch |err| {
        log.err("failed to push regress bp cost item notify: {t}", .{err});
    };
    return true;
}

pub fn regressSignClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RegressActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_rg_sign, id) > 0) continue;
        var drop_id: i32 = 0;
        for (ctx.assets.tables.regress_sign_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.SignReward;
            break;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rg_sign, id, 1);
        try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;

    for (pending_drops.items) |pending_drop| {
        grantDropLocal(ctx, pending_drop, "regress_sign");
    }
    return .Success;
}

pub fn build(ctx: simple_activity2.BuildContext, activity_type: pb.ActivityType) !?DataField {
    switch (activity_type) {
        .DangoMonopoly => return .{ .ActivityDangoMonopolyData = try buildDangoMonopoly(ctx) },
        .Abyss => return .{ .DangoAbyssActivityData = try buildDangoAbyss(ctx) },
        .DangoBrawl => return .{ .DangoBrawlActivityInfo = try buildDangoBrawl(ctx) },
        .RiskHarvest => return .{ .RiskHarvestActivityData = try buildRiskHarvest(ctx) },
        .NewTowerClimbing => return .{ .NewTowerClimbingActivityData = try buildNewTowerClimbing(ctx) },
        .PhantomBattle => return .{ .PhantomArenaActivityData = try buildPhantomBattle(ctx) },
        .H5CircumFluence => return .{ .CircumFluenceTaskData = try buildCircumFluence(ctx) },
        .SolarSchool => return .{ .SolarSchoolActivityPb = try buildSolarSchool(ctx) },
        .RegressActivity => return .{ .ActivityRegressData = try buildRegress(ctx) },
        else => return null,
    }
}
