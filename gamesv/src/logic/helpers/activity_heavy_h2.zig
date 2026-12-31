const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const FileSystem = common.FileSystem;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const simple_activity2 = @import("simple_activity2.zig");
const activity_progress = @import("activity_progress.zig");
const activity_reward = @import("activity_reward.zig");
const quest_reward = @import("quest_reward.zig");
const item_txn = @import("item_txn.zig");
const file_util = @import("../../fs/file_util.zig");
const condition_eval = @import("condition_eval.zig");
const wallet = @import("wallet.zig");
const comp_util = @import("../component/comp_util.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const DungeonInfo = @import("../../fs/DungeonInfo.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const season_schedule = @import("season_schedule.zig");
const batch4_activity = @import("batch4_activity.zig");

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
        // The claim handler now gates on ConditionGroupId (fail-closed for
        // unimplemented condition types); the panel must mirror that, or a task
        // whose group never evaluates would render as claimable while the claim
        // silently pays nothing. Unclaimed + CG satisfied -> Completed (client
        // offers claim); otherwise NotCompleted.
        var state: pb.DangoMonopolyTaskState = .NotCompleted;
        if (claimed) {
            state = .HasGet;
        } else if (row.ConditionGroupId > 0) {
            const cond = simple_activity2.buildConditionCtx(
                ctx.assets,
                ctx.basic_comp orelse continue,
                ctx.inventory_comp,
                ctx.quest_comp,
                ctx.side_quest_comp,
                ctx.echo_comp,
            );
            if (condition_eval.evaluateGroup(cond, row.ConditionGroupId)) state = .Completed;
        } else {
            state = .Completed;
        }
        try data.DangoTaskConfig.append(ctx.allocator, .{
            .TaskId = row.TaskId,
            .ActivityTaskState = state,
            .Progress = if (state == .NotCompleted) 0 else 1,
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

// grp_dm_board is only written by dangoMonopolyNextBoard, so a fresh save reads
// 0 even though the player starts on the group's first board. Every reader must
// treat that as "first board" or the very first board can never be finished.
fn dangoCurrentBoard(assets: *const Assets, info: ActivityProgressInfo, activity_id: i32) i32 {
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_board, 0));
    if (cur > 0) return cur;
    const cfg = dangoMonopolyCfg(assets, activity_id) orelse return 0;
    return firstBoardOfGroup(assets, cfg.BoardGroupId);
}

fn dangoGridCount(assets: *const Assets, board_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.dango_monopoly_board.items) |b| {
        if (b.BoardId != board_id) continue;
        for (assets.tables.dango_monopoly_grid.items) |g| {
            if (g.GridGroupId == b.GridGroupId) count += 1;
        }
        break;
    }
    return count;
}

pub fn claimDangoMonopolyTask(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    task_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const cond = ctx.conditionCtx();
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    for (task_ids) |task_id| {
        if (simple_activity2.getValue(info, activity_id, grp_dm_task, task_id) > 0) continue;
        for (ctx.assets.tables.dango_monopoly_task.items) |row| {
            if (row.TaskId != task_id) continue;
            // Gate on the task's ConditionGroupId. A group that is absent or has
            // no evaluator evaluates to false (fail-closed), so an unimplemented
            // condition type (OnRougeWeeklyScoreAdd / SomeTypeQuestComplete /
            // RacingBets / RogueResPass / Ciaccona) stays UNclaimable instead of
            // paying out for free. CG=0 rows are ungated and always claimable.
            if (row.ConditionGroupId > 0 and !condition_eval.evaluateGroup(cond, row.ConditionGroupId)) {
                break;
            }
            if (row.ItemId > 0 and row.ItemNum > 0) {
                try grants.append(ctx.alloc.arena, .{ .id = row.ItemId, .count = row.ItemNum });
            }
            info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_task, task_id, 1);
            break;
        }
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants.items, &.{save}) catch |err| {
        log.err("dango monopoly task rewards failed: {t}", .{err});
        return .InternalError;
    };
    return .Success;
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
    // A board's clear reward is payable only after that board was actually
    // finished. Two server-observable proofs: the player already advanced past
    // it (dangoMonopolyNextBoard raised grp_dm_board beyond board_id), or its
    // grid reward was claimed (dangoMonopolyClaimGrid, which requires clearing
    // the board's grids). A fresh account has neither for board 1, so it must
    // clear board 1 first; the already-claimed bit alone previously let all 12
    // boards be paid in one request.
    const cur_board = dangoCurrentBoard(ctx.assets, info, activity_id);
    const grid_done = simple_activity2.getValue(info, activity_id, grp_dm_grid_reward, board_id) > 0;
    if (!grid_done and cur_board <= board_id) return .RequestParamError;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_board_reward, board_id, 1);
    var grants: std.ArrayList(activity_reward.ItemGrant) = .empty;
    for (ctx.assets.tables.dango_monopoly_board.items) |row| {
        if (row.BoardId != board_id) continue;
        if (row.ItemId > 0 and row.ItemNum > 0) {
            try grants.append(ctx.alloc.arena, .{ .id = row.ItemId, .count = row.ItemNum });
        }
        break;
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants.items, &.{save}) catch |err| {
        log.err("dango monopoly board reward failed: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub const DiceResult = struct {
    code: pb.ErrorCode,
    dice_num: i32,
    move_grid_num: i32,
};

fn dangoGridGroupOf(assets: *const Assets, board_id: i32) i32 {
    for (assets.tables.dango_monopoly_board.items) |b| {
        if (b.BoardId == board_id) return b.GridGroupId;
    }
    return 0;
}

pub fn dangoMonopolyDice(ctx: simple_activity2.Ctx, activity_id_hint: i32) !DiceResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoMonopoly);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .dice_num = 0, .move_grid_num = 0 };
    if (dangoMonopolyCfg(ctx.assets, activity_id) == null)
        return .{ .code = .ErrDangoMonopolyActivityConfigNotFound, .dice_num = 0, .move_grid_num = 0 };
    // The 4.0 DangoMonopolyDiceRequest carries only the activity id, so the
    // rolled value and the served dice are both server-side decisions. A roll
    // costs one DangoMonopolyDiceItemId (44) from the bag; the roll itself
    // picks one face from DangoMonopolyDice and walks that many cells.
    const dice_item = ctx.assets.tables.common_params.DangoMonopolyDiceItemId;
    if (dice_item <= 0 or ctx.inventory_comp.info.normalItemCount(dice_item) <= 0)
        return .{ .code = .ErrDangoMonopolyHasNotDiceItem, .dice_num = 0, .move_grid_num = 0 };

    var seed_bytes: [8]u8 = undefined;
    std.Io.random(ctx.io, &seed_bytes);
    var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
    const face_count = ctx.assets.tables.dango_monopoly_dice.items.len;
    const dice_num: i32 = if (face_count > 0)
        ctx.assets.tables.dango_monopoly_dice.items[prng.random().uintLessThan(usize, face_count)].DiceNum
    else
        1;
    if (dice_num <= 0) return .{ .code = .ErrDangoMonopolyDiceNumInvalid, .dice_num = 0, .move_grid_num = 0 };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_dm_dice, 0, 1);
    const board = dangoCurrentBoard(ctx.assets, info, activity_id);
    const grid_num = dangoGridCount(ctx.assets, board);
    const cur_grid = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_grid, 0));
    const target = @min(cur_grid + dice_num, if (grid_num > 0) grid_num else cur_grid + dice_num);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_grid, 0, target);

    var consumes: [1]item_txn.Item = .{.{ .id = dice_item, .count = 1 }};
    const grants: [0]item_txn.Item = .{};
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch
        return .{ .code = .InternalError, .dice_num = 0, .move_grid_num = 0 };
    _ = item_txn.transact(
        ctx.alloc, ctx.fs, ctx.conn, ctx.io, ctx.assets,
        ctx.inventory_comp, ctx.basic_comp,
        consumes[0..], grants[0..], &.{save},
    ) catch |err| {
        log.err("dango monopoly dice consume failed: {t}", .{err});
        return .{
            .code = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrDangoMonopolyHasNotDiceItem else pb.ErrorCode.InternalError,
            .dice_num = 0,
            .move_grid_num = 0,
        };
    };
    return .{ .code = .Success, .dice_num = dice_num, .move_grid_num = target - cur_grid };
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
    const cur = dangoCurrentBoard(ctx.assets, info, activity_id);
    if (cur <= 0) return .{ .code = .ErrDangoMonopolyActivityConfigNotFound, .board_id = 0 };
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
    // Advancing needs the current board actually cleared: same predicate as
    // the grid-reward claim (the board's GridGroupId cell count was reached).
    const reached = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_grid, 0));
    const grid_count = dangoGridCount(ctx.assets, cur);
    if (grid_count > 0 and reached < grid_count) return .{ .code = .ErrDangoMonopolyBoardNotCompleted, .board_id = cur };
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
    const board = dangoCurrentBoard(ctx.assets, info, activity_id);
    if (board <= 0) return .ErrDangoMonopolyActivityConfigNotFound;
    if (simple_activity2.getValue(info, activity_id, grp_dm_grid_reward, board) > 0) return .RequestParamError;
    // A board's grid reward is payable only once the player actually walked
    // the board's grid: the per-board grid count is the number of GridGroupId
    // cells on that board, and grp_dm_grid tracks the furthest cell reached.
    // Without this the request paid a fresh account every board's grid reward.
    const reached = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_grid, 0));
    const grid_count = dangoGridCount(ctx.assets, board);
    if (grid_count > 0 and reached < grid_count) return .RequestParamError;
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

// AbyssSelfPassRequest carries a single challenge id; the player reports their
// own pass, so this is the write that finally populates grp_ab_pass (which the
// AbyssPass world condition and the challenge list both read).
pub fn abyssSelfPass(ctx: simple_activity2.Ctx, challenge_id: i32, current_instance_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, 0, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (challenge_id <= 0) return .RequestParamError;
    // The pass proof is the player being inside that challenge's dungeon right
    // now, OR having a recorded clear of that dungeon instance. The request only
    // names the challenge, so without proof any client could mark all 21
    // challenges passed for free. The dungeon instance id (AbyssInst.InstId,
    // 9300+) is what current_instance_id holds while inside the run; a recorded
    // finish_counts entry covers the "pass sent after leaving the instance" case.
    var proof = false;
    for (ctx.assets.tables.abyss_inst.items) |row| {
        if (row.Id == challenge_id and row.ActivityId == activity_id) {
            if (row.InstId > 0) {
                if (row.InstId == current_instance_id) proof = true;
                if (ctx.dungeon_comp) |d| {
                    if (DungeonInfo.getCount(d.info.finish_counts, row.InstId) > 0) proof = true;
                }
            }
            break;
        }
    }
    if (!proof) return .ErrMoonTargetNoFinish;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_pass, challenge_id, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub fn abyssLikeCount(ctx: simple_activity2.Ctx, activity_id_hint: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ab_like, 0));
}

pub fn abyssRoleLevelOf(ctx: simple_activity2.Ctx, role_id: i32) i32 {
    const activity_id = resolveActivityId(ctx.assets, 0, .Abyss);
    if (activity_id == 0) return 0;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return clampI32(simple_activity2.getValue(info, activity_id, grp_ab_role_level, role_id));
}

pub fn abyssLike(ctx: simple_activity2.Ctx, activity_id_hint: i32, target_player_id: i32) !pb.ErrorCode {
    _ = target_player_id;
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_ab_like, 0, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}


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
    const abyss_cond = buildAbyssCond(ctx, info);
    for (assets.tables.abyss_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_ab_reward, row.Id) > 0;
        const unlocked = row.ConditionId <= 0 or
            (if (abyss_cond) |c| condition_eval.evaluateGroup(c, row.ConditionId) else true);
        try data.AbyssRewardInfo.append(ctx.allocator, .{
            .Id = row.Id,
            .CanGetReward = !claimed and unlocked,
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

fn abyssRoleGroupOf(assets: *const Assets, activity_id: i32, role_id: i32) ?Assets.DataTables.AbyssLittleRole {
    for (assets.tables.abyss_little_role.items) |row| {
        if (row.Id == role_id and row.ActivityId == activity_id) return row;
    }
    return null;
}

// The level row that a role of this group must reach to go from `cur` to
// `cur+1` (Level = cur+1). Returns null when cur is already at the group's
// top level.
fn abyssLevelRow(assets: *const Assets, group_id: i32, level: i32) ?Assets.DataTables.AbyssRoleLevel {
    for (assets.tables.abyss_role_level.items) |row| {
        if (row.GroupId == group_id and row.Level == level) return row;
    }
    return null;
}

pub fn abyssDangoLevelUp(ctx: simple_activity2.Ctx, activity_id_hint: i32, dango_id: i32, delta: i32) !LevelUpResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .level = 0 };
    if (delta <= 0) return .{ .code = .RequestParamError, .level = 0 };
    const role = abyssRoleGroupOf(ctx.assets, activity_id, dango_id) orelse
        return .{ .code = .ErrActivityNotOpenTip, .level = 0 };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const start = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_role_level, dango_id));
    // Walk up one level at a time so each step pays its own row's consume and
    // the run stops at the group's top level (no overshoot past the curve).
    var cur = start;
    var consumes: std.ArrayList(item_txn.Item) = .empty;
    while (cur - start < delta) : (cur += 1) {
        const row = abyssLevelRow(ctx.assets, role.LevelGroupId, cur + 1) orelse break;
        var it = row.Consume.map.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* <= 0) continue;
            try consumes.append(ctx.alloc.arena, .{ .id = kv.key_ptr.*, .count = kv.value_ptr.* });
        }
    }
    if (cur == start) return .{ .code = .RequestParamError, .level = start };
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_role_level, dango_id, cur);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch
        return .{ .code = .InternalError, .level = cur };
    const grants: [0]item_txn.Item = .{};
    _ = item_txn.transact(
        ctx.alloc, ctx.fs, ctx.conn, ctx.io, ctx.assets,
        ctx.inventory_comp, ctx.basic_comp,
        consumes.items, grants[0..], &.{save},
    ) catch |err| {
        log.err("abyss role level up consume failed: {t}", .{err});
        return .{ .code = if (err == error.ConsumeNotEnough) pb.ErrorCode.ErrMoonMoneyNotEnough else pb.ErrorCode.InternalError, .level = start };
    };
    return .{ .code = .Success, .level = cur };
}

// Count little roles whose trained level (ledger group 5123 keyed by role id)
// reached at least `level`. Rows with no ledger entry read as level 0.
pub fn abyssRoleCountAtLeast(
    info: ActivityProgressInfo,
    assets: *const Assets,
    activity_id: i32,
    level: i32,
) i32 {
    var count: i32 = 0;
    for (assets.tables.abyss_little_role.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_role_level, row.Id));
        if (cur >= level) count += 1;
    }
    return count;
}

// BuildContext has no condition ctx; assemble the minimum one needed to gate
// Abyss reward rows (assets/basic/inventory + a ledger copy for the
// AbyssLittleRoleLevel member). Returns null when basic_comp is absent (then
// callers treat reward rows as unconditional, matching the pre-gate behavior).
fn buildAbyssCond(ctx: simple_activity2.BuildContext, info: ActivityProgressInfo) ?condition_eval.Ctx {
    const basic = ctx.basic_comp orelse return null;
    var cond = condition_eval.Ctx{
        .assets = ctx.assets,
        .basic_comp = basic,
        .inventory_comp = ctx.inventory_comp,
        .quest_comp = ctx.quest_comp,
        .side_quest_comp = ctx.side_quest_comp,
        .echo_comp = ctx.echo_comp,
        .dungeon_comp = ctx.dungeon_comp,
    };
    const slot = ctx.allocator.create(ActivityProgressInfo) catch return cond;
    slot.* = info;
    cond.activity_info = slot;
    return cond;
}

pub fn abyssClaimReward(ctx: simple_activity2.Ctx, activity_id_hint: i32, reward_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cond = ctx.conditionCtx();
    var pending_drops: std.ArrayList(i32) = .empty;
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_ab_reward, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        var found = false;
        var cond_group: i32 = 0;
        for (ctx.assets.tables.abyss_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            cond_group = row.ConditionId;
            found = true;
            break;
        }
        if (!found) continue;
        // Each reward row carries its completion group; paying without it paid
        // every tier regardless of role levels. 0 means unconditional.
        if (cond_group > 0 and !condition_eval.evaluateGroup(cond, cond_group)) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_reward, reward_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit abyss_reward: {t}", .{err});
        return .InternalError;
    };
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

pub const grp_db_challenge: i32 = 5141; // passed challenge (key = ChallengeId)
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
    // Every DangoBrawlReward row carries its own ConditionGroup; without this
    // gate any reward id could be claimed on a fresh account.
    const cond = simple_activity2.buildConditionCtx(ctx.assets, ctx.basic_comp, ctx.inventory_comp, ctx.quest_comp, ctx.side_quest_comp, ctx.echo_comp);
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_db_task, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        var group_id: i32 = 0;
        var found = false;
        for (ctx.assets.tables.dango_brawl_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            group_id = row.ConditionGroup;
            found = true;
            break;
        }
        if (!found) continue;
        if (group_id > 0 and ctx.assets.tables.condition_group.getDataById(group_id) != null and
            !condition_eval.evaluateGroup(cond, group_id))
        {
            return .ErrActivityNotOpenTip;
        }
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_task, reward_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit dango_brawl_task: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.dango_brawl_score_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_score, reward_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit dango_brawl_score: {t}", .{err});
        return .InternalError;
    };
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
const grp_rh_reward: i32 = 5162; // inst base reward taken (key = inst id)
const grp_rh_star_reward: i32 = 5165; // star reward taken (key = inst id * 100 + index)
const grp_rh_score_reward: i32 = 5166; // score reward taken (key = score reward row id)

fn riskHarvestStarKey(inst_id: i32, index: usize) i32 {
    return inst_id * 100 + @as(i32, @intCast(index));
}

fn riskHarvestActivityId(assets: *const Assets, row_activity_id: i32, hint: i32) i32 {
    if (hint > 0 and hint != row_activity_id) return 0;
    const resolved = resolveActivityId(assets, row_activity_id, .RiskHarvest);
    if (resolved != row_activity_id) return 0;
    return resolved;
}

fn riskHarvestInstUnlocked(
    assets: *const Assets,
    info: ActivityProgressInfo,
    row: Assets.DataTables.RiskHarvestInst,
) bool {
    if (row.UnlockInst <= 0) return true;
    const prev = assets.tables.risk_harvest_inst.getDataById(row.UnlockInst) orelse return false;
    if (prev.ActivityId != row.ActivityId) return false;
    const prev_score = clampI32(simple_activity2.getValue(info, row.ActivityId, grp_rh_score, prev.Id));
    return prev_score >= row.UnlockScore;
}

fn riskHarvestTotalScore(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) i32 {
    var total: i64 = 0;
    for (assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, row.Id));
        if (score > 0) total += score;
    }
    return clampI32(total);
}

fn riskHarvestStarState(
    info: ActivityProgressInfo,
    activity_id: i32,
    row: Assets.DataTables.RiskHarvestInst,
    index: usize,
    score: i32,
    unlocked: bool,
) pb.StarRewardState {
    if (index >= row.StarRewardList.len) return .RiskHarvestCanNoReward;
    const star = row.StarRewardList[index];
    if (!unlocked or score < star.Item1) return .RiskHarvestCanNoReward;
    if (simple_activity2.isClaimed(info, activity_id, grp_rh_star_reward, riskHarvestStarKey(row.Id, index))) {
        return .RiskHarvestRewarded;
    }
    return .RiskHarvestCanReward;
}

pub fn buildRiskHarvest(ctx: simple_activity2.BuildContext) !pb.RiskHarvestActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.RiskHarvestActivityData = .{};
    for (assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const score = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_rh_score, row.Id));
        const unlocked = riskHarvestInstUnlocked(assets, info, row);
        const rewarded = simple_activity2.isClaimed(info, ctx.activity_id, grp_rh_reward, row.Id);
        var inst: pb.RiskHarvestInstInfo = .{
            .Id = row.Id,
            .UnlockTime = if (unlocked) ctx.now - simple_activity2.day_seconds else 0,
            .IsUnlock = unlocked,
            .Score = score,
            .Rewarded = rewarded,
            .IsFinished = unlocked and score >= row.RewardScore,
            .StarRewardInfos = .empty,
        };
        for (row.StarRewardList, 0..) |star, index| {
            try inst.StarRewardInfos.append(ctx.allocator, .{
                .TargetScore = star.Item1,
                .State = riskHarvestStarState(info, ctx.activity_id, row, index, score, unlocked),
            });
        }
        try data.InstInfos.append(ctx.allocator, inst);
    }
    for (assets.tables.risk_harvest_score_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        if (simple_activity2.isClaimed(info, ctx.activity_id, grp_rh_score_reward, row.Id)) {
            try data.RewardedScores.append(ctx.allocator, row.Id);
        }
    }
    return data;
}

pub fn riskHarvestClaimInst(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    inst_id: i32,
) !pb.ErrorCode {
    const row = ctx.assets.tables.risk_harvest_inst.getDataById(inst_id) orelse return .ErrRiskHarvestInstNotFound;
    const activity_id = riskHarvestActivityId(ctx.assets, row.ActivityId, activity_id_hint);
    if (activity_id == 0) return .ErrRiskHarvestActivityNotOpen;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (!riskHarvestInstUnlocked(ctx.assets, info, row)) return .ErrRiskHarvestInstLocked;
    if (simple_activity2.isClaimed(info, activity_id, grp_rh_reward, inst_id)) return .ErrRiskHarvestInstRewarded;
    const score = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, inst_id));
    if (score < row.RewardScore) return .ErrRiskHarvestInstNotPass;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_reward, inst_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to commit risk_harvest_inst: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn riskHarvestClaimStar(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    inst_id: i32,
    star_index: i32,
) !pb.ErrorCode {
    const row = ctx.assets.tables.risk_harvest_inst.getDataById(inst_id) orelse return .ErrRiskHarvestInstNotFound;
    const activity_id = riskHarvestActivityId(ctx.assets, row.ActivityId, activity_id_hint);
    if (activity_id == 0) return .ErrRiskHarvestActivityNotOpen;
    if (star_index < 0) return .RequestParamError;
    const index: usize = @intCast(star_index);
    if (index >= row.StarRewardList.len) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (!riskHarvestInstUnlocked(ctx.assets, info, row)) return .ErrRiskHarvestInstLocked;
    const score = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, inst_id));
    const star = row.StarRewardList[index];
    if (score < star.Item1) return .ErrRiskHarvestInstScoreNotEnough;
    const key = riskHarvestStarKey(inst_id, index);
    if (simple_activity2.isClaimed(info, activity_id, grp_rh_star_reward, key)) return .ErrRiskHarvestInstRewarded;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_star_reward, key, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (star.Item2 > 0) star.Item2 else 0, &.{save}) catch |err| {
        log.err("failed to commit risk_harvest_star: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn riskHarvestClaimScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    score_reward_id: i32,
) !pb.ErrorCode {
    const row = ctx.assets.tables.risk_harvest_score_reward.getDataById(score_reward_id) orelse return .ErrRiskHarvestScoreRewardNotFound;
    const activity_id = riskHarvestActivityId(ctx.assets, row.ActivityId, activity_id_hint);
    if (activity_id == 0) return .ErrRiskHarvestActivityNotOpen;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const total_score = riskHarvestTotalScore(ctx.assets, info, activity_id);
    if (total_score < row.Score) return .ErrRiskHarvestScoreNotEnough;
    if (simple_activity2.isClaimed(info, activity_id, grp_rh_score_reward, row.Id)) return .ErrRiskHarvestScoreRewarded;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_score_reward, row.Id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropWithSaves(ctx.reward(), if (row.Reward > 0) row.Reward else 0, &.{save}) catch |err| {
        log.err("failed to commit risk_harvest_score: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn riskHarvestSetScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    inst_id: i32,
    score: i32,
) !pb.ErrorCode {
    var out: pb.ErrorCode = .Success;
    _ = try riskHarvestRecordScore(ctx, activity_id_hint, inst_id, score, &out);
    return out;
}

pub const RiskHarvestSettleResult = struct {
    activity_id: i32,
    inst_row: ?Assets.DataTables.RiskHarvestInst,
    prev_best: i32,
    inst_score: i32,
    total_score: i32,
    passed: bool,
};

/// Records the score the client actually earned in this run (the global buff
/// system on the server has no visibility into the client-side monster kills
/// that produce the in-run score, so the reported value is the only truthful
/// source). Returns null when the activity is not open or the stage is unknown;
/// any non-Success error code is written to `out`.
pub fn riskHarvestRecordScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    inst_id: i32,
    score: i32,
    out: *pb.ErrorCode,
) !?RiskHarvestSettleResult {
    out.* = .Success;
    const row = ctx.assets.tables.risk_harvest_inst.getDataById(inst_id) orelse {
        out.* = .ErrRiskHarvestInstNotFound;
        return null;
    };
    const activity_id = riskHarvestActivityId(ctx.assets, row.ActivityId, activity_id_hint);
    if (activity_id == 0) {
        out.* = .ErrRiskHarvestActivityNotOpen;
        return null;
    }
    if (score < 0) {
        out.* = .RequestParamError;
        return null;
    }
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const prev = clampI32(simple_activity2.getValue(info, activity_id, grp_rh_score, inst_id));
    var best = prev;
    if (score > prev) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rh_score, inst_id, score);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
            out.* = .InternalError;
            return null;
        }
        best = score;
    }
    return .{
        .activity_id = activity_id,
        .inst_row = row,
        .prev_best = prev,
        .inst_score = score,
        .total_score = riskHarvestTotalScore(ctx.assets, info, activity_id),
        .passed = score > 0 and score >= row.RewardScore,
    };
}

pub fn riskHarvestSettle(ctx: simple_activity2.Ctx, activity_id_hint: i32) !pb.ErrorCode {
    // 4.0's RiskHarvestSettleRequest carries no score; this is the LeaveInstance
    // acknowledgement, so it only validates the activity and reports success.
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RiskHarvest);
    if (activity_id == 0) return .ErrRiskHarvestActivityNotOpen;
    return .Success;
}

/// The inst id of the stage the player is currently running, if the current
/// instance belongs to an open RiskHarvest activity.
pub fn riskHarvestInstIdForInstance(
    assets: *const Assets,
    instance_id: i32,
) ?i32 {
    const active_id = activeRiskHarvestActivityId(assets);
    if (active_id == 0) return null;
    for (assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != active_id) continue;
        if (row.InstanceID == instance_id) return row.Id;
    }
    return null;
}

/// The risk harvest activity that is currently open, if any.
pub fn activeRiskHarvestActivityId(assets: *const Assets) i32 {
    return resolveActivityId(assets, 0, .RiskHarvest);
}

/// Adds the cleared stages of the open RiskHarvest activity to the
/// `PassedInstanceIds` of an `InstDataNotify`.
pub fn riskHarvestAppendPassed(
    assets: *const Assets,
    fs: *FileSystem,
    allocator: std.mem.Allocator,
    player_id: i32,
    passed_instance_ids: *std.ArrayList(i32),
) !void {
    const active_id = activeRiskHarvestActivityId(assets);
    if (active_id == 0) return;
    const info = simple_activity2.loadInfo(fs, allocator, player_id);
    for (assets.tables.risk_harvest_inst.items) |row| {
        if (row.ActivityId != active_id) continue;
        const score = clampI32(simple_activity2.getValue(info, active_id, grp_rh_score, row.Id));
        if (score > 0 and score >= row.RewardScore) {
            if (!containsI32(passed_instance_ids.items, row.InstanceID))
                try passed_instance_ids.append(allocator, row.InstanceID);
        }
    }
}

fn containsI32(items: []const i32, value: i32) bool {
    for (items) |item| {
        if (item == value) return true;
    }
    return false;
}

// =====================================================================
// NewTowerClimbing (ActivityType 77)
// =====================================================================

const grp_nt_cycle: i32 = 5181; // legacy unused
const grp_nt_score: i32 = 5182; // level total score = sum of team scores
const grp_nt_task: i32 = 5183; // claimed NewTowerScoreReward.Id
const grp_nt_season: i32 = 5184; // claimed NewTowerSeasonAward.Id
const grp_nt_season_score: i32 = 5185; // claimed NewTowerSeasonSAward.Id
const grp_nt_team: i32 = 5186; // team score, key = level_id * 100 + team_index
const grp_nt_team_roles: i32 = 5187; // packed role ids (3 x 16 bits), key = level_id * 100 + team_index
const grp_nt_wave_kills: i32 = 5188; // clearest wave count of a run, key = level_id
const grp_nt_history: i32 = 5189; // historical best level score, key = level_id
const grp_nt_last_wave: i32 = 5190; // last cleared wave * 1000 + logical round, key = level_id

const NewTowerRuleEntry = struct { key: i32, score: i32 };
const NewTowerRuleList = struct {
    items: [32]NewTowerRuleEntry = undefined,
    len: usize = 0,
};

fn newTowerRuleLess(_: void, a: NewTowerRuleEntry, b: NewTowerRuleEntry) bool {
    if (a.key != b.key) return a.key < b.key;
    return a.score < b.score;
}

fn newTowerRuleList(level: Assets.DataTables.NewTowerLevel) NewTowerRuleList {
    var list: NewTowerRuleList = .{};
    var it = level.ScoreLevelRule.map.iterator();
    while (it.next()) |entry| {
        if (list.len >= list.items.len) break;
        list.items[list.len] = .{ .key = entry.key_ptr.*, .score = entry.value_ptr.* };
        list.len += 1;
    }
    std.mem.sort(NewTowerRuleEntry, list.items[0..list.len], {}, newTowerRuleLess);
    return list;
}

fn newTowerNonZeroThreshold(level: Assets.DataTables.NewTowerLevel, wanted_index: usize) i32 {
    const list = newTowerRuleList(level);
    var seen: usize = 0;
    var last: i32 = 0;
    for (list.items[0..list.len]) |entry| {
        if (entry.score <= 0) continue;
        last = entry.score;
        if (seen == wanted_index) return entry.score;
        seen += 1;
    }
    return last;
}

fn newTowerMaxThreshold(level: Assets.DataTables.NewTowerLevel) i32 {
    const list = newTowerRuleList(level);
    var best: i32 = 0;
    for (list.items[0..list.len]) |entry| {
        if (entry.score > best) best = entry.score;
    }
    return best;
}

/// Reward rows for normal levels name the rule key directly (Index 1..3). Hard
/// levels reuse the sorted rule list starting at Index 4 (levels 2/4 still ship
/// legacy rows past the 7 authored rules, which fall back to the top tier).
pub fn newTowerRewardThreshold(assets: *const Assets, reward: Assets.DataTables.NewTowerScoreReward) i32 {
    const level = newTowerLevelById(assets, reward.Level) orelse return 1;
    const list = newTowerRuleList(level);
    if (level.Diff == 0) {
        for (list.items[0..list.len]) |entry| {
            if (entry.key == reward.Index) return entry.score;
        }
        var seen: usize = 0;
        const wanted: usize = if (reward.Index > 0) @intCast(reward.Index - 1) else 0;
        var last: i32 = 0;
        for (list.items[0..list.len]) |entry| {
            if (entry.score <= 0) continue;
            last = entry.score;
            if (seen == wanted) return entry.score;
            seen += 1;
        }
        return last;
    }
    const pos: i32 = reward.Index - 4;
    if (pos < 0) return 1;
    const upos: usize = @intCast(pos);
    if (upos < list.len) return list.items[upos].score;
    if (list.len > 0) return list.items[list.len - 1].score;
    return 1;
}

fn newTowerRewardStarted(score: i32, threshold: i32) bool {
    if (threshold <= 0) return score > 0;
    return score >= threshold;
}

fn newTowerTaskCurrent(score: i32, threshold: i32) i32 {
    if (score <= 0) return 0;
    if (threshold <= 0) return 1;
    return @min(score, threshold);
}

pub fn newTowerLevelById(assets: *const Assets, level_id: i32) ?Assets.DataTables.NewTowerLevel {
    for (assets.tables.new_tower_level.items) |row| {
        if (row.Id == level_id) return row;
    }
    return null;
}

pub fn activeNewTowerActivityId(assets: *const Assets) i32 {
    var best: ?Assets.DataTables.NewTowerParam = null;
    for (assets.tables.new_tower_param.items) |row| {
        if (row.ActivityId <= 0) continue;
        if (best == null or row.SeasonId > best.?.SeasonId or
            (row.SeasonId == best.?.SeasonId and row.CycleId > best.?.CycleId))
        {
            best = row;
        }
    }
    return if (best) |p| p.ActivityId else 0;
}

pub fn newTowerParamForActivity(assets: *const Assets, activity_id: i32) ?Assets.DataTables.NewTowerParam {
    var best: ?Assets.DataTables.NewTowerParam = null;
    for (assets.tables.new_tower_param.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (best == null or row.SeasonId > best.?.SeasonId or
            (row.SeasonId == best.?.SeasonId and row.CycleId > best.?.CycleId))
        {
            best = row;
        }
    }
    return best;
}

pub fn newTowerParamForCycle(assets: *const Assets, cycle_id: i32) ?Assets.DataTables.NewTowerParam {
    for (assets.tables.new_tower_param.items) |row| {
        if (row.CycleId == cycle_id) return row;
    }
    return null;
}

pub fn newTowerActiveParam(assets: *const Assets) ?Assets.DataTables.NewTowerParam {
    var best: ?Assets.DataTables.NewTowerParam = null;
    for (assets.tables.new_tower_param.items) |row| {
        if (best == null or row.SeasonId > best.?.SeasonId or
            (row.SeasonId == best.?.SeasonId and row.CycleId > best.?.CycleId))
        {
            best = row;
        }
    }
    return best;
}

fn resolveNewTowerActivity(assets: *const Assets, hint: i32) i32 {
    if (hint > 0) {
        for (assets.tables.activity.items) |cfg| {
            if (cfg.Id == hint and cfg.Type == @intFromEnum(pb.ActivityType.NewTowerClimbing)) return cfg.Id;
        }
    }
    return activeNewTowerActivityId(assets);
}

fn newTowerCycleLevel(assets: *const Assets, cycle_id: i32, diff: i32) ?Assets.DataTables.NewTowerLevel {
    var fallback: ?Assets.DataTables.NewTowerLevel = null;
    for (assets.tables.new_tower_level.items) |row| {
        if (row.Param != cycle_id) continue;
        if (row.Diff == diff) return row;
        if (diff != 0 and row.Diff != 0 and fallback == null) fallback = row;
    }
    return fallback;
}

pub fn newTowerLevelScore(info: ActivityProgressInfo, activity_id: i32, level_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_nt_score, level_id));
}

fn newTowerScoreForLevel(assets: *const Assets, info: ActivityProgressInfo, level_id: i32) i32 {
    const level = newTowerLevelById(assets, level_id) orelse return 0;
    const param = newTowerParamForCycle(assets, level.Param) orelse return 0;
    return newTowerLevelScore(info, param.ActivityId, level_id);
}

/// Sum of the per-level total score for one authored season, the same source
/// the clear-record path sums into result.total_score. SeasonId 0 is the
/// "always open" ladder and lives on its own ActivityId, so the sum is taken
/// per param row and keyed by that row's ActivityId.
/// difficulty > 0 restricts to level rows whose Diff equals it; -1/0 keep all.
/// Counts team slots under one authored season whose per-team score reaches
/// `min_score`; NewTowerAllTeamScore{SeasonId, Difficulty, Num} asks for
/// NeedNum such slots (Num = the per-team floor).
pub fn newTowerAllTeamScoreCount(
    assets: *const Assets,
    info: ActivityProgressInfo,
    season_id: i32,
    difficulty: i32,
    min_score: i32,
) i32 {
    var slots: i32 = 0;
    for (assets.tables.new_tower_param.items) |param| {
        if (param.SeasonId != season_id) continue;
        if (param.ActivityId <= 0) continue;
        for (assets.tables.new_tower_level.items) |row| {
            if (row.Param != param.CycleId) continue;
            if (difficulty > 0 and row.Diff != difficulty) continue;
            var index: i32 = 1;
            while (index <= @max(@divTrunc(param.RoleCount, 3), 1)) : (index += 1) {
                const key = row.Id * 100 + index;
                const score = clampI32(simple_activity2.getValue(info, param.ActivityId, grp_nt_team, key));
                if (score >= @max(min_score, 0)) slots += 1;
            }
        }
    }
    return slots;
}

/// Sum of the best cleared wave count over one authored season's levels,
/// optionally filtered to one difficulty. SeasonId keys the NewTowerParam.SeasonId
/// field; callers passing a cycle id (the Id-keyed variant of the condition)
/// are handled through the CycleId branch.
pub fn newTowerKillWaveInSeason(
    assets: *const Assets,
    info: ActivityProgressInfo,
    season_or_cycle: i32,
    difficulty: i32,
) i32 {
    var total: i32 = 0;
    for (assets.tables.new_tower_param.items) |param| {
        if (param.SeasonId != season_or_cycle and param.CycleId != season_or_cycle) continue;
        if (param.ActivityId <= 0) continue;
        for (assets.tables.new_tower_level.items) |row| {
            if (row.Param != param.CycleId) continue;
            if (difficulty > 0 and row.Diff != difficulty) continue;
            total += clampI32(simple_activity2.getValue(info, param.ActivityId, grp_nt_wave_kills, row.Id));
        }
    }
    return total;
}

pub fn newTowerSeasonTotalScore(
    assets: *const Assets,
    info: ActivityProgressInfo,
    season_id: i32,
    difficulty: i32,
) i64 {
    var total: i64 = 0;
    for (assets.tables.new_tower_param.items) |param| {
        if (param.SeasonId != season_id) continue;
        if (param.ActivityId <= 0) continue;
        for (assets.tables.new_tower_level.items) |row| {
            if (row.Param != param.CycleId) continue;
            if (difficulty > 0 and row.Diff != difficulty) continue;
            total += newTowerLevelScore(info, param.ActivityId, row.Id);
        }
    }
    return total;
}

pub fn newTowerRoleEnergyDict(
    arena: std.mem.Allocator,
    assets: *const Assets,
    param: Assets.DataTables.NewTowerParam,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var result: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    const default_energy: i32 = if (param.DefaultMaxEnergy > 0) param.DefaultMaxEnergy else 1;
    for (assets.tables.new_tower_role.items) |role| {
        if (role.Id <= 0) continue;
        var energy = param.MaxEnergy.map.get(role.Id) orelse default_energy;
        if (energy <= 0) energy = 1;
        try result.append(arena, .{ .key = role.Id, .value = energy });
    }
    // Any override key not present in NewTowerRole still must be visible to the
    // client's role-energy map.
    var it = param.MaxEnergy.map.iterator();
    while (it.next()) |entry| {
        const role_id = entry.key_ptr.*;
        var exists = false;
        for (result.items) |existing| {
            if (existing.key == role_id) {
                exists = true;
                break;
            }
        }
        if (exists) continue;
        const energy = if (entry.value_ptr.* > 0) entry.value_ptr.* else default_energy;
        try result.append(arena, .{ .key = role_id, .value = energy });
    }
    return result;
}

pub fn newTowerLevelUnlocked(
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    level: Assets.DataTables.NewTowerLevel,
) bool {
    if (level.Diff == 0) return true;
    if (level.Cond == 0) return true;
    if (newTowerLevelScore(info, activity_id, level.Id) > 0) return true;
    if (newTowerCycleLevel(assets, level.Param, 0)) |normal| {
        // Hard L20's Cond 12905222 (NewTowerKillWaveInSeason: 4 normal waves)
        // is satisfied by clearing the four-wave normal level.
        const cleared_waves = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_wave_kills, normal.Id));
        if (cleared_waves >= 4) return true;
        return newTowerLevelScore(info, activity_id, normal.Id) > 0;
    }
    return false;
}

pub fn newTowerWaveById(assets: *const Assets, wave_id: i32) ?Assets.DataTables.NewTowerWave {
    for (assets.tables.new_tower_wave.items) |row| {
        if (row.Id == wave_id) return row;
    }
    return null;
}

fn newTowerMaxRound(assets: *const Assets, level_id: i32) i32 {
    var max_round: i32 = 0;
    for (assets.tables.new_tower_wave.items) |row| {
        if (row.Level != level_id) continue;
        if (row.Round > max_round) max_round = row.Round;
    }
    return max_round;
}

/// 4.0 NewTowerWave rows group waves into table rounds (normal levels: one
/// round; endless levels: rounds 1..3). Normal levels admit a single team;
/// endless teams advance one round per cleared team and repeat the final
/// round (WHEEL_TOWER_REPEAT_WAVE_ROUND = 3) forever.
pub fn newTowerRunRound(
    assets: *const Assets,
    level: Assets.DataTables.NewTowerLevel,
    team_index: i32,
) i32 {
    const max_round = newTowerMaxRound(assets, level.Id);
    if (max_round <= 1 or level.Diff == 0) return 1;
    const wanted = team_index + 1;
    if (wanted < 1) return 1;
    return @min(wanted, max_round);
}

pub fn newTowerWaveCountForRound(assets: *const Assets, level_id: i32, round_number: i32) usize {
    var count: usize = 0;
    for (assets.tables.new_tower_wave.items) |row| {
        if (row.Level == level_id and row.Round == round_number) count += 1;
    }
    return count;
}

pub fn newTowerWaveAt(
    assets: *const Assets,
    level_id: i32,
    round_number: i32,
    index: usize,
) ?Assets.DataTables.NewTowerWave {
    var seen: usize = 0;
    for (assets.tables.new_tower_wave.items) |row| {
        if (row.Level != level_id or row.Round != round_number) continue;
        if (seen == index) return row;
        seen += 1;
    }
    return null;
}

/// Derived full-clear normalization: the round's damage-rate pool
/// (DamegaRate * 10, which maps a 100% HP hit to score rate*10) is split
/// across the round's waves before adding the wave's KillScore. Table rates
/// already include the 1.15/1.25 round scaling, so no second multiplier is
/// applied. L19 full clear = 10000; L20 rounds = 9508 / 10790 / 11638.
pub fn newTowerWaveClearScore(rate: i32, kill_score: i32, waves_in_round: i32) i32 {
    const safe_rate: i64 = if (rate > 0) rate else 0;
    const safe_kill: i64 = if (kill_score > 0) kill_score else 0;
    const divisor: i64 = if (waves_in_round > 0) waves_in_round else 1;
    const rate_part = @divFloor(safe_rate * 10, divisor);
    const total = rate_part + safe_kill;
    if (total > std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(total);
}

pub fn newTowerRunScore(assets: *const Assets, level_id: i32, team_index: i32) i32 {
    const level = newTowerLevelById(assets, level_id) orelse return 0;
    const round_number = newTowerRunRound(assets, level, team_index);
    const count = newTowerWaveCountForRound(assets, level_id, round_number);
    if (count == 0) return 0;
    const i32_count: i32 = @intCast(count);
    var total: i64 = 0;
    for (0..count) |index| {
        const row = newTowerWaveAt(assets, level_id, round_number, index) orelse continue;
        total += newTowerWaveClearScore(row.DamegaRate, row.KillScore, i32_count);
    }
    if (total > std.math.maxInt(i32)) return std.math.maxInt(i32);
    return @intCast(total);
}

fn newTowerMaxExistingTeam(info: ActivityProgressInfo, activity_id: i32, level_id: i32) i32 {
    var max_index: i32 = -1;
    var index: i32 = 0;
    while (index < 100) : (index += 1) {
        const key = level_id * 100 + index;
        const has_score = simple_activity2.getValue(info, activity_id, grp_nt_team, key) > 0;
        const has_roles = simple_activity2.getValue(info, activity_id, grp_nt_team_roles, key) != 0;
        if (has_score or has_roles) max_index = index;
    }
    return max_index;
}

pub fn newTowerTeamIndexAllowed(
    info: ActivityProgressInfo,
    activity_id: i32,
    level: Assets.DataTables.NewTowerLevel,
    team_index: i32,
) bool {
    if (team_index < 0 or team_index >= 100) return false;
    if (level.TeamLimit > 0 and team_index >= level.TeamLimit) return false;
    if (level.MaxLoopCount > 0 and team_index >= level.MaxLoopCount) return false;
    if (level.Diff == 0) return team_index == 0;
    return team_index <= newTowerMaxExistingTeam(info, activity_id, level.Id) + 1;
}

fn newTowerPackRoles(role_ids: []const i32) i64 {
    var packed_bits: i64 = 0;
    for (0..3) |slot| {
        if (slot >= role_ids.len) break;
        const role_id = role_ids[slot];
        if (role_id <= 0) continue;
        const bits: u64 = @intCast(@as(u32, @intCast(role_id)) & 0xFFFF);
        packed_bits |= @as(i64, @intCast(bits << @intCast(slot * 16)));
    }
    return packed_bits;
}

pub fn newTowerRecordForLevel(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    level: Assets.DataTables.NewTowerLevel,
    param: Assets.DataTables.NewTowerParam,
) !pb.NewTowerClimbingLevelRecord {
    const score = newTowerLevelScore(info, activity_id, level.Id);
    const history_stored = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_history, level.Id));
    var wave_ids: std.ArrayList(i32) = .empty;
    for (assets.tables.new_tower_wave.items) |wave| {
        if (wave.Level == level.Id) try wave_ids.append(arena, wave.Id);
    }
    var teams: std.ArrayList(pb.TeamChallengeInfo) = .empty;
    const max_team = newTowerMaxExistingTeam(info, activity_id, level.Id);
    if (max_team >= 0) {
        var index: i32 = 0;
        while (index <= max_team) : (index += 1) {
            const key = level.Id * 100 + index;
            const team_score = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_team, key));
            const packed_roles = simple_activity2.getValue(info, activity_id, grp_nt_team_roles, key);
            var role_infos: std.ArrayList(pb.RoleSaveInfo) = .empty;
            for (0..3) |slot| {
                const shift: u6 = @intCast(slot * 16);
                const masked: u64 = @as(u64, @bitCast(packed_roles)) >> shift & 0xFFFF;
                const role_id: i32 = @intCast(masked);
                if (role_id <= 0) continue;
                try role_infos.append(arena, .{ .RoleId = role_id });
            }
            try teams.append(arena, .{
                .RoleSaveInfos = role_infos,
                .TeamScore = team_score,
            });
        }
    }
    var next_preview: ?pb.MonsterInfoPreview = null;
    const last_packed = simple_activity2.getValue(info, activity_id, grp_nt_last_wave, level.Id);
    if (last_packed > 0) {
        const last_wave_id: i32 = @intCast(@divTrunc(last_packed, 1000));
        const logical_round: i32 = @intCast(@rem(last_packed, 1000));
        if (newTowerWaveById(assets, last_wave_id)) |row| {
            next_preview = .{
                .WaveConfigId = row.Id,
                .HpPpb = 0,
                .Damage = newTowerWaveClearScore(
                    row.DamegaRate,
                    row.KillScore,
                    @intCast(newTowerWaveCountForRound(assets, level.Id, row.Round)),
                ),
                .Round = if (logical_round > 0) logical_round else row.Round,
                .IsDead = true,
            };
        }
    }
    return .{
        .LevelId = level.Id,
        .WaveConfigIds = wave_ids,
        .NextMonsterInfoPreview = next_preview,
        .TeamChallengeInfos = teams,
        .Score = score,
        .IsUnlock = newTowerLevelUnlocked(assets, info, activity_id, level),
        .RoleEnergyDict = try newTowerRoleEnergyDict(arena, assets, param),
        .HistoryScore = @max(score, history_stored),
        .SpecialBuffRestTimes = if (level.Diff != 0) param.SpecialBuffTimes else 0,
    };
}

pub fn newTowerBuildActivityTasks(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    param: Assets.DataTables.NewTowerParam,
) !std.ArrayList(pb.ActivityTask) {
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.new_tower_score_reward.items) |row| {
        const level = newTowerLevelById(assets, row.Level) orelse continue;
        if (param.CycleId != 0 and level.Param != param.CycleId) continue;
        const score = newTowerLevelScore(info, activity_id, level.Id);
        const threshold = newTowerRewardThreshold(assets, row);
        const target: i32 = if (threshold > 0) threshold else 1;
        const current = newTowerTaskCurrent(score, threshold);
        const claimed = simple_activity2.getValue(info, activity_id, grp_nt_task, row.Id) > 0;
        const completed = newTowerRewardStarted(score, threshold);
        const status: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (completed)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try tasks.append(arena, .{
            .Id = row.Id,
            .Current = current,
            .Target = target,
            .Status = status,
            .PreItemMap = try batch4_activity.rewardPreviewEntries(arena, assets, row.DropId),
        });
    }
    return tasks;
}

const NewTowerTaskProgress = struct { current: i32, target: i32 };

const NewTowerSeasonBest = struct { normal_best: i32, hard_best: i32 };

fn newTowerSeasonBest(assets: *const Assets, info: ActivityProgressInfo, season_id: i32) NewTowerSeasonBest {
    var best: NewTowerSeasonBest = .{ .normal_best = 0, .hard_best = 0 };
    for (assets.tables.new_tower_level.items) |level| {
        const param = newTowerParamForCycle(assets, level.Param) orelse continue;
        if (param.SeasonId != season_id) continue;
        const score = newTowerLevelScore(info, param.ActivityId, level.Id);
        if (level.Diff == 0) {
            if (score > best.normal_best) best.normal_best = score;
        } else {
            if (score > best.hard_best) best.hard_best = score;
        }
    }
    return best;
}

fn newTowerSeasonNormalLevel(assets: *const Assets, season_id: i32) ?Assets.DataTables.NewTowerLevel {
    var best: ?Assets.DataTables.NewTowerLevel = null;
    for (assets.tables.new_tower_level.items) |level| {
        if (level.Diff != 0) continue;
        const param = newTowerParamForCycle(assets, level.Param) orelse continue;
        if (param.SeasonId != season_id) continue;
        if (best == null or level.Id > best.?.Id) best = level;
    }
    return best;
}

fn newTowerSeasonHardLevel(assets: *const Assets, season_id: i32) ?Assets.DataTables.NewTowerLevel {
    var best: ?Assets.DataTables.NewTowerLevel = null;
    for (assets.tables.new_tower_level.items) |level| {
        if (level.Diff == 0) continue;
        const param = newTowerParamForCycle(assets, level.Param) orelse continue;
        if (param.SeasonId != season_id) continue;
        if (best == null or level.Id > best.?.Id) best = level;
    }
    return best;
}

fn newTowerChallengeRank(assets: *const Assets, season_id: i32, award: Assets.DataTables.NewTowerSeasonAward) usize {
    var rank: usize = 0;
    for (assets.tables.new_tower_season_award.items) |row| {
        if (row.SeasonId != season_id or row.CycleId != 0) continue;
        if (row.Index < award.Index or (row.Index == award.Index and row.Id < award.Id)) rank += 1;
    }
    return rank;
}

/// Derived season-task progress. Loop rows (CycleId != 0) map Index 1..3 to the
/// normal first tier and the first two endless tiers of the current cycle.
/// Challenge rows (CycleId == 0) walk normal clear, normal top tier, then the
/// endless score tiers in Index order. This mirrors the authored score rules;
/// the client only displays the Current/Target we send.
fn newTowerSeasonTaskProgress(
    assets: *const Assets,
    info: ActivityProgressInfo,
    param: Assets.DataTables.NewTowerParam,
    award: Assets.DataTables.NewTowerSeasonAward,
) NewTowerTaskProgress {
    if (award.CycleId != 0) {
        const target_cycle = award.CycleId;
        if (newTowerParamForCycle(assets, target_cycle)) |cycle_param| {
            const normal = newTowerCycleLevel(assets, target_cycle, 0);
            const hard = newTowerCycleLevel(assets, target_cycle, 1);
            const normal_score = if (normal) |row| newTowerLevelScore(info, cycle_param.ActivityId, row.Id) else 0;
            const hard_score = if (hard) |row| newTowerLevelScore(info, cycle_param.ActivityId, row.Id) else 0;
            switch (award.Index) {
                1 => {
                    const target = if (normal) |row| blk: {
                        const value = newTowerNonZeroThreshold(row, 0);
                        break :blk if (value > 0) value else 1;
                    } else 1;
                    return .{ .current = newTowerTaskCurrent(normal_score, target), .target = target };
                },
                2 => {
                    const target = if (hard) |row| blk: {
                        const value = newTowerNonZeroThreshold(row, 0);
                        break :blk if (value > 0) value else 1;
                    } else 1;
                    return .{ .current = newTowerTaskCurrent(hard_score, target), .target = target };
                },
                3 => {
                    const target = if (hard) |row| blk: {
                        const value = newTowerNonZeroThreshold(row, 1);
                        break :blk if (value > 0) value else 1;
                    } else 1;
                    return .{ .current = newTowerTaskCurrent(hard_score, target), .target = target };
                },
                else => {
                    return .{ .current = if (normal_score > 0) 1 else 0, .target = 1 };
                },
            }
        }
        return .{ .current = 0, .target = 1 };
    }

    const best = newTowerSeasonBest(assets, info, param.SeasonId);
    const rank = newTowerChallengeRank(assets, param.SeasonId, award);
    if (rank == 0) {
        return .{ .current = if (best.normal_best > 0) 1 else 0, .target = 1 };
    }
    if (rank == 1) {
        const normal_level = newTowerSeasonNormalLevel(assets, param.SeasonId);
        var target: i32 = if (normal_level) |row| newTowerMaxThreshold(row) else 0;
        if (target <= 0) target = 1;
        return .{ .current = newTowerTaskCurrent(best.normal_best, target), .target = target };
    }
    const hard_level = newTowerSeasonHardLevel(assets, param.SeasonId);
    var target: i32 = if (hard_level) |row| newTowerNonZeroThreshold(row, rank - 2) else 0;
    if (target <= 0) target = 1;
    return .{ .current = newTowerTaskCurrent(best.hard_best, target), .target = target };
}

pub fn newTowerBuildSeasonTasks(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    param: Assets.DataTables.NewTowerParam,
) !std.ArrayList(pb.ActivityTask) {
    var tasks: std.ArrayList(pb.ActivityTask) = .empty;
    for (assets.tables.new_tower_season_award.items) |row| {
        if (row.SeasonId != param.SeasonId) continue;
        if (row.CycleId != 0 and row.CycleId != param.CycleId) continue;
        const progress = newTowerSeasonTaskProgress(assets, info, param, row);
        const claimed = simple_activity2.getValue(info, activity_id, grp_nt_season, row.Id) > 0;
        const status: pb.ActivityTaskState = if (claimed)
            .ActivityTaskTaken
        else if (progress.target > 0 and progress.current >= progress.target)
            .ActivityTaskFinish
        else
            .ActivityTaskRunning;
        try tasks.append(arena, .{
            .Id = row.Id,
            .Current = progress.current,
            .Target = progress.target,
            .Status = status,
            .PreItemMap = try batch4_activity.rewardPreviewEntries(arena, assets, row.DropId),
        });
    }
    return tasks;
}

pub fn buildNewTowerClimbing(ctx: simple_activity2.BuildContext) !pb.NewTowerClimbingActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.NewTowerClimbingActivityData = .{};
    data.CycleBeginTime = ctx.now - 7 * simple_activity2.day_seconds;
    data.CycleCloseTime = ctx.now + 7 * simple_activity2.day_seconds;
    data.SeasonBeginTime = ctx.now - simple_activity2.day_seconds;
    data.SeasonCloseTime = ctx.now + 30 * simple_activity2.day_seconds;
    const activity_id = resolveNewTowerActivity(assets, ctx.activity_id);
    const param = newTowerParamForActivity(assets, activity_id);
    if (param) |p| {
        data.CycleId = p.CycleId;
        data.SeasonId = p.SeasonId;
        // HD-13: 4.0 Cycle 10 / Season 3 runs 2026-12-29 04:00 ~ 2027-02-02 03:59.
        if (p.SeasonId >= 3 or p.CycleId >= 10) {
            const window = season_schedule.newTower40Window();
            data.CycleBeginTime = window.begin;
            data.CycleCloseTime = window.end;
            data.SeasonBeginTime = window.begin;
            data.SeasonCloseTime = window.end;
        }
        for (assets.tables.new_tower_level.items) |row| {
            if (p.CycleId != 0 and row.Param != p.CycleId) continue;
            try data.Records.append(ctx.allocator, try newTowerRecordForLevel(
                ctx.allocator,
                assets,
                info,
                activity_id,
                row,
                p,
            ));
        }
        for (assets.tables.new_tower_season_s_award.items) |row| {
            if (row.SeasonId != p.SeasonId) continue;
            if (simple_activity2.getValue(info, activity_id, grp_nt_season_score, row.Id) > 0) {
                try data.ScoreTasks.append(ctx.allocator, row.Id);
            }
        }
        data.ActivityTasks = try newTowerBuildActivityTasks(ctx.allocator, assets, info, activity_id, p);
        data.SeasonTasks = try newTowerBuildSeasonTasks(ctx.allocator, assets, info, activity_id, p);
    }
    return data;
}

/// HD-14: score = floor((DamageDealt / BossMaxHP * DamegaRate * 10 + KillScore) * RoundMult).
pub fn newTowerWaveScore(
    damage_dealt: i64,
    boss_max_hp: i64,
    damage_rate: i64,
    kill_score: i64,
    round_number: i32,
) i64 {
    return season_schedule.newTowerWaveScore(
        damage_dealt,
        boss_max_hp,
        damage_rate,
        kill_score,
        round_number,
    );
}

fn newTowerCommitClaim(
    ctx: simple_activity2.Ctx,
    info: ActivityProgressInfo,
    drop_ids: []const i32,
) !bool {
    var stage = try quest_reward.initStaged(ctx.alloc.gpa, ctx.inventory_comp, ctx.basic_comp);
    defer quest_reward.deinitStage(&stage, ctx.alloc.gpa);
    for (drop_ids) |drop_id| {
        const granted = try quest_reward.grantStaged(
            ctx.alloc,
            ctx.fs,
            ctx.assets,
            ctx.events,
            ctx.role_comp,
            ctx.weapon_comp,
            &stage,
            drop_id,
        );
        if (!granted) return false;
    }
    const path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.player_id, ActivityProgressInfo.data_path });
    const content = try file_util.serializeZon(ctx.alloc.arena, info);
    const extra_saves = [_]FileSystem.Save{.{ .path = path, .content = content }};
    try quest_reward.commitStage(
        ctx.alloc,
        ctx.fs,
        ctx.assets,
        ctx.events,
        ctx.inventory_comp,
        ctx.basic_comp,
        ctx.role_comp,
        ctx.weapon_comp,
        &stage,
        &extra_saves,
    );
    try quest_reward.pushOutcome(&stage.out, ctx.conn, ctx.alloc, ctx.io, ctx.basic_comp);
    quest_reward.pushNewRoles(
        ctx.alloc,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.role_comp,
        ctx.weapon_comp,
        ctx.echo_comp,
        stage.out.new_roles.items,
    );
    return true;
}

pub fn newTowerClaimReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    if (reward_ids.len == 0) return .ErrorNewTowerScoreEmpty;
    const activity_id = resolveNewTowerActivity(ctx.assets, activity_id_hint);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const param = newTowerParamForActivity(ctx.assets, activity_id) orelse return .ErrorNewTowerCurCycleNoConf;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    var rows: std.ArrayList(Assets.DataTables.NewTowerScoreReward) = .empty;
    for (reward_ids) |reward_id| {
        const row = ctx.assets.tables.new_tower_score_reward.getDataById(reward_id) orelse
            return .ErrorNewTowerScoreNoConf;
        for (rows.items) |existing| {
            if (existing.Id == reward_id) return .ErrorNewTowerScoreRepeat;
        }
        const level = newTowerLevelById(ctx.assets, row.Level) orelse return .ErrorNewTowerLevelNoConf;
        if (param.CycleId != 0 and level.Param != param.CycleId) return .ErrorNewTowerLevelIdNotMatch;
        if (simple_activity2.getValue(info, activity_id, grp_nt_task, row.Id) > 0) return .ErrorNewTowerScoreRepeat;
        const score = newTowerLevelScore(info, activity_id, level.Id);
        const threshold = newTowerRewardThreshold(ctx.assets, row);
        if (!newTowerRewardStarted(score, threshold)) return .ErrorNewTowerScoreEmpty;
        try rows.append(ctx.alloc.arena, row);
    }

    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        try drop_ids.append(ctx.alloc.arena, row.DropId);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_task, row.Id, 1);
    }
    const committed = newTowerCommitClaim(ctx, info, drop_ids.items) catch |err| blk: {
        log.err("new tower reward claim commit failed: {t}", .{err});
        break :blk false;
    };
    if (!committed) return .InternalError;
    if (newTowerBuildActivityTasks(ctx.alloc.arena, ctx.assets, info, activity_id, param)) |tasks| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NewTowerTaskDataUpdateNotify{ .ActivityTasks = tasks }) catch |err| {
            log.warn("push new tower task update failed: {t}", .{err});
        };
    } else |err| {
        log.warn("rebuild new tower tasks after claim failed: {t}", .{err});
    }
    return .Success;
}

pub fn newTowerClaimSeasonReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    award_ids: []const i32,
) !pb.ErrorCode {
    if (award_ids.len == 0) return .ErrorNewTowerSeasonAwardEmpty;
    const activity_id = resolveNewTowerActivity(ctx.assets, activity_id_hint);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const param = newTowerParamForActivity(ctx.assets, activity_id) orelse return .ErrorNewTowerCurCycleNoConf;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    var rows: std.ArrayList(Assets.DataTables.NewTowerSeasonAward) = .empty;
    for (award_ids) |award_id| {
        const row = ctx.assets.tables.new_tower_season_award.getDataById(award_id) orelse
            return .ErrorNewTowerSeasonAwardNoConf;
        for (rows.items) |existing| {
            if (existing.Id == award_id) return .ErrorNewTowerSeasonAwardRepeat;
        }
        if (row.SeasonId != param.SeasonId) return .ErrorNewTowerSeasonAwardNoConf;
        if (row.CycleId != 0 and row.CycleId != param.CycleId) return .ErrorNewTowerSeasonAwardNoConf;
        if (simple_activity2.getValue(info, activity_id, grp_nt_season, row.Id) > 0) return .ErrorNewTowerSeasonAwardRepeat;
        const progress = newTowerSeasonTaskProgress(ctx.assets, info, param, row);
        if (progress.target <= 0 or progress.current < progress.target) return .ErrorNewTowerAwardCantGet;
        try rows.append(ctx.alloc.arena, row);
    }

    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        try drop_ids.append(ctx.alloc.arena, row.DropId);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_season, row.Id, 1);
    }
    const committed = newTowerCommitClaim(ctx, info, drop_ids.items) catch |err| blk: {
        log.err("new tower season reward claim commit failed: {t}", .{err});
        break :blk false;
    };
    if (!committed) return .InternalError;
    if (newTowerBuildSeasonTasks(ctx.alloc.arena, ctx.assets, info, activity_id, param)) |tasks| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NewTowerSeasonTaskDataUpdateNotify{ .SeasonTasks = tasks }) catch |err| {
            log.warn("push new tower season task update failed: {t}", .{err});
        };
    } else |err| {
        log.warn("rebuild new tower season tasks after claim failed: {t}", .{err});
    }
    return .Success;
}

pub fn newTowerClaimSeasonScoreReward(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    award_ids: []const i32,
) !pb.ErrorCode {
    if (award_ids.len == 0) return .ErrorNewTowerSeasonAwardEmpty;
    const activity_id = resolveNewTowerActivity(ctx.assets, activity_id_hint);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const param = newTowerParamForActivity(ctx.assets, activity_id) orelse return .ErrorNewTowerCurCycleNoConf;
    const season = ctx.assets.tables.new_tower_season.getDataById(param.SeasonId) orelse
        return .ErrorNewTowerSeasonNoConf;
    const owned_score_item: i32 = if (season.ScoreItem > 0)
        ctx.inventory_comp.info.normalItemCount(season.ScoreItem)
    else
        0;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);

    var rows: std.ArrayList(Assets.DataTables.NewTowerSeasonSAward) = .empty;
    for (award_ids) |award_id| {
        const row = ctx.assets.tables.new_tower_season_s_award.getDataById(award_id) orelse
            return .ErrorNewTowerSeasonAwardNoConf;
        for (rows.items) |existing| {
            if (existing.Id == award_id) return .ErrorNewTowerSeasonAwardRepeat;
        }
        if (row.SeasonId != param.SeasonId) return .ErrorNewTowerSeasonAwardNoConf;
        if (simple_activity2.getValue(info, activity_id, grp_nt_season_score, row.Id) > 0) {
            return .ErrorNewTowerSeasonAwardRepeat;
        }
        if (owned_score_item < row.Score) return .ErrorNewTowerAwardCantGet;
        try rows.append(ctx.alloc.arena, row);
    }

    var drop_ids: std.ArrayList(i32) = .empty;
    for (rows.items) |row| {
        try drop_ids.append(ctx.alloc.arena, row.DropId);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_season_score, row.Id, 1);
    }
    const committed = newTowerCommitClaim(ctx, info, drop_ids.items) catch |err| blk: {
        log.err("new tower season score reward claim commit failed: {t}", .{err});
        break :blk false;
    };
    if (!committed) return .InternalError;
    if (newTowerBuildSeasonTasks(ctx.alloc.arena, ctx.assets, info, activity_id, param)) |tasks| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.NewTowerSeasonTaskDataUpdateNotify{ .SeasonTasks = tasks }) catch |err| {
            log.warn("push new tower season task update failed: {t}", .{err});
        };
    } else |err| {
        log.warn("rebuild new tower season tasks after claim failed: {t}", .{err});
    }
    return .Success;
}

pub fn newTowerClearRecord(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    level_id: i32,
) !pb.ErrorCode {
    const level = newTowerLevelById(ctx.assets, level_id) orelse return .ErrorNewTowerLevelNoConf;
    const level_param = newTowerParamForCycle(ctx.assets, level.Param) orelse return .ErrorNewTowerCycleNoConf;
    const activity_id = if (activity_id_hint > 0) activity_id_hint else level_param.ActivityId;
    if (activity_id != level_param.ActivityId) return .ErrorNewTowerLevelIdNotMatch;
    const param = newTowerParamForActivity(ctx.assets, activity_id) orelse return .ErrorNewTowerCurCycleNoConf;
    if (param.CycleId != level.Param) return .ErrorNewTowerLevelIdNotMatch;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_nt_score, level_id) != 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_score, level_id, 0);
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    }
    return .Success;
}

pub fn newTowerSetScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    level_id: i32,
    score: i32,
) !pb.ErrorCode {
    const level = newTowerLevelById(ctx.assets, level_id) orelse return .ErrorNewTowerLevelNoConf;
    const param = newTowerParamForCycle(ctx.assets, level.Param) orelse return .ErrorNewTowerCycleNoConf;
    const activity_id = if (activity_id_hint > 0) activity_id_hint else resolveNewTowerActivity(ctx.assets, 0);
    if (activity_id != param.ActivityId) return .ErrorNewTowerLevelIdNotMatch;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const cur = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_score, level_id));
    if (score <= cur) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_nt_score, level_id, score);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

pub const NewTowerSettlement = struct {
    code: pb.ErrorCode = .Success,
    activity_id: i32 = 0,
    level_id: i32 = 0,
    team_index: i32 = 0,
    team_score: i32 = 0,
    level_score: i32 = 0,
    total_score: i32 = 0,
    notify: pb.NewTowerResultNotify = .{},
    record: pb.NewTowerClimbingLevelRecord = .{},
    unlock_record: ?pb.NewTowerClimbingLevelRecord = null,
    task_notify: pb.NewTowerTaskDataUpdateNotify = .{},
    season_notify: pb.NewTowerSeasonTaskDataUpdateNotify = .{},
};

fn newTowerFindTask(tasks: []const pb.ActivityTask, task_id: i32) ?pb.ActivityTask {
    for (tasks) |task| {
        if (task.Id == task_id) return task;
    }
    return null;
}

/// Deterministic full-clear settlement for a NewTower team run. The client
/// never reports kills or damage: clearing every spawned wave of the round
/// batch awards the normalized round score (see newTowerWaveClearScore),
/// replaces the team slot, and returns every notify payload the caller pushes.
pub fn newTowerSettleRun(
    allocator: std.mem.Allocator,
    assets: *const Assets,
    fs: *FileSystem,
    player_id: i32,
    activity_id_hint: i32,
    level_id: i32,
    team_index: i32,
    role_ids: []const i32,
    buff_ids: []const i32,
    burn_role_ids: []const i32,
) !NewTowerSettlement {
    var result: NewTowerSettlement = .{
        .level_id = level_id,
        .team_index = team_index,
    };
    const activity_id = resolveNewTowerActivity(assets, activity_id_hint);
    result.activity_id = activity_id;
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    const param = newTowerParamForActivity(assets, activity_id) orelse {
        result.code = .ErrorNewTowerCurCycleNoConf;
        return result;
    };
    const level = newTowerLevelById(assets, level_id) orelse {
        result.code = .ErrorNewTowerLevelNoConf;
        return result;
    };
    if (param.CycleId != 0 and level.Param != param.CycleId) {
        result.code = .ErrorNewTowerLevelIdNotMatch;
        return result;
    }
    const level_param = newTowerParamForCycle(assets, level.Param) orelse {
        result.code = .ErrorNewTowerCycleNoConf;
        return result;
    };
    if (activity_id != level_param.ActivityId) {
        result.code = .ErrorNewTowerLevelIdNotMatch;
        return result;
    }
    const round_number = newTowerRunRound(assets, level, team_index);
    const wave_count = newTowerWaveCountForRound(assets, level.Id, round_number);
    if (wave_count == 0) {
        result.code = .ErrorNewTowerWaveNoInfo;
        return result;
    }
    const team_score = newTowerRunScore(assets, level.Id, team_index);
    if (team_score <= 0) {
        result.code = .ErrorNewTowerWaveNoInfo;
        return result;
    }
    result.team_score = team_score;

    var info = simple_activity2.loadInfo(fs, allocator, player_id);
    const old_info = info;
    if (!newTowerTeamIndexAllowed(old_info, activity_id, level, team_index)) {
        result.code = .ErrorNewTowerTeamIndexErr;
        return result;
    }
    const key = level.Id * 100 + team_index;
    const before_team = clampI32(simple_activity2.getValue(old_info, activity_id, grp_nt_team, key));
    const before_level = newTowerLevelScore(old_info, activity_id, level.Id);
    var existing_sum: i64 = 0;
    var index: i32 = 0;
    while (index < 100) : (index += 1) {
        const value = clampI32(simple_activity2.getValue(old_info, activity_id, grp_nt_team, level.Id * 100 + index));
        if (value > 0) existing_sum += value;
    }
    const after_level_i64 = @max(existing_sum - before_team + team_score, 0);
    const after_level: i32 = if (after_level_i64 > std.math.maxInt(i32)) std.math.maxInt(i32) else @intCast(after_level_i64);

    info = try activity_progress.set(allocator, info, activity_id, grp_nt_team, key, team_score);
    info = try activity_progress.set(allocator, info, activity_id, grp_nt_team_roles, key, newTowerPackRoles(role_ids));
    info = try activity_progress.set(allocator, info, activity_id, grp_nt_score, level.Id, after_level);
    const old_history = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_history, level.Id));
    const history = @max(old_history, after_level);
    if (history != old_history) {
        info = try activity_progress.set(allocator, info, activity_id, grp_nt_history, level.Id, history);
    }
    const old_waves = clampI32(simple_activity2.getValue(info, activity_id, grp_nt_wave_kills, level.Id));
    const cleared_waves: i32 = @intCast(wave_count);
    if (cleared_waves > old_waves) {
        info = try activity_progress.set(allocator, info, activity_id, grp_nt_wave_kills, level.Id, cleared_waves);
    }
    const last_wave = newTowerWaveAt(assets, level.Id, round_number, wave_count - 1) orelse {
        result.code = .ErrorNewTowerWaveNoInfo;
        return result;
    };
    const logical_round: i32 = if (level.Diff != 0) team_index + 1 else last_wave.Round;
    const last_packed: i64 = @as(i64, last_wave.Id) * 1000 + logical_round;
    info = try activity_progress.set(allocator, info, activity_id, grp_nt_last_wave, level.Id, last_packed);
    if (!simple_activity2.saveInfo(fs, allocator, player_id, info)) {
        result.code = .InternalError;
        return result;
    }

    const record = try newTowerRecordForLevel(allocator, assets, info, activity_id, level, param);
    result.record = record;
    const team_slot: usize = @intCast(team_index);
    if (team_slot < result.record.TeamChallengeInfos.items.len) {
        const team = &result.record.TeamChallengeInfos.items[team_slot];
        team.TeamScore = team_score;
        if (team.RoleSaveInfos.items.len == 0) {
            for (role_ids) |role_id| {
                if (role_id <= 0) continue;
                try team.RoleSaveInfos.append(allocator, .{ .RoleId = role_id });
            }
        }
        for (buff_ids) |buff_id| {
            if (buff_id > 0) try team.BuffIds.append(allocator, buff_id);
        }
        for (burn_role_ids) |role_id| {
            if (role_id > 0) try team.BurnRoleIds.append(allocator, role_id);
        }
        team.LastMonsterInfoPreview = result.record.NextMonsterInfoPreview;
    }

    var previews: std.ArrayList(pb.MonsterInfoPreview) = .empty;
    for (0..wave_count) |wave_index| {
        const row = newTowerWaveAt(assets, level.Id, round_number, wave_index) orelse continue;
        const wave_score = newTowerWaveClearScore(row.DamegaRate, row.KillScore, cleared_waves);
        try previews.append(allocator, .{
            .WaveConfigId = row.Id,
            .HpPpb = 0,
            .Damage = wave_score,
            .Round = if (level.Diff != 0) team_index + 1 else row.Round,
            .IsDead = true,
        });
    }

    const old_season_tasks = try newTowerBuildSeasonTasks(allocator, assets, old_info, activity_id, param);
    const new_season_tasks = try newTowerBuildSeasonTasks(allocator, assets, info, activity_id, param);
    var completed_ids: std.ArrayList(i32) = .empty;
    var adds: std.ArrayList(pb.ActivityTask) = .empty;
    for (new_season_tasks.items) |task| {
        const before = newTowerFindTask(old_season_tasks.items, task.Id);
        const was_running = if (before) |old_task| old_task.Status == .ActivityTaskRunning else true;
        if (!was_running or task.Status == .ActivityTaskRunning) continue;
        try completed_ids.append(allocator, task.Id);
        try adds.append(allocator, task);
    }
    const activity_tasks = try newTowerBuildActivityTasks(allocator, assets, info, activity_id, param);

    var total_score: i64 = 0;
    for (assets.tables.new_tower_level.items) |row| {
        if (param.CycleId != 0 and row.Param != param.CycleId) continue;
        total_score += newTowerLevelScore(info, activity_id, row.Id);
    }
    const total: i32 = if (total_score > std.math.maxInt(i32)) std.math.maxInt(i32) else @intCast(total_score);

    var unlock_record: ?pb.NewTowerClimbingLevelRecord = null;
    for (assets.tables.new_tower_level.items) |row| {
        if (param.CycleId != 0 and row.Param != param.CycleId) continue;
        if (row.Id == level.Id) continue;
        const was_unlocked = newTowerLevelUnlocked(assets, old_info, activity_id, row);
        if (was_unlocked) continue;
        if (!newTowerLevelUnlocked(assets, info, activity_id, row)) continue;
        unlock_record = try newTowerRecordForLevel(allocator, assets, info, activity_id, row, param);
        break;
    }

    var this_info: pb.TeamChallengeInfo = .{};
    if (team_slot < result.record.TeamChallengeInfos.items.len) {
        this_info = result.record.TeamChallengeInfos.items[team_slot];
    }

    result.level_score = after_level;
    result.total_score = total;
    result.notify = .{
        .CompletedSeasonTaskIds = completed_ids,
        .Score = team_score,
        .AfterLevelScore = after_level,
        .TeamChallengeInfo = this_info,
        .MonsterInfoPreviews = previews,
        .BeforeLevelScore = before_level,
        .LevelId = level.Id,
        .BeforeTeamScore = before_team,
        .TotalScore = total,
        .AfterTeamScore = team_score,
    };
    result.unlock_record = unlock_record;
    result.task_notify = .{ .ActivityTasks = activity_tasks };
    result.season_notify = .{
        .Removes = .empty,
        .Adds = adds,
        .SeasonTasks = new_season_tasks,
    };
    return result;
}

pub fn newTowerRoleEnergys(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    cycle_id: i32,
) !std.ArrayList(pb.RecordRoleEnergy) {
    _ = info;
    var result: std.ArrayList(pb.RecordRoleEnergy) = .empty;
    const param = if (cycle_id > 0)
        newTowerParamForCycle(assets, cycle_id)
    else
        newTowerActiveParam(assets);
    const p = param orelse return result;
    for (assets.tables.new_tower_level.items) |row| {
        if (p.CycleId != 0 and row.Param != p.CycleId) continue;
        try result.append(arena, .{
            .LevelId = row.Id,
            .RoleEnergyDict = try newTowerRoleEnergyDict(arena, assets, p),
        });
    }
    return result;
}

pub const NewTowerMedalEntry = struct {
    group_id: i32,
    season_id: i32,
    cycle_id: i32,
    progress: i32,
    complete_time: i64,
};

fn newTowerSeasonClaimedTiers(assets: *const Assets, info: ActivityProgressInfo, season_id: i32) i32 {
    var count: i32 = 0;
    for (assets.tables.new_tower_season_award.items) |award| {
        if (award.SeasonId != season_id or award.CycleId != 0) continue;
        for (assets.tables.new_tower_param.items) |param| {
            if (param.SeasonId != season_id) continue;
            if (simple_activity2.getValue(info, param.ActivityId, grp_nt_season, award.Id) > 0) {
                count += 1;
                break;
            }
        }
    }
    return count;
}

pub fn buildNewTowerMedalEntries(
    arena: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    now_sec: i64,
) !std.ArrayList(NewTowerMedalEntry) {
    var entries: std.ArrayList(NewTowerMedalEntry) = .empty;
    for (assets.tables.new_tower_medal.items) |medal| {
        var duplicate = false;
        for (entries.items) |entry| {
            if (entry.group_id == medal.GroupId) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;
        var progress: i32 = 0;
        if (medal.CycleId != 0) {
            const param = newTowerParamForCycle(assets, medal.CycleId);
            if (param) |p| {
                if (p.SeasonId == medal.SeasonId) {
                    for (assets.tables.new_tower_level.items) |level| {
                        if (level.Param != medal.CycleId or level.Diff == 0) continue;
                        const score = newTowerLevelScore(info, p.ActivityId, level.Id);
                        if (score > progress) progress = score;
                    }
                }
            }
        } else {
            progress = newTowerSeasonClaimedTiers(assets, info, medal.SeasonId);
            if (medal.Target > 0 and progress > medal.Target) progress = medal.Target;
        }
        try entries.append(arena, .{
            .group_id = medal.GroupId,
            .season_id = medal.SeasonId,
            .cycle_id = medal.CycleId,
            .progress = progress,
            .complete_time = if (progress > 0) now_sec else 0,
        });
    }
    return entries;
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
        var found = false;
        switch (kind) {
            .task => for (ctx.assets.tables.phantom_battle_task.items) |row| {
                if (row.TaskId != id) continue;
                drop_id = row.NormalDropId;
                found = true;
                break;
            },
            .badge => for (ctx.assets.tables.phantom_battle_badge_reward.items) |row| {
                if (row.Id != id) continue;
                drop_id = row.DropId;
                found = true;
                break;
            },
            .card => for (ctx.assets.tables.phantom_battle_card_reward.items) |row| {
                if (row.Id != id) continue;
                drop_id = row.DropId;
                found = true;
                break;
            },
        }
        if (!found) continue;
        if (simple_activity2.getValue(info, activity_id, group, id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, group, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit phantom_battle: {t}", .{err});
        return .InternalError;
    };
    return .Success;
}

pub fn phantomBattleClaimMasterLevel(ctx: simple_activity2.Ctx, activity_id_hint: i32, level_ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .PhantomBattle);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (level_ids) |level_id| {
        var drop_id: i32 = 0;
        var found = false;
        for (ctx.assets.tables.phantom_battle_master_level.items) |row| {
            if (row.Id != level_id) continue;
            drop_id = row.UnlockDropId;
            found = true;
            break;
        }
        if (!found) continue;
        if (simple_activity2.getValue(info, activity_id, grp_pf_master, level_id) > 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pf_master, level_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit phantom_battle_master_level: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.circum_fluence_task.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.TargetReward;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_cf_task, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit circum_fluence: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.solar_school_task.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.DropId;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ss_task, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit solar_school: {t}", .{err});
        return .InternalError;
    };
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
        var found = false;
        for (ctx.assets.tables.regress_quest.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.TargetReward;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rg_task, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit regress_quest: {t}", .{err});
        return .InternalError;
    };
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
    const target_level = @min(cur_level +| levels, cap);
    const target_score = @max(regressScoreForLevel(assets, grade, target_level), score);
    const delta = target_score - score;

    const consumes = [_]item_txn.Item{.{ .id = price.BuyLvConsumeItem, .count = total }};
    var grants_buf: [1]item_txn.Item = undefined;
    var grants: []const item_txn.Item = &.{};
    if (delta > 0) {
        grants_buf[0] = .{ .id = regress_bp_score_item, .count = delta };
        grants = grants_buf[0..1];
    }
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &consumes,
        grants,
        &.{},
    ) catch |err| {
        if (err == error.ConsumeNotEnough) return .{ .code = .ErrActivityNotOpenTip };
        log.err("failed to commit regress bp purchase: {t}", .{err});
        return .{ .code = .InternalError };
    };

    return .{ .code = .Success, .level = target_level };
}

pub fn regressSignClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, ids: []const i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .RegressActivity);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    for (ids) |id| {
        if (simple_activity2.getValue(info, activity_id, grp_rg_sign, id) > 0) continue;
        var drop_id: i32 = 0;
        var found = false;
        for (ctx.assets.tables.regress_sign_reward.items) |row| {
            if (row.Id != id) continue;
            drop_id = row.SignReward;
            found = true;
            break;
        }
        if (!found) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_rg_sign, id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit regress_sign: {t}", .{err});
        return .InternalError;
    };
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
        .H5CircumFluence, .CircumFluence => return .{ .CircumFluenceTaskData = try buildCircumFluence(ctx) },
        .SolarSchool => return .{ .SolarSchoolActivityPb = try buildSolarSchool(ctx) },
        .RegressActivity => return .{ .ActivityRegressData = try buildRegress(ctx) },
        else => return null,
    }
}
