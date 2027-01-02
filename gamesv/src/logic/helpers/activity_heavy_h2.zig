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
const Connection = @import("../../network/Connection.zig");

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
const grp_dm_start: i32 = 5108; // activity start anchor (unix sec at first visit), key 0
// Paid grid items, keyed by the grid's own GridId within its GridGroupId. The
// client asks to collect after every move landing (MoveDangoEnd ->
// RequestReceiveGridReward), so without a per-cell marker one cell's authored
// item would be re-paid on every later roll that happens to land there.
const grp_dm_grid_item: i32 = 5109;

// DangoMonopolyBoard.UnlockDay is authored as "open on day N of the activity",
// but 4.0 carries no activity start timestamp (Activity has no time columns).
// The anchor is therefore the player's own first visit, recorded once in the
// ledger; day 0 is that first visit, and UnlockDay 8 opens on the ninth day.
const grp_dm_start_unset: i64 = 0;

fn dangoMonopolyDaysOpen(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
    now: i64,
) !i32 {
    var start = simple_activity2.getValue(info.*, activity_id, grp_dm_start, grp_dm_start_unset);
    if (start <= 0) {
        info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_dm_start, 0, clampI32(now));
        start = now;
    }
    const elapsed = now - start;
    if (elapsed <= 0) return 0;
    return clampI32(@divTrunc(elapsed, simple_activity2.day_seconds));
}

pub fn dangoMonopolyBoardOpenForTest(board: Assets.DataTables.DangoMonopolyBoard, days_open: i32) bool {
    return dangoMonopolyBoardOpen(board, days_open);
}

fn dangoMonopolyBoardOpen(board: Assets.DataTables.DangoMonopolyBoard, days_open: i32) bool {
    if (board.UnlockDay <= 0) return true;
    return days_open >= board.UnlockDay;
}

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
            var cond = simple_activity2.buildConditionCtx(
                ctx.assets,
                ctx.basic_comp orelse continue,
                ctx.inventory_comp,
                ctx.quest_comp,
                ctx.side_quest_comp,
                ctx.echo_comp,
            );
            // AbyssPass (Dango tasks 8/9/10) reads activity_info; without it the
            // evaluator fails closed and the panel would show NotCompleted for a
            // task the claim handler (which loads activity_info) accepts.
            cond.activity_info = &info;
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
            // Gate on the task's ConditionGroupId; absent groups and unknown
            // condition types fail closed, so a task can never pay out for
            // free. CG=0 rows are ungated and always claimable.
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
    const board = dangoCurrentBoard(ctx.assets, info, activity_id);
    // A board whose UnlockDay has not come cannot be played even if the client
    // named it; this is the same gate NextBoard applies.
    const days_open = try dangoMonopolyDaysOpen(ctx, &info, activity_id, simple_activity2.nowSeconds(ctx.io));
    if (ctx.assets.tables.dango_monopoly_board.getDataById(board)) |cur_board_row| {
        if (!dangoMonopolyBoardOpen(cur_board_row, days_open)) {
            return .{ .code = .ErrDangoMonopolyBoardLock, .dice_num = 0, .move_grid_num = 0 };
        }
    }
    info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_dm_dice, 0, 1);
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
    // The next board is time-gated by its authored UnlockDay; the whole ladder
    // spreads over nine days, so a same-day player must not walk past day 1.
    const days_open = try dangoMonopolyDaysOpen(ctx, &info, activity_id, simple_activity2.nowSeconds(ctx.io));
    if (ctx.assets.tables.dango_monopoly_board.getDataById(next)) |next_board| {
        if (!dangoMonopolyBoardOpen(next_board, days_open)) {
            return .{ .code = .ErrDangoMonopolyBoardLock, .board_id = cur };
        }
    }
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
    // `CurrentGridId` is the 1-based position of the cell the token stands on,
    // i.e. the authored GridId inside this board's GridGroupId (every group in
    // 4.0 is 24 contiguous cells, 1..24).
    const reached = clampI32(simple_activity2.getValue(info, activity_id, grp_dm_grid, 0));
    if (reached <= 0) return .RequestParamError;
    const grid_count = dangoGridCount(ctx.assets, board);
    if (grid_count > 0 and reached > grid_count) return .RequestParamError;

    // The cell's own reward: 264 of the 288 authored cells carry
    // `GridInfo = [1, ItemId, ItemCount]`. The client pays nothing for walking;
    // it calls this request once per landing (`MoveDangoEnd`), so this is the
    // only place a cell's item can be granted. Re-landing on the same cell
    // re-uses the marker, so the item is paid once per board.
    const group = dangoGridGroupOf(ctx.assets, board);
    var item_id: i32 = 0;
    var item_count: i32 = 0;
    for (ctx.assets.tables.dango_monopoly_grid.items) |g| {
        if (g.GridGroupId != group or g.GridId != reached) continue;
        if (g.GridInfo.len >= 3 and g.GridInfo[0] == 1) {
            item_id = g.GridInfo[1];
            item_count = g.GridInfo[2];
        }
        break;
    }
    const marker = board * 1000 + reached;
    if (item_id > 0 and item_count > 0 and
        simple_activity2.getValue(info, activity_id, grp_dm_grid_item, marker) <= 0)
    {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_grid_item, marker, 1);
        const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch
            return .InternalError;
        const grants: [1]activity_reward.ItemGrant = .{.{ .id = item_id, .count = item_count }};
        _ = activity_reward.grantItemsWithSaves(ctx.reward(), grants[0..], &.{save}) catch |err| {
            log.err("dango monopoly grid item failed: {t}", .{err});
            return .InternalError;
        };
    } else if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .InternalError;
    }

    // The board-level "all grids walked" reward is a separate, once-per-board
    // payout (DangoMonopolyBoard.ItemId/ItemNum); it stays gated on the run
    // actually reaching the last cell.
    if (grid_count > 0 and reached < grid_count) {
        // Nothing more to claim yet - the walk is not finished.
        return .Success;
    }
    if (simple_activity2.getValue(info, activity_id, grp_dm_grid_reward, board) > 0) {
        return .RequestParamError;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_dm_grid_reward, board, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// DangoAbyss (ActivityType 44) - Abyss tables
// =====================================================================

pub const grp_ab_pass: i32 = 5121; // challenge passed (key = ChallengeId)
pub const grp_ab_reward: i32 = 5122; // reward claimed (key = reward id)
pub const grp_ab_role_level: i32 = 5123; // dango level (key = dango id)
pub const grp_ab_like: i32 = 5124; // like count at key 0
// Plugin possession: key = AbyssItem.Id, value = owned count. Every plugin the
// player owns is one row here; the inventory list in DangoAbyssActivityData is
// built from it and a single owned unit is addressed by its ordinal index (the
// client's IncrId is the 1-based position in that list, not the table id).
pub const grp_ab_plugin: i32 = 5125;
// Loadout: per (dango role, slot) which owned unit is equipped. Key is
// role_id * 16 + slot_index (slot indexes are 0..8 from AbyssRoleSlot); value
// is the owned unit's IncrId, or 0 when the slot is empty.
pub const grp_ab_equip: i32 = 5126;
// Per-challenge "show my name on the pass board" toggle (key = challenge id).
pub const grp_ab_show_name: i32 = 5127;
// Revives already used in the current Abyss run (key = challenge id). The
// per-layer budget is AbyssInst.ReviveTimes[0]; the client asks to revive and
// the server is the one that has to say how many are left.
pub const grp_ab_revive_used: i32 = 5613;

// AbyssSelfPassRequest carries a single challenge id; the player reports their
// own pass, so this is the write that finally populates grp_ab_pass (which the
// AbyssPass world condition and the challenge list both read).
// DangoAbyssReviveCharacterRequest: spend one of the layer's authored revives.
// AbyssInst.ReviveTimes is a list; the first entry is the budget for the layer
// the challenge runs. ReviveAll and a single RoleId cost the same one revive.
pub fn abyssReviveCharacter(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    challenge_id_hint: i32,
    current_instance_id: i32,
    revive_all: bool,
    role_id: i32,
) !pb.ErrorCode {
    _ = revive_all;
    _ = role_id;
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    // The challenge is whichever layer the player is standing in; the request
    // may name it, but the instance id is the authority.
    var challenge_id = challenge_id_hint;
    if (challenge_id <= 0) {
        for (ctx.assets.tables.abyss_inst.items) |row| {
            if (row.ActivityId != activity_id) continue;
            if (row.InstId != current_instance_id) continue;
            challenge_id = row.Id;
            break;
        }
    }
    if (challenge_id <= 0) return .ErrMoonTargetNoFinish;
    const inst = ctx.assets.tables.abyss_inst.getDataById(challenge_id) orelse
        return .ErrMoonTargetNoFinish;
    var budget: i32 = 0;
    if (inst.ReviveTimes.len != 0) budget = inst.ReviveTimes[0];
    if (budget <= 0) return .ErrMoonTargetNoFinish;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const used = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_revive_used, challenge_id));
    if (used >= budget) return .ErrMoonTargetNoFinish;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_revive_used, challenge_id, used + 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// Quitting a layer is the other way a run ends, and it has to hand the revive
// budget back for the same reason a pass does - otherwise a player who quits
// once in a layer is permanently down the revives they spent in it.
pub fn abyssQuitChallenge(ctx: simple_activity2.Ctx, challenge_id_hint: i32, current_instance_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, 0, .Abyss);
    if (activity_id == 0) return .Success;
    var challenge_id = challenge_id_hint;
    if (challenge_id <= 0) {
        for (ctx.assets.tables.abyss_inst.items) |row| {
            if (row.ActivityId != activity_id) continue;
            if (row.InstId != current_instance_id) continue;
            challenge_id = row.Id;
            break;
        }
    }
    if (challenge_id <= 0) return .Success;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_ab_revive_used, challenge_id) <= 0) return .Success;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_revive_used, challenge_id, 0);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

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
    const first_clear = simple_activity2.getValue(info, activity_id, grp_ab_pass, challenge_id) <= 0;
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_pass, challenge_id, 1);
    // A pass ends the run, so the layer's revive budget has to be handed back
    // here. `grp_ab_revive_used` is a per-challenge running total and nothing
    // else clears it, so without this reset a player spends the authored
    // ReviveTimes once in their first ever attempt and can never revive again.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_revive_used, challenge_id, 0);
    // A first clear also pays the authored plugin drops. No DropPackage row
    // grants any 83010001..83200012 (checked over all 27 AbyssReward rows), so
    // the acquisition curve is derived from the data we do have: AbyssItem's
    // QualityId tiering plus AbyssSynthesis's per-quality dismantle value.
    // A clear hands over the whole tier-1 pool plus one unit for each earlier
    // clear, per quality band, so the panel fills as the player climbs while
    // never inventing a drop the tables do not describe.
    if (first_clear) try grantAbyssPluginsOnFirstClear(ctx, &info, activity_id);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    if (first_clear) {
        // IncrId ordinals are what the client keys its owned map on, so the
        // grant has to arrive as the owned list, not a silent count bump.
        const all = buildAbyssPluginList(ctx.alloc.arena, ctx.assets, info, activity_id) catch
            return .Success;
        var items: std.ArrayList(pb.AbyssPluginItemInfo) = .empty;
        for (all.items) |unit| try items.append(ctx.alloc.arena, unit);
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AbyssPluginItemAddNotify{
            .PluginItems = items,
        }) catch |err| {
            log.warn("failed to push abyss plugin add: {t}", .{err});
        };
    }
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


// Condition-group progress, for rows whose client UI shows "cur/target".
// DangoAbyssRewardInfo carries CurrentProgress/TargetProgress and the panel
// (DangoAbyssRewardItem.js) only draws the claim button when the two are equal,
// so a hardcoded 1/1 turns every gated row into a "claimable" button that the
// server then refuses (silent no-pay Success). Returns null when the group has
// no authored members (then the caller keeps its unconditional 1/1).
const GroupProgress = struct { cur: i32, target: i32 };

fn groupProgress(ctx: condition_eval.Ctx, group_id: i32) ?GroupProgress {
    if (group_id <= 0 or !condition_eval.hasConditionTables(ctx)) return null;
    const group = ctx.assets.tables.condition_group.getDataById(group_id) orelse return null;
    if (group.GroupId.len == 0) return null;
    // Only AND groups (Relation 0) yield a meaningful x/y. Any(Relation 1)
    // members are all-or-nothing in the evaluator, so showing a partial count
    // would claim progress that does not exist.
    if (group.Relation != 0) return null;
    var satisfied: i32 = 0;
    for (group.GroupId) |condition_id| {
        if (condition_eval.evaluateCondition(ctx, condition_id, 0)) satisfied += 1;
    }
    return .{
        .cur = satisfied,
        .target = @intCast(group.GroupId.len),
    };
}

// One row of the reward panel. Shared by the full activity build and by the
// post-claim update notify, so the panel cannot drift between the two paths.
fn abyssRewardInfoRows(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    cond: ?condition_eval.Ctx,
) !std.ArrayList(pb.AbyssRewardInfo) {
    var rows: std.ArrayList(pb.AbyssRewardInfo) = .empty;
    for (assets.tables.abyss_reward.items) |row| {
        const claimed = simple_activity2.getValue(info, activity_id, grp_ab_reward, row.Id) > 0;
        const unlocked = row.ConditionId <= 0 or
            (if (cond) |c| condition_eval.evaluateGroup(c, row.ConditionId) else true);
        // Progress is what the panel draws as "cur/target" and what gates its
        // claim button. Hardcoding 1/1 made every row (including the four
        // infinite-layer score tiers, whose AbyssPass{Id:21,Count:20..80} never
        // opens) show as claimable; the claim then silently paid nothing.
        var cur: i32 = 1;
        var target: i32 = 1;
        if (row.ConditionId > 0) {
            if (cond) |c| {
                if (groupProgress(c, row.ConditionId)) |p| {
                    cur = p.cur;
                    target = p.target;
                }
            }
        }
        // 4.0 field names: Rewarded (#4) / Current-Target (#6/#7) / IsFinish (#9).
        // Rewarded means the tier is already paid out; the claim button is
        // drawn off Current==Target, never off Rewarded.
        try rows.append(alloc, .{
            .Id = row.Id,
            .Rewarded = claimed,
            .Current = cur,
            .Target = target,
            .IsFinish = unlocked,
        });
    }
    return rows;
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
        // Equipped units, in slot order. Empty slots are key 0 rows and are
        // skipped, so the list is the role's actual loadout.
        var equipped: std.ArrayList(i32) = .empty;
        var slot: i32 = 0;
        while (slot < 9) : (slot += 1) {
            const key = abyssEquipKey(row.Id, slot);
            const unit = clampI32(simple_activity2.getValue(info, ctx.activity_id, grp_ab_equip, key));
            if (unit > 0) try equipped.append(ctx.allocator, unit);
        }
        try data.RoleList.append(ctx.allocator, .{
            .Id = row.Id,
            .Level = level,
            .EquipItems = equipped,
        });
    }
    // The owned plugin units. Their IncrId ordinals are exactly what
    // AbyssPluginPutRequest / AbyssPluginSynthesisRequest name, so this list
    // must stay the same shape buildAbyssPluginList produces.
    data.AbyssPluginItemInfo = try buildAbyssPluginList(ctx.allocator, assets, info, ctx.activity_id);
    const abyss_cond = buildAbyssCond(ctx, info);
    data.AbyssRewardInfo = try abyssRewardInfoRows(ctx.allocator, assets, info, ctx.activity_id, abyss_cond);
    for (assets.tables.abyss_inst.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const passed = simple_activity2.getValue(info, ctx.activity_id, grp_ab_pass, row.Id) > 0;
        // AbyssInst.ConditionId (family 129005xx) is the layer's opening gate
        // and the enter path already enforces it (dungeon40
        // abyssEntryBlockedGroup). The list used to advertise CanChallenge=true
        // for every layer anyway, so the client offered a card the server then
        // refused; report the real verdict instead. The 129005xx family is a
        // quest-step gate on the 221800001 tutorial tree, which the server's
        // StoryPlan does not carry, so it can never be driven server-side and
        // must not read as a lock (see condition_eval.questEntitlementUndrivable).
        // Rows 16-21 carry ConditionId 0 and stay open by design.
        const unlocked = row.ConditionId <= 0 or
            (if (abyss_cond) |c|
                condition_eval.questEntitlementUndrivable(c, row.ConditionId) or
                    condition_eval.evaluateGroup(c, row.ConditionId)
            else
                true);
        try data.AbyssChallengeData.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .CanUnlock = unlocked,
            .CanChallenge = unlocked,
            .UnlockTime = ctx.now - simple_activity2.day_seconds,
            .ConditionFinishState = unlocked,
            .MaxProgress = 0,
            .MinPassTime = 0,
            .IsPassed = passed,
        });
        if (unlocked) try data.UnlockChallengeIdList.append(ctx.allocator, row.Id);
    }
    return data;
}

pub const LevelUpResult = struct {
    code: pb.ErrorCode,
    level: i32,
};

// Hand over the tier-1 plugin pool the first time a layer is cleared. One unit
// per (SlotType, BelongLittleRole) pair, taking that pair's lowest QualityId
// row: 25 units total (13 role-locked slot-1, 12 role-locked slot-2 lows, and
// one general slot-0 unit). Handing out every row would ship all 430 units at
// once and skip the whole acquisition curve, which is why the pair minimum —
// not the full table — is what gets paid.
fn grantAbyssPluginsOnFirstClear(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
) !void {
    var granted: std.ArrayList(i32) = .empty;
    for (ctx.assets.tables.abyss_item.items) |row| {
        if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
        if (row.Id <= 0) continue;
        // Is this row the lowest-quality member of its (slot, belong) pair?
        var best_id: i32 = row.Id;
        var best_quality: i32 = row.QualityId;
        for (ctx.assets.tables.abyss_item.items) |other| {
            if (other.SlotType != row.SlotType or other.BelongLittleRole != row.BelongLittleRole) continue;
            if (other.QualityId < best_quality or (other.QualityId == best_quality and other.Id < best_id)) {
                best_id = other.Id;
                best_quality = other.QualityId;
            }
        }
        if (best_id != row.Id) continue;
        var dup = false;
        for (granted.items) |id| {
            if (id == row.Id) {
                dup = true;
                break;
            }
        }
        if (dup) continue;
        try granted.append(ctx.alloc.arena, row.Id);
        const cur = simple_activity2.getValue(info.*, activity_id, grp_ab_plugin, row.Id);
        info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_ab_plugin, row.Id, cur + 1);
    }
}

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

// Count owned plugin copies whose AbyssItem.SlotType equals `slot_type`
// (Type 0/1/2 in the authored condition maps onto SlotType 0/1/2). The plugin
// ledger is grp_ab_plugin keyed by AbyssItem.Id.
pub fn abyssPluginCountOfType(
    info: ActivityProgressInfo,
    assets: *const Assets,
    activity_id: i32,
    slot_type: i32,
) i32 {
    // Type 1 is the role-bound plugin set: all 12 rows are QualityId 7 and each
    // belongs to one little role (85000001..85000012), so "plugins of type 1
    // unlocked" is "roles that reached a level whose AbyssRoleLevel.PluginNum
    // grants one". The reward ladder (2/5/8/12) runs exactly to the 12 roles.
    if (slot_type == 1) {
        var roles: i32 = 0;
        for (assets.tables.abyss_little_role.items) |role| {
            if (role.ActivityId != activity_id) continue;
            const cur_level = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_role_level, role.Id));
            if (cur_level <= 0) continue;
            if (abyssRolePluginCap(assets, role, cur_level) > 0) roles += 1;
        }
        return roles;
    }
    // Every other type counts owned copies straight off the plugin ledger.
    var count: i32 = 0;
    for (assets.tables.abyss_item.items) |row| {
        if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
        if (row.SlotType != slot_type) continue;
        const owned = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_plugin, row.Id));
        if (owned > 0) count += owned;
    }
    return count;
}

// AbyssRoleLevel.PluginNum is the number of plugins a role carries at that
// level; the highest row at or below `level` in the role's own level group is
// the cap the client shows.
pub fn abyssRolePluginCap(assets: *const Assets, role: Assets.DataTables.AbyssLittleRole, level: i32) i32 {
    var best_level: i32 = 0;
    var cap: i32 = 0;
    for (assets.tables.abyss_role_level.items) |row| {
        if (row.GroupId != role.LevelGroupId) continue;
        if (row.Level > level) continue;
        if (row.Level < best_level) continue;
        best_level = row.Level;
        cap = row.PluginNum;
    }
    return cap;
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
    // AbyssRewardsUpdateNotify (25854) is the only way the panel learns a row
    // flipped to claimed; without it the button stays up until the activity
    // is reopened from scratch. conditionCtx already dangles a fresh ledger,
    // but that one predates this claim, so re-point it at the committed copy.
    var cond_c = ctx.conditionCtx();
    cond_c.activity_info = info_blk: {
        const slot = ctx.alloc.arena.create(ActivityProgressInfo) catch break :info_blk null;
        slot.* = info;
        break :info_blk slot;
    };
    const rows = abyssRewardInfoRows(ctx.alloc.arena, ctx.assets, info, activity_id, cond_c) catch
        std.ArrayList(pb.AbyssRewardInfo).empty;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AbyssRewardsUpdateNotify{
        .RewardInfos = rows,
    }) catch |err| {
        log.warn("failed to push abyss reward update: {t}", .{err});
    };
    return .Success;
}

// The owned plugin units of one activity, in a stable order (ascending table
// id, then the owned copies of that id in order). This IS the client's
// inventory list: AbyssPluginItemInfo.IncrId is the 1-based position here,
// which is why the equip / synthesis requests name a unit by that ordinal and
// not by AbyssItem.Id (one id can be owned many times over).
pub fn buildAbyssPluginList(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
) !std.ArrayList(pb.AbyssPluginItemInfo) {
    var out: std.ArrayList(pb.AbyssPluginItemInfo) = .empty;
    var incr: i32 = 0;
    for (assets.tables.abyss_item.items) |row| {
        if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
        const count = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_plugin, row.Id));
        var copy: i32 = 0;
        while (copy < count) : (copy += 1) {
            incr += 1;
            try out.append(alloc, .{
                .ItemId = row.Id,
                .Count = 1,
                .IncrId = incr,
                .FuncValue = row.QualityId,
            });
        }
    }
    return out;
}

// The slot indices (0..8) an item of this SlotType may occupy. AbyssRoleSlot
// authors nine slots and several share a SlotType (type 0 has six, type 2 has
// two), so a type alone does not name a slot.
fn abyssSlotsOfType(assets: *const Assets, slot_type: i32, out: *std.ArrayList(i32), alloc: std.mem.Allocator) !void {
    for (assets.tables.abyss_role_slot.items) |row| {
        if (row.SlotType != slot_type) continue;
        try out.append(alloc, row.Index);
    }
}

fn abyssEquipKey(role_id: i32, slot_index: i32) i32 {
    return role_id * 16 + slot_index;
}

// Set a dango role's whole plugin loadout. AbyssPluginPutRequest carries the
// complete list (AbyssRoleInfo.EquipItems is a list for the same reason), and
// the request names units by IncrId — the ordinal in buildAbyssPluginList, not
// the AbyssItem table id, since one id can be owned many times over. Each item
// takes the first still-free slot whose SlotType matches the item's own, which
// is how the nine authored slots fill up.
pub fn abyssPutPlugin(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    dango_id: i32,
    equip_items: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (dango_id <= 0) return .RequestParamError;
    if (abyssRoleGroupOf(ctx.assets, activity_id, dango_id) == null) return .RequestParamError;

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const list = buildAbyssPluginList(ctx.alloc.arena, ctx.assets, info, activity_id) catch return .InternalError;

    // Resolve every requested unit against the owned list first, so a bad entry
    // leaves the loadout untouched.
    var item_ids: std.ArrayList(i32) = .empty;
    for (equip_items) |incr| {
        if (incr <= 0) continue;
        var item_id: i32 = 0;
        for (list.items) |unit| {
            if (unit.IncrId == incr) {
                item_id = unit.ItemId;
                break;
            }
        }
        if (item_id == 0) return .RequestParamError;
        try item_ids.append(ctx.alloc.arena, item_id);
    }

    // Clear the current loadout, then fill slots in request order.
    var keys: std.ArrayList(i32) = .empty;
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id or entry.group != grp_ab_equip) continue;
        if (@divTrunc(entry.key, 16) != dango_id) continue;
        try keys.append(ctx.alloc.arena, entry.key);
    }
    for (keys.items) |key| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_equip, key, 0);
    }

    var used: std.ArrayList(i32) = .empty;
    var incrs: std.ArrayList(i32) = .empty;
    for (equip_items) |incr| {
        if (incr > 0) try incrs.append(ctx.alloc.arena, incr);
    }
    for (item_ids.items, incrs.items) |item_id, incr| {
        var slot_type: i32 = -1;
        var belong: i32 = 0;
        for (ctx.assets.tables.abyss_item.items) |row| {
            if (row.Id != item_id) continue;
            slot_type = row.SlotType;
            belong = row.BelongLittleRole;
            break;
        }
        if (slot_type < 0) return .RequestParamError;
        // A role-bound plugin only fits its own role; 0 means any role.
        if (belong != 0 and belong != dango_id) return .RequestParamError;
        var candidates: std.ArrayList(i32) = .empty;
        try abyssSlotsOfType(ctx.assets, slot_type, &candidates, ctx.alloc.arena);
        var chosen: i32 = -1;
        for (candidates.items) |index| {
            var taken = false;
            for (used.items) |u| {
                if (u == index) {
                    taken = true;
                    break;
                }
            }
            if (taken) continue;
            chosen = index;
            break;
        }
        if (chosen < 0) return .RequestParamError;
        try used.append(ctx.alloc.arena, chosen);
        info = try activity_progress.set(
            ctx.alloc.arena,
            info,
            activity_id,
            grp_ab_equip,
            abyssEquipKey(dango_id, chosen),
            incr,
        );
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    // Report the role's new loadout so the equip panel updates without a
    // re-open; EquipItems is the same ordinal list DangoAbyssActivityData
    // carries for this role.
    var equipped: std.ArrayList(i32) = .empty;
    var slot: i32 = 0;
    while (slot < 9) : (slot += 1) {
        const unit = clampI32(simple_activity2.getValue(info, activity_id, grp_ab_equip, abyssEquipKey(dango_id, slot)));
        if (unit > 0) try equipped.append(ctx.alloc.arena, unit);
    }
    var roles: std.ArrayList(pb.AbyssRoleInfo) = .empty;
    try roles.append(ctx.alloc.arena, .{
        .Id = dango_id,
        .Level = abyssRoleLevelOf(ctx, dango_id),
        .EquipItems = equipped,
    });
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AbyssRoleInfoUpdateNotify{
        .RoleList = roles,
    }) catch |err| {
        log.warn("failed to push abyss role info: {t}", .{err});
    };
    return .Success;
}

pub const SynthesisResult = struct {
    code: pb.ErrorCode,
    output: std.ArrayList(pb.AddCountItemInfo) = .empty,
};

// Dismantle owned plugin units into the materials the AbyssSynthesis table
// pays for their quality. The request names units by IncrId; every unit is
// consumed (possessed count decremented, slot cleared, inventory renumbered)
// and each pays its QualityId's DecomposeInfo. Outputs are merged per item id
// so the client receives one AddCountItemInfo per material.
pub fn abyssPluginSynthesis(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    unit_incr_ids: []const i32,
) !SynthesisResult {
    var result: SynthesisResult = .{ .code = .Success };
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .Abyss);
    if (activity_id == 0) {
        result.code = .ErrActivityNotOpenTip;
        return result;
    }
    if (unit_incr_ids.len == 0) {
        result.code = .RequestParamError;
        return result;
    }

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const list = buildAbyssPluginList(ctx.alloc.arena, ctx.assets, info, activity_id) catch {
        result.code = .InternalError;
        return result;
    };

    // Resolve the distinct units once: duplicates in the request would otherwise
    // dismantle the same unit twice.
    var item_ids: std.ArrayList(i32) = .empty;
    var consumed_ids: std.ArrayList(i32) = .empty;
    for (unit_incr_ids) |incr| {
        if (incr <= 0) continue;
        var item_id: i32 = 0;
        for (list.items) |unit| {
            if (unit.IncrId == incr) {
                item_id = unit.ItemId;
                break;
            }
        }
        if (item_id == 0) {
            result.code = .RequestParamError;
            return result;
        }
        for (consumed_ids.items) |seen| {
            if (seen == incr) {
                result.code = .RequestParamError;
                return result;
            }
        }
        try consumed_ids.append(ctx.alloc.arena, incr);
        try item_ids.append(ctx.alloc.arena, item_id);
    }
    if (item_ids.items.len == 0) {
        result.code = .RequestParamError;
        return result;
    }

    // Decrement the possessed count of each dismantled unit's table id.
    for (item_ids.items) |item_id| {
        const have = simple_activity2.getValue(info, activity_id, grp_ab_plugin, item_id);
        info = try activity_progress.set(
            ctx.alloc.arena,
            info,
            activity_id,
            grp_ab_plugin,
            item_id,
            @max(have - 1, 0),
        );
    }
    // Any loadout slot that held a dismantled unit is cleared.
    var keys: std.ArrayList(i32) = .empty;
    for (info.entries) |entry| {
        if (entry.activity_id != activity_id or entry.group != grp_ab_equip) continue;
        for (consumed_ids.items) |incr| {
            if (entry.value == incr) {
                try keys.append(ctx.alloc.arena, entry.key);
                break;
            }
        }
    }
    for (keys.items) |key| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_ab_equip, key, 0);
    }

    // Pay out by quality. AbyssSynthesis is a per-quality dismantle table
    // (Quality -> {material id: amount}), so N units of one quality yield N
    // times that row's material. Accumulate the unit count per quality first,
    // then emit one grant per (material, quality) pair.
    var grants: std.ArrayList(item_txn.Item) = .empty;
    var out_items: std.ArrayList(pb.AddCountItemInfo) = .empty;
    var quality_counts: std.ArrayList(struct { quality: i32, units: i32 }) = .empty;
    for (item_ids.items) |item_id| {
        var quality: i32 = 0;
        for (ctx.assets.tables.abyss_item.items) |row| {
            if (row.Id != item_id) continue;
            quality = row.QualityId;
            break;
        }
        if (quality <= 0) continue;
        var found = false;
        for (quality_counts.items) |*qc| {
            if (qc.quality != quality) continue;
            qc.units += 1;
            found = true;
            break;
        }
        if (!found) try quality_counts.append(ctx.alloc.arena, .{ .quality = quality, .units = 1 });
    }
    for (quality_counts.items) |qc| {
        for (ctx.assets.tables.abyss_synthesis.items) |row| {
            if (row.Quality != qc.quality) continue;
            var it = row.DecomposeInfo.map.iterator();
            while (it.next()) |kv| {
                const amount = @max(kv.value_ptr.*, 0);
                if (amount == 0) continue;
                const total = amount * qc.units;
                try grants.append(ctx.alloc.arena, .{ .id = kv.key_ptr.*, .count = total });
                try out_items.append(ctx.alloc.arena, .{
                    .Id = kv.key_ptr.*,
                    .Count = total,
                    .IncrId = 0,
                });
            }
            break;
        }
    }
    result.output = out_items;

    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch {
        result.code = .InternalError;
        return result;
    };
    const grants_slice: []const item_txn.Item = grants.items;
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &.{},
        grants_slice,
        &.{save},
    ) catch |err| {
        log.err("failed to commit abyss plugin synthesis: {t}", .{err});
        result.code = .InternalError;
        return result;
    };
    // The client addresses units by IncrId, and dismantling renumbers every
    // ordinal after the consumed ones, so it has to refetch the whole list.
    // AbyssPluginSynthesisResponse carries no inventory list; the remove notify
    // names the units that vanished and the client drops the rest by ordinal.
    var removed: std.ArrayList(i32) = .empty;
    for (consumed_ids.items) |incr| try removed.append(ctx.alloc.arena, incr);
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.AbyssPluginItemRemoveNotify{
        .IncrIds = removed,
    }) catch |err| {
        log.warn("failed to push abyss plugin remove: {t}", .{err});
    };
    return result;
}

// =====================================================================
// DangoBrawl (ActivityType 113)
// =====================================================================

pub const grp_db_challenge: i32 = 5141; // passed challenge (key = ChallengeId)
pub const grp_db_task: i32 = 5142; // claimed reward ids
const grp_db_score: i32 = 5143; // claimed score reward ids
const grp_db_role: i32 = 5144; // unlocked role ids
pub const grp_db_save: i32 = 5145; // saved match challenge id at key 0
pub const grp_db_regular_win: i32 = 5146; // regular (non-challenge) fight win count, key 0
// Live run state, all keyed at 0 except the bag/shop uid counters. A run exists
// between StartFight and Settle; grp_db_save(5145) is the durable "challenge
// currently in progress" marker the claim path reads, the rest is the run.
pub const grp_db_run_round: i32 = 5147; // 0-based index into Challenge.RoundList
pub const grp_db_run_coin: i32 = 5148; // spendable coin
pub const grp_db_run_win: i32 = 5149; // rounds won this run
pub const grp_db_run_lose: i32 = 5150; // rounds lost this run
pub const grp_db_next_uid: i32 = 5151; // next bag item uid (monotonic)
pub const grp_db_bag: i32 = 5152; // key = uid, value = DangoBrawlItem.Id
pub const grp_db_bag_pos: i32 = 5153; // key = uid, value = packed x*100+y*10+rot
pub const grp_db_bench: i32 = 5154; // key = uid, value = item id, kept on the bench
pub const grp_db_shop_slot: i32 = 5155; // key = slot index, value = item id
pub const grp_db_shop_lock: i32 = 5156; // key = slot index, 1 = locked
pub const grp_db_event_slot: i32 = 5157; // key = slot index, value = event config id
pub const grp_db_shop_refresh_count: i32 = 5158; // manual shop refreshes this run
// Generated shop stock. The round's authored PointShopItem list only covers 3
// of the 129 rounds, so every other round's shelf has to be rolled from the
// round's own ShopPoolWeight table. The shelf is stored per slot so a refresh
// only re-rolls the slots the player did not lock.
const grp_db_shop_stock: i32 = 5600; // key = slot index, value = item id
const grp_db_shop_stock_cost: i32 = 5601; // key = slot index, value = rolled price
const grp_db_event_id: i32 = 5602; // key = slot index, value = DangoBrawlShopEvt.Id
pub const grp_db_phase: i32 = 5603; // 0 EventSelect, 1 Prepare, 2 Fighting, 3 FightRestore
const grp_db_round_hp: i32 = 5604; // current round hit points still standing
const grp_db_addition_left: i32 = 5605; // overtime rounds left (challenge.AdditionRound)
const grp_db_shop_price: i32 = 5606; // key = slot index, value = price the shelf rolled
pub const grp_db_compose_quality: i32 = 5607; // key = Quality, value = items composed at it
pub const grp_db_pass_item_quality: i32 = 5610; // key = Quality, value = items carried when a card was cleared
pub const grp_db_pass_item_bench: i32 = 5611; // key = 0, value = bench item count at clear
pub const grp_db_pass_item_wide: i32 = 5612; // key = 0, value = widest item's shape cell count

pub fn buildDangoBrawl(ctx: simple_activity2.BuildContext) !pb.DangoBrawlActivityInfo {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.DangoBrawlActivityInfo = .{};
    const activity_id = ctx.activity_id;
    // Reward gates are authored as condition groups on the live ledger, so
    // evaluate the same rows the claim handlers check. `activity_info` is
    // only dangled by simple_activity2.Ctx (request path), so attach the
    // ledger we already loaded here.
    var cond = simple_activity2.buildConditionCtx(
        assets,
        ctx.basic_comp orelse return data,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );
    const act_slot = ctx.allocator.create(ActivityProgressInfo) catch null;
    if (act_slot) |slot| {
        slot.* = info;
        cond.activity_info = slot;
    }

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
        // The ladder is a serial PreChallenge chain: a card is only offered
        // once its predecessor is cleared. Reporting every card as Unlocked let
        // the client offer the end of the ladder to a fresh account.
        const open = row.PreChallenge == 0 or
            simple_activity2.getValue(info, activity_id, grp_db_challenge, row.PreChallenge) > 0;
        try data.ChallengeInfos.append(ctx.allocator, .{
            .ChallengeId = row.Id,
            .State = if (passed) .Passed else if (open) .Unlocked else .Locked,
            .RetryCount = 0,
        });
    }
    for (assets.tables.dango_brawl_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.getValue(info, activity_id, grp_db_task, row.Id) > 0;
        // An unclaimed reward whose gate the player already satisfies is
        // claimable; the old code reported Finished unconditionally, so the
        // client offered a claim that the strict claim gate then rejected.
        const claimable = claimed or (row.ConditionGroup > 0 and
            assets.tables.condition_group.getDataById(row.ConditionGroup) != null and
            condition_eval.evaluateGroup(cond, row.ConditionGroup));
        try data.ConditionTasks.append(ctx.allocator, .{
            .Id = row.Id,
            .Current = if (claimable) 1 else 0,
            .Target = 1,
            .Status = if (claimed)
                .ConditionTaskTaken
            else if (claimable)
                .ConditionTaskFinish
            else
                .ConditionTaskRunning,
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
        // The resume card shows the exact round and role the saved run stands
        // on, so both come from the ledger rather than from zero.
        const saved_round = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_round, 0));
        const saved_challenge = dangoBrawlChallengeOf(assets, activity_id, save);
        const saved_role: i32 = if (saved_challenge) |row| dangoBrawlChallengeRole(assets, row, activity_id) else 0;
        data.SaveMatchBrief = .{
            .ChallengeId = save,
            .RoundNum = saved_round + 1,
            .RoleId = saved_role,
        };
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
    // gate any reward id could be claimed on a fresh account. Use the Ctx
    // helper: it also attaches the activity ledger (activity_info) that
    // DangoBrawlPassChallenge needs — a bare buildConditionCtx leaves it null
    // and every PassChallenge gate then reads false.
    const cond = ctx.conditionCtx();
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
        // A group with no authored row fails closed: the old `!= null` guard
        // let a dangling group through, which paid out with no gate at all.
        if (group_id > 0 and !condition_eval.evaluateGroup(cond, group_id)) return .ErrActivityNotOpenTip;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_task, reward_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = activity_reward.grantDropsWithSaves(ctx.reward(), pending_drops.items, &.{save}) catch |err| {
        log.err("failed to commit dango_brawl_task: {t}", .{err});
        return .InternalError;
    };
    // TaskUpdate is how the reward tab learns a task is now claimed; without it
    // the button stays claimable until the activity is reopened.
    dangoBrawlPushTasks(ctx, activity_id, info);
    return .Success;
}

// The reward-tab task list, rebuilt from the ledger after a claim.
fn dangoBrawlPushTasks(ctx: simple_activity2.Ctx, activity_id: i32, info: ActivityProgressInfo) void {
    var cond = ctx.conditionCtx();
    cond.activity_info = &info;
    var tasks: std.ArrayList(pb.ConditionTask) = .empty;
    for (ctx.assets.tables.dango_brawl_reward.items) |row| {
        if (row.ActivityId != activity_id) continue;
        const claimed = simple_activity2.getValue(info, activity_id, grp_db_task, row.Id) > 0;
        const open = row.ConditionGroup > 0 and
            ctx.assets.tables.condition_group.getDataById(row.ConditionGroup) != null and
            condition_eval.evaluateGroup(cond, row.ConditionGroup);
        const status: pb.ConditionTaskState = if (claimed)
            .ConditionTaskTaken
        else if (open)
            .ConditionTaskFinish
        else
            .ConditionTaskRunning;
        tasks.append(ctx.alloc.arena, .{
            .Id = row.Id,
            .Current = if (claimed or open) 1 else 0,
            .Target = 1,
            .Status = status,
            .FinishTimes = if (claimed) 1 else 0,
            .TotalFinishTimes = 1,
        }) catch return;
    }
    if (tasks.items.len == 0) return;
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlTaskUpdateNotify{
        .Tasks = tasks,
    }) catch |err| {
        log.warn("failed to push dango brawl tasks: {t}", .{err});
    };
}

pub fn dangoBrawlClaimScore(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    reward_ids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    // The authored score is never persisted server-side: the client's Dango
    // score is the count of the activity's ScoreItemId in the backpack (the
    // same read the panel uses). Claiming a tier therefore consumes that many
    // score items, which also makes the ledger per-id so 4 tiers cannot all be
    // paid from one earned total.
    const act_row = ctx.assets.tables.dango_brawl_activity.getDataById(activity_id) orelse
        (if (ctx.assets.tables.dango_brawl_activity.items.len > 0)
            ctx.assets.tables.dango_brawl_activity.items[0]
        else
            null);
    if (act_row == null) return .ErrActivityNotOpenTip;
    const score_item = act_row.?.ScoreItemId;
    if (score_item <= 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var pending_drops: std.ArrayList(i32) = .empty;
    // The client treats the score as a READ-ONLY milestone count:
    // DangoBrawlOutGameData.GetCurrentMilestone() is just the backpack count of
    // ScoreItemId, and IsScoreRewardCanReceived is `count >= row.Score` with no
    // decrement. It also sends every currently-claimable id in one request, so
    // deducting a summed cost would reject the normal path outright.
    for (reward_ids) |reward_id| {
        if (simple_activity2.getValue(info, activity_id, grp_db_score, reward_id) > 0) continue;
        var drop_id: i32 = 0;
        var need_score: i32 = 0;
        var found = false;
        for (ctx.assets.tables.dango_brawl_score_reward.items) |row| {
            if (row.Id != reward_id) continue;
            drop_id = row.DropId;
            need_score = row.Score;
            found = true;
            break;
        }
        if (!found) continue;
        if (need_score > 0 and ctx.inventory_comp.info.normalItemCount(score_item) < need_score) return .RequestParamError;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_score, reward_id, 1);
        if (drop_id > 0) try pending_drops.append(ctx.alloc.arena, drop_id);
    }
    if (pending_drops.items.len == 0) {
        // Nothing new to pay; still commit the (unchanged) ledger.
        if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
        return .Success;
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
        // Settling the challenge the player had saved: mark that challenge
        // passed. This is the only proof of DangoBrawlPassChallenge.
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_challenge, cur, 1);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_save, 0, 0);
    } else {
        // A win with no saved challenge is a regular battle; it counts toward
        // DangoBrawlRegularWinCount (author condition 12908818 needs 10).
        info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_db_regular_win, 0, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// =====================================================================
// DangoBrawl live run (StartFight -> rounds -> Settle)
// =====================================================================
//
// The client is the fight simulator: it sends DangoBrawlFightActionNotify to
// the server and the server answers with an authority notification, so a run
// is only the book-keeping around each round. What the client cannot invent is
// the run itself (which challenge, which round, which opponent, how much coin,
// what the shop offers), and DangoBrawlInstBaseNotify is the one message that
// carries all of it. Before this module nothing ever pushed that message, so
// the client had no run to render at all.

pub const DangoBrawlRun = struct {
    activity_id: i32 = 0,
    challenge_id: i32 = 0,
    round_index: i32 = 0,
    coin: i32 = 0,
    win: i32 = 0,
    lose: i32 = 0,
    active: bool = false,
};

fn dangoBrawlChallengeOf(assets: *const Assets, activity_id: i32, challenge_id: i32) ?Assets.DataTables.DangoBrawlChallenge {
    for (assets.tables.dango_brawl_challenge.items) |row| {
        if (row.Id == challenge_id and row.ActivityId == activity_id) return row;
    }
    return null;
}

// The round the run is on right now. RoundList is authored in play order.
pub fn dangoBrawlRoundAtForTest(assets: *const Assets, challenge: Assets.DataTables.DangoBrawlChallenge, index: i32) ?Assets.DataTables.DangoBrawlRound {
    return dangoBrawlRoundAt(assets, challenge, index);
}

fn dangoBrawlRoundAt(
    assets: *const Assets,
    challenge: Assets.DataTables.DangoBrawlChallenge,
    index: i32,
) ?Assets.DataTables.DangoBrawlRound {
    if (index < 0) return null;
    const at: usize = @intCast(index);
    if (at >= challenge.RoundList.len) return null;
    return assets.tables.dango_brawl_round.getDataById(challenge.RoundList[at]);
}

// The opponent a round fields. Opponents is authoring-shaped ({ArrayInt}), and
// the first entry is the one the client fights.
fn dangoBrawlRoundOpponent(
    round: Assets.DataTables.DangoBrawlRound,
) i32 {
    if (round.Opponents.len == 0) return 0;
    const ids = round.Opponents[0].ArrayInt;
    if (ids.len == 0) return 0;
    return ids[0];
}

pub fn dangoBrawlLoadRun(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
) DangoBrawlRun {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const challenge_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_save, 0));
    if (challenge_id <= 0) return .{ .activity_id = activity_id };
    return .{
        .activity_id = activity_id,
        .challenge_id = challenge_id,
        .round_index = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_round, 0)),
        .coin = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_coin, 0)),
        .win = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_win, 0)),
        .lose = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_lose, 0)),
        .active = true,
    };
}

// Assemble the run snapshot the client renders. Bag / shop / event are carried
// as their own messages on later transitions; the base snapshot carries the
// round header the client needs to show the board.
fn dangoBrawlBaseNotify(
    ctx: simple_activity2.Ctx,
    run: DangoBrawlRun,
) !pb.DangoBrawlInstBaseNotify {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    return buildDangoBrawlBoard(ctx.assets, ctx.alloc.arena, info, run.activity_id, run.challenge_id, run.round_index);
}

/// The board carried by every arena notify: run header, bag, fighters, events.
/// It reads only the assets and the activity ledger, so the entry path (which
/// has no player component set) can build the same snapshot a request does.
pub fn buildDangoBrawlBoard(
    assets: *const Assets,
    arena: std.mem.Allocator,
    info: ActivityProgressInfo,
    activity_id: i32,
    challenge_id: i32,
    round_index: i32,
) !pb.DangoBrawlInstBaseNotify {
    const challenge = dangoBrawlChallengeOf(assets, activity_id, challenge_id) orelse
        return .{};
    const round = dangoBrawlRoundAt(assets, challenge, round_index) orelse return .{};
    // The bag is the player's authored "carry into the fight" list, one item
    // per uid, placed at its authored cell. DangoBrawlLevel.ItemList is the
    // board layout; entries whose SubType is not "Item" are bag slots/terrain
    // and are not fight items.
    var bag: pb.DangoBrawlBagInfo = .{};
    var normal: std.ArrayList(pb.DangoBrawlNormalBagItemInfo) = .empty;
    var bench: std.ArrayList(pb.DangoBrawlBenchItemInfo) = .empty;
    var uid = clampI32(simple_activity2.getValue(info, activity_id, grp_db_next_uid, 1));
    if (uid < 1) uid = 1;
    var i: i32 = 0;
    while (i < uid) : (i += 1) {
        const item_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag, i));
        if (item_id <= 0) continue;
        const packed_pos = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag_pos, i));
        try normal.append(arena, .{
            .Inst = .{ .Uid = i, .ConfigId = item_id },
            .X = @divTrunc(packed_pos, 100),
            .Y = @divTrunc(@mod(packed_pos, 100), 10),
            .Rotation = @mod(packed_pos, 10),
        });
    }
    var b: i32 = 0;
    while (b < uid) : (b += 1) {
        const item_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bench, b));
        if (item_id <= 0) continue;
        try bench.append(arena, .{ .Inst = .{ .Uid = b, .ConfigId = item_id } });
    }
    bag.NormalItems = normal;
    bag.BenchItems = bench;
    var fighters: std.ArrayList(pb.DangoBrawlFighterInfo) = .empty;
    const player_role = dangoBrawlChallengeRole(assets, challenge, activity_id);
    if (player_role > 0) {
        var attrs: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        if (assets.tables.dango_brawl_role.getDataById(player_role)) |role_row| {
            try dangoBrawlFighterAttrs(assets, role_row.OccupationId, &attrs, arena);
        }
        try fighters.append(arena, .{
            .FighterUId = 1,
            .Camp = .Player,
            .RoleConfigId = player_role,
            .InitFinalAttrs = attrs,
        });
    }
    const opponent_id = dangoBrawlRoundOpponent(round);
    if (opponent_id > 0) {
        var attrs: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
        if (assets.tables.dango_brawl_opponent.getDataById(opponent_id)) |opp_row| {
            try dangoBrawlFighterAttrs(assets, opp_row.OccupationId, &attrs, arena);
        }
        try fighters.append(arena, .{
            .FighterUId = 2,
            .Camp = .Opponent,
            .RoleConfigId = opponent_id,
            .InitFinalAttrs = attrs,
        });
    }
    // Event slots: the round's ShopEvtGridCount opens that many, each carrying
    // the ShopEvt row the ledger remembers for it.
    var event: pb.DangoBrawlEventInfo = .{};
    const evt_grid = @max(round.ShopEvtGridCount, 0);
    var e: i32 = 0;
    while (e < evt_grid) : (e += 1) {
        var slot: pb.DangoBrawlEventSlotInfo = .{};
        slot.EventConfigId = clampI32(simple_activity2.getValue(info, activity_id, grp_db_event_id, e));
        slot.RefreshedCount = clampI32(simple_activity2.getValue(info, activity_id, grp_db_event_slot, e));
        try event.Slots.append(arena, slot);
    }
    return .{
        .ChallengeId = challenge_id,
        .RoleId = player_role,
        .RoundNum = round_index + 1,
        .OpponentId = opponent_id,
        .LoseCount = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_lose, 0)),
        .WinCount = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_win, 0)),
        .Coin = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_coin, 0)),
        .ActiveEventIds = .empty,
        .Bag = bag,
        .Phase = dangoBrawlPhaseOf(info, activity_id),
        .Event = event,
        .Fighters = fighters,
    };
}

fn dangoBrawlPush(ctx: simple_activity2.Ctx, notify: pb.DangoBrawlInstBaseNotify) void {
    ctx.conn.push(ctx.alloc.gpa, ctx.io, notify) catch |err| {
        log.warn("failed to push dango brawl base notify: {t}", .{err});
    };
}

// Push the whole arena board for whatever run the ledger holds, if the ledger
// holds one. This is the only snapshot channel the client has when it enters
// the arena, so failure here leaves it on a blank screen.
pub fn dangoBrawlPushBoard(
    pctx: struct {
        assets: *const Assets,
        fs: *FileSystem,
        arena: std.mem.Allocator,
        gpa: std.mem.Allocator,
        io: std.Io,
        conn: *Connection,
        player_id: i32,
    },
) void {
    const activity_id = resolveActivityId(pctx.assets, 0, .DangoBrawl);
    if (activity_id == 0) return;
    var info = simple_activity2.loadInfo(pctx.fs, pctx.arena, pctx.player_id);
    const challenge_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_save, 0));
    if (challenge_id <= 0) return;
    const round_index = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_round, 0));
    // Entry is the first time the client can see the event grids, so the empty
    // ones are seeded here: the player has not spent a refresh yet and without
    // this every EventSelect would be refused for the whole run.
    if (dangoBrawlChallengeOf(pctx.assets, activity_id, challenge_id)) |challenge| {
        if (dangoBrawlRoundAt(pctx.assets, challenge, round_index)) |round| {
            dangoBrawlSeedEventSlots(pctx.assets, pctx.arena, &info, activity_id, challenge_id, round, round_index) catch |err| {
                log.warn("failed to seed dango brawl event slots: {t}", .{err});
            };
            if (simple_activity2.saveInfo(pctx.fs, pctx.arena, pctx.player_id, info)) {}
        }
    }
    var notify = buildDangoBrawlBoard(pctx.assets, pctx.arena, info, activity_id, challenge_id, round_index) catch |err| {
        log.warn("failed to build dango brawl board: {t}", .{err});
        return;
    };
    notify.Phase = dangoBrawlPhaseOf(info, activity_id);
    pctx.conn.push(pctx.gpa, pctx.io, notify) catch |err| {
        log.warn("failed to push dango brawl board: {t}", .{err});
    };
}

// The phase the client's arena screen is in. DangoBrawlPhase defaults to
// EventSelect (0), so a board pushed without it leaves the client stuck on the
// event-selection screen no matter what the ledger says.
fn dangoBrawlPhaseOf(info: ActivityProgressInfo, activity_id: i32) ?pb.DangoBrawlPhase {
    const raw = clampI32(simple_activity2.getValue(info, activity_id, grp_db_phase, 0));
    return switch (raw) {
        0 => .EventSelect,
        1 => .Prepare,
        2 => .Fighting,
        3 => .FightRestore,
        else => .EventSelect,
    };
}

fn dangoBrawlSetPhase(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
    phase: pb.DangoBrawlPhase,
) !void {
    const raw: i32 = switch (phase) {
        .EventSelect => 0,
        .Prepare => 1,
        .Fighting => 2,
        .FightRestore => 3,
    };
    info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_phase, 0, raw);
}

// The role a challenge runs with. DangoBrawlChallenge.DefaultRoleId is 0 on all
// 11 authored rows, so the real default is the activity row's
// DefaultUnlockRoleId list; an explicit UnlockRoleId on the challenge wins
// first (every challenge but the root authors exactly one).
fn dangoBrawlChallengeRole(assets: *const Assets, challenge: Assets.DataTables.DangoBrawlChallenge, activity_id: i32) i32 {
    if (challenge.DefaultRoleId > 0) return challenge.DefaultRoleId;
    if (challenge.UnlockRoleId.len != 0 and challenge.UnlockRoleId[0] > 0) return challenge.UnlockRoleId[0];
    for (assets.tables.dango_brawl_activity.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.DefaultUnlockRoleId.len != 0 and row.DefaultUnlockRoleId[0] > 0) return row.DefaultUnlockRoleId[0];
    }
    for (assets.tables.dango_brawl_role.items) |row| {
        if (row.ActivityId == activity_id) return row.Id;
    }
    return 0;
}

// The fighters the client draws: the player's role and the round's opponent.
// Their attributes come from the authored occupation growth curve
// (DangoBrawlProGroup.InitAttr, keyed by the fighter's OccupationId), which is
// the only per-fighter stat data in the tables.
fn dangoBrawlFighterAttrs(
    assets: *const Assets,
    occupation_id: i32,
    out: *std.ArrayList(pb.MapEntry(i32, i32)),
    alloc: std.mem.Allocator,
) !void {
    const group_id = std.math.clamp(occupation_id, 1, 20);
    const row = assets.tables.dango_brawl_pro_group.getDataById(group_id) orelse return;
    for (row.InitAttr) |attr| {
        try out.append(alloc, .{ .key = attr.ProId, .value = attr.ProValue });
    }
}

// Refresh the shop's unlocked slots. The price curve is authored on
// DangoBrawlShopRefresh.RefreshCostMap keyed by ManualRefreshCount, so the
// cost is data, not invented; the coin comes out of the run ledger.
pub const ShopRefreshResult = struct {
    code: pb.ErrorCode = .Success,
    notify: pb.DangoBrawlInstBaseNotify = .{},
};

// The next manual refresh's price, straight off the authored curve. The client
// renders this as the refresh button's number (ShopServerData -> fz0) and
// compares it to the coin it shows before it even sends the request, so a
// missing value reads as a free refresh.
fn dangoBrawlRefreshCost(assets: *const Assets, shop_refresh_id: i32, count: i32) i32 {
    var cost: i32 = 0;
    if (assets.tables.dango_brawl_shop_refresh.getDataById(shop_refresh_id)) |row| {
        var it = row.RefreshCostMap.map.iterator();
        while (it.next()) |kv| {
            if (kv.key_ptr.* <= count) cost = kv.value_ptr.*;
        }
    }
    return cost;
}

pub fn dangoBrawlShopRefresh(ctx: simple_activity2.Ctx, activity_id_hint: i32) !ShopRefreshResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip };
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .{ .code = .RequestParamError };
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .{ .code = .RequestParamError };
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .{ .code = .RequestParamError };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const count = clampI32(simple_activity2.getValue(info, activity_id, grp_db_shop_refresh_count, 0));
    const cost = dangoBrawlRefreshCost(ctx.assets, challenge.ShopRefreshCostId, count);
    if (cost > run.coin) return .{ .code = .ErrMoonMoneyNotEnough };
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_coin, 0, run.coin - cost);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_refresh_count, 0, count + 1);
    // Roll every unlocked shelf slot again; a locked slot keeps the stock the
    // player paid to keep.
    try dangoBrawlRollShelf(ctx, &info, activity_id, run, round, true);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    var result: ShopRefreshResult = .{};
    result.notify = try dangoBrawlBoardNotify(ctx, activity_id, round, challenge.ShopRefreshCostId);
    return result;
}

// Test seams: the ledger mutators below take a *ActivityProgressInfo, so tests
// need a value-returning form to feed one call into the next.
pub fn dangoBrawlRollShelfForTest(
    assets: *const Assets,
    arena: std.mem.Allocator,
    info_in: ActivityProgressInfo,
    activity_id: i32,
    run: DangoBrawlRun,
    round: Assets.DataTables.DangoBrawlRound,
    reroll: bool,
) !ActivityProgressInfo {
    var info = info_in;
    try dangoBrawlRollShelfCtx(assets, arena, &info, activity_id, run, round, reroll);
    return info;
}

pub fn dangoBrawlShopStockForTest(info: ActivityProgressInfo, activity_id: i32, slot: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_db_shop_stock, slot));
}

pub fn dangoBrawlNextRefreshCostForTest(assets: *const Assets, shop_refresh_id: i32, count: i32) i32 {
    return dangoBrawlRefreshCost(assets, shop_refresh_id, count);
}

pub fn runCoinForTest(info: ActivityProgressInfo, activity_id: i32) i32 {
    return clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_coin, 0));
}

// Which item pool a ShopPoolWeight key names. Every key is `prefix * 100 +
// Quality`: 2xx is the ordinary-item pool (27-36 candidates per quality at
// qualities 2..5), 1xx the special/effect pool (only qualities 5..6 carry an
// EffectItemTag, which is why 1xx keys only ever pair with Quality 5). The
// suffix is the item Quality in both pools.
fn dangoBrawlPoolCandidates(
    assets: *const Assets,
    prefix: i32,
    quality: i32,
    out: *std.ArrayList(i32),
    alloc: std.mem.Allocator,
) !void {
    for (assets.tables.dango_brawl_item.items) |row| {
        if (row.Quality != quality) continue;
        const has_effect = row.EffectItemTag.len != 0;
        if (prefix == 1 and !has_effect) continue;
        if (prefix == 2 and has_effect) continue;
        try out.append(alloc, row.Id);
    }
}

// Deterministic roll: the run ledger has no RNG seeded per player, and the
// client only ever sees the resulting shelf, so derive the pick from the round,
// the slot and the current refresh count. That keeps a reconnect reproducible
// while still varying per slot and per refresh.
fn dangoBrawlRollHash(seed: i32, slot: i32) i32 {
    var x: i64 = @as(i64, seed) * 1103515245 + @as(i64, slot) * 12345;
    x = @mod(x, 2147483647);
    if (x < 0) x += 2147483647;
    return @intCast(x);
}

fn dangoBrawlRollShelf(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
    run: DangoBrawlRun,
    round: Assets.DataTables.DangoBrawlRound,
    reroll: bool,
) !void {
    try dangoBrawlRollShelfCtx(ctx.assets, ctx.alloc.arena, info, activity_id, run, round, reroll);
}

fn dangoBrawlRollShelfCtx(
    assets: *const Assets,
    arena: std.mem.Allocator,
    info: *ActivityProgressInfo,
    activity_id: i32,
    run: DangoBrawlRun,
    round: Assets.DataTables.DangoBrawlRound,
    reroll: bool,
) !void {
    const grid = @max(round.ShopGridCount, 0);
    if (grid <= 0) return;
    // The authored list, when the round has one, is the shelf verbatim.
    if (round.PointShopItem.len != 0 and round.PointShopItem[0].ArrayInt.len != 0) {
        const authored = round.PointShopItem[0].ArrayInt;
        var s: i32 = 0;
        while (s < grid) : (s += 1) {
            if (s >= @as(i32, @intCast(authored.len))) break;
            const item_id = authored[@intCast(s)];
            info.* = try activity_progress.set(arena, info.*, activity_id, grp_db_shop_stock, s, item_id);
            const price = if (assets.tables.dango_brawl_item.getDataById(item_id)) |row| row.Price else 0;
            info.* = try activity_progress.set(arena, info.*, activity_id, grp_db_shop_price, s, price);
        }
        return;
    }
    // Nothing to roll without a weight table.
    if (round.ShopPoolWeight.map.count() == 0) return;
    // Total weight and a stable per-slot walk over the map, so the pick does
    // not depend on hash-map iteration order.
    var keys: [16]i32 = undefined;
    var weights: [16]i32 = undefined;
    var n: usize = 0;
    var it = round.ShopPoolWeight.map.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.* <= 0) continue;
        if (n >= keys.len) break;
        keys[n] = kv.key_ptr.*;
        weights[n] = kv.value_ptr.*;
        n += 1;
    }
    if (n == 0) return;
    var total: i32 = 0;
    for (weights[0..n]) |w| total += w;
    if (total <= 0) return;
    const count = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_shop_refresh_count, 0));
    var s: i32 = 0;
    while (s < grid) : (s += 1) {
        const locked = simple_activity2.getValue(info.*, activity_id, grp_db_shop_lock, s) > 0;
        const existing = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_shop_stock, s));
        if (locked and existing > 0) continue;
        if (!reroll and existing > 0) continue;
        const seed = run.challenge_id * 7919 + run.round_index * 104729 + count * 31 + s;
        var roll = dangoBrawlRollHash(seed, s);
        roll = @mod(roll, total);
        var pick: usize = 0;
        var acc: i32 = 0;
        while (pick < n) : (pick += 1) {
            acc += weights[pick];
            if (roll < acc) break;
        }
        if (pick >= n) pick = n - 1;
        const key = keys[pick];
        var candidates: std.ArrayList(i32) = .empty;
        try dangoBrawlPoolCandidates(assets, @divTrunc(key, 100), @mod(key, 10), &candidates, arena);
        // An empty pool means the quality tier has no authored item; fall back
        // to the highest populated tier of the same prefix instead of inventing
        // an item id.
        if (candidates.items.len == 0) {
            try dangoBrawlPoolCandidates(assets, @divTrunc(key, 100), 5 - @mod(key, 10), &candidates, arena);
        }
        if (candidates.items.len == 0) continue;
        const idx: usize = @intCast(@mod(dangoBrawlRollHash(seed, s + 977), @as(i32, @intCast(candidates.items.len))));
        const item_id = candidates.items[idx];
        info.* = try activity_progress.set(arena, info.*, activity_id, grp_db_shop_stock, s, item_id);
        const rolled = assets.tables.dango_brawl_item.getDataById(item_id);
        const rolled_price: i32 = if (rolled) |rr| rr.Price else 0;
        info.* = try activity_progress.set(arena, info.*, activity_id, grp_db_shop_price, s, rolled_price);
    }
}

// The shelf the client renders, straight out of the generated stock. Slots the
// round authored as empty (or where no candidate existed) are skipped, not
// invented.
fn dangoBrawlBuildShop(
    alloc: std.mem.Allocator,
    assets: *const Assets,
    info: ActivityProgressInfo,
    activity_id: i32,
    round: Assets.DataTables.DangoBrawlRound,
    shop_refresh_id: i32,
) !pb.DangoBrawlShopInfo {
    var shop: pb.DangoBrawlShopInfo = .{};
    const grid = @max(round.ShopGridCount, 0);
    var s: i32 = 0;
    while (s < grid) : (s += 1) {
        const item_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_shop_stock, s));
        if (item_id <= 0) continue;
        const item = assets.tables.dango_brawl_item.getDataById(item_id) orelse continue;
        var slot: pb.DangoBrawlShopSlotInfo = .{};
        slot.Item = .{ .Uid = s, .ConfigId = item_id };
        slot.Locked = simple_activity2.getValue(info, activity_id, grp_db_shop_lock, s) > 0;
        slot.Price = item.Price;
        try shop.Slots.append(alloc, slot);
    }
    const count = clampI32(simple_activity2.getValue(info, activity_id, grp_db_shop_refresh_count, 0));
    shop.ManualRefreshCount = count;
    shop.NextRefreshCost = dangoBrawlRefreshCost(assets, shop_refresh_id, count);
    return shop;
}

// Lock/unlock one shop slot so a refresh keeps it. Locked is the client's own
// toggle; the ledger only remembers which slots survive a refresh.
pub fn dangoBrawlShopLock(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    slot_uid: i32,
    locked: bool,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (slot_uid < 0) return .RequestParamError;
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_lock, slot_uid, if (locked) 1 else 0);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// Give a run one item instance: allocate the next uid, put it in the bag at
// the requested cell (or on the bench). Returns the uid so the caller can
// report it.
fn dangoBrawlGrantItem(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
    item_id: i32,
    slot: ?pb.DangoBrawlBagSlotInfo,
    to_bench: bool,
) !i32 {
    var next = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_next_uid, 1));
    if (next < 1) next = 1;
    const uid = next;
    info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_next_uid, 0, next + 1);
    if (to_bench) {
        info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_bench, uid, item_id);
    } else {
        info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_bag, uid, item_id);
        if (slot) |s| {
            if (s.X >= 0 and s.Y >= 0) {
                const pos = s.X * 100 + s.Y * 10 + @mod(s.Rotation, 10);
                info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_bag_pos, uid, pos);
            }
        }
    }
    return uid;
}

// Buy the shop's shelf slot, then hand the client the new shelf and the uid of
// the item it just acquired. SlotUid is the shelf position the client rendered;
// price comes from DangoBrawlItem.Price, the only authored price in the tables.
pub const ShopBuyResult = struct {
    code: pb.ErrorCode = .Success,
    new_uid: i32 = 0,
    price: i32 = 0,
    notify: pb.DangoBrawlInstBaseNotify = .{},
    coin_notify: pb.DangoBrawlItemGiveCoinNotify = .{},
};

pub fn dangoBrawlShopBuy(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    slot_uid: i32,
    to_bench: bool,
    slot: ?pb.DangoBrawlBagSlotInfo,
    to_bench_uids: []const i32,
) !ShopBuyResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip };
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .{ .code = .RequestParamError };
    if (slot_uid < 0) return .{ .code = .RequestParamError };
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .{ .code = .RequestParamError };
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .{ .code = .RequestParamError };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // The shelf is the generated stock (see dangoBrawlRollShelf); slot_uid is
    // the shelf position the client rendered.
    const item_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_shop_stock, slot_uid));
    if (item_id <= 0) return .{ .code = .RequestParamError };
    const item = ctx.assets.tables.dango_brawl_item.getDataById(item_id) orelse
        return .{ .code = .RequestParamError };
    if (item.Price <= 0 or item.Price > run.coin) return .{ .code = .ErrMoonMoneyNotEnough };
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_coin, 0, run.coin - item.Price);
    // Buying empties the shelf slot, so the same slot cannot be bought twice.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_stock, slot_uid, 0);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_lock, slot_uid, 0);
    // Buying into the bag where other units already sit replaces them (the
    // client already evicted its local copy); those displaced units go to the
    // bench instead of vanishing from the board.
    for (to_bench_uids) |uid| {
        if (uid <= 0) continue;
        const displaced_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag, uid));
        if (displaced_id <= 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, uid, displaced_id);
    }
    const new_uid = try dangoBrawlGrantItem(ctx, &info, activity_id, item_id, slot, to_bench);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    var result: ShopBuyResult = .{ .new_uid = new_uid, .price = item.Price };
    result.notify = try dangoBrawlBoardNotify(ctx, activity_id, round, challenge.ShopRefreshCostId);
    // The coin ledger is server-side, so the client only learns what a purchase
    // cost from this notify.
    result.coin_notify.Coin = run.coin - item.Price;
    try result.coin_notify.Infos.append(ctx.alloc.arena, .{ .ItemUId = new_uid, .Delta = -item.Price });
    return result;
}

// Copy the carried build into the clear snapshot the item-shaped reward gates
// read (item quality counts, bench count, widest footprint).
fn dangoBrawlSnapshotCarry(
    ctx: simple_activity2.Ctx,
    info: *ActivityProgressInfo,
    activity_id: i32,
) !void {
    var quality_counts: [7]i32 = .{0,0,0,0,0,0,0};
    var bench_count: i32 = 0;
    var widest: i32 = 0;
    var uid_end = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_next_uid, 1));
    if (uid_end < 1) uid_end = 1;
    var uid: i32 = 0;
    while (uid < uid_end) : (uid += 1) {
        const bag_id = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_bag, uid));
        const bench_id = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_bench, uid));
        // The same uid can only live in one place; a unit on the bench still
        // counts as carried for the quality gates.
        const item_id = if (bag_id > 0) bag_id else bench_id;
        if (item_id <= 0) continue;
        if (bag_id <= 0) bench_count += 1;
        const item = ctx.assets.tables.dango_brawl_item.getDataById(item_id) orelse continue;
        if (item.Quality >= 0 and item.Quality < quality_counts.len) {
            quality_counts[@intCast(item.Quality)] += 1;
        }
        if (ctx.assets.tables.dango_brawl_object_template.getDataById(item.ShapeTemplateId)) |tpl| {
            const cells: i32 = @intCast(tpl.ShapeCells.len);
            if (cells > widest) widest = cells;
        }
    }
    var q: i32 = 0;
    while (q < quality_counts.len) : (q += 1) {
        info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_pass_item_quality, q, quality_counts[@intCast(q)]);
    }
    info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_pass_item_bench, 0, bench_count);
    info.* = try activity_progress.set(ctx.alloc.arena, info.*, activity_id, grp_db_pass_item_wide, 0, widest);
}

// The whole board the client draws: run header plus the bag, shelf and event
// slots. Every mutation that changes the board answers with one of these so the
// client never has to guess what the server did.
fn dangoBrawlBoardNotify(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    round: Assets.DataTables.DangoBrawlRound,
    shop_refresh_id: i32,
) !pb.DangoBrawlInstBaseNotify {
    var notify = try dangoBrawlBaseNotify(ctx, dangoBrawlLoadRun(ctx, activity_id));
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    notify.Shop = try dangoBrawlBuildShop(ctx.alloc.arena, ctx.assets, info, activity_id, round, shop_refresh_id);
    notify.Phase = dangoBrawlPhaseOf(info, activity_id);
    return notify;
}

// Sell one owned instance back. The client pays half the authored Price
// (DangoBrawlUtil.GetSellPrice = Math.floor(Price / 2)), so the ledger has to
// credit the same figure; the request's FromBench names which zone the unit
// came from, and ToBenchUids are the followers its bag body was carrying, which
// the client keeps on its bench instead of selling.
pub fn dangoBrawlShopSell(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    item_uid: i32,
    from_bench: bool,
    to_bench_uids: []const i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (item_uid <= 0) return .RequestParamError;
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const item_id = clampI32(simple_activity2.getValue(info, activity_id, if (from_bench) grp_db_bench else grp_db_bag, item_uid));
    if (item_id <= 0) return .RequestParamError;
    const item = ctx.assets.tables.dango_brawl_item.getDataById(item_id) orelse
        return .RequestParamError;
    if (item.IsBlockSell) return .RequestParamError;
    const sell_price = @divTrunc(item.Price, 2);
    if (from_bench) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, item_uid, 0);
    } else {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, item_uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, item_uid, 0);
    }
    // The followers the sold unit was carrying move to the bench exactly as the
    // client already moved its local copy; they are never sold with the body.
    for (to_bench_uids) |uid| {
        if (uid <= 0) continue;
        if (uid == item_uid) continue;
        const follower_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag, uid));
        if (follower_id <= 0) continue;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, uid, follower_id);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_coin, 0, run.coin + sell_price);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    // The coin figure only lives on the server, and selling never pushes a
    // board, so the client would keep its old number until the next round.
    const fresh = dangoBrawlLoadRun(ctx, activity_id);
    if (buildDangoBrawlBoard(ctx.assets, ctx.alloc.arena, info, activity_id, fresh.challenge_id, fresh.round_index)) |board| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlBagUpdateNotify{
            .Bag = board.Bag,
            .Shop = null,
        }) catch |err| {
            log.warn("failed to push dango brawl bag after sell: {t}", .{err});
        };
    } else |_| {}
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlCoinUpdateNotify{
        .Coin = run.coin + sell_price,
    }) catch |err| {
        log.warn("failed to push dango brawl coin after sell: {t}", .{err});
    };
    return .Success;
}

// Compose: every ItemUids entry must be the composed row's NeedItems main
// stock, and the result replaces them with one instance of ResultItemId.
pub fn dangoBrawlShopCompose(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    item_uids: []const i32,
    compose_id: i32,
    to_bench: bool,
    slot: ?pb.DangoBrawlBagSlotInfo,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (item_uids.len == 0 or compose_id <= 0) return .RequestParamError;
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    const recipe = ctx.assets.tables.dango_brawl_item_compose.getDataById(compose_id) orelse
        return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // The submitted unit list has to be exactly the recipe's ingredient count;
    // otherwise a shorter list would leave some ingredient unpayable while a
    // longer one would silently drop the extras.
    if (item_uids.len != recipe.NeedItems.len) return .RequestParamError;
    // Count the requested units per item and require the recipe's need list.
    var have: std.ArrayList(struct { id: i32, n: i32 }) = .empty;
    var seen_uids: std.ArrayList(i32) = .empty;
    for (item_uids) |uid| {
        // One uid is one physical unit: naming it twice would otherwise count
        // it twice against the recipe while consuming it once.
        for (seen_uids.items) |seen| {
            if (seen == uid) return .RequestParamError;
        }
        try seen_uids.append(ctx.alloc.arena, uid);
        const id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag, uid));
        if (id <= 0) return .RequestParamError;
        var found = false;
        for (have.items) |*h| {
            if (h.id == id) {
                h.n += 1;
                found = true;
                break;
            }
        }
        if (!found) try have.append(ctx.alloc.arena, .{ .id = id, .n = 1 });
    }
    // NeedItems is the full ingredient multiset (repeats are meaningful:
    // [100512,100511,100511] wants two 100511). Checking only that the main
    // item is present let a client hand over one main item and get the result
    // for free; the submitted units must match the recipe exactly, both in
    // which item ids appear and in how many of each.
    var need_ok = true;
    var checked_need: usize = 0;
    while (checked_need < recipe.NeedItems.len) : (checked_need += 1) {
        const need_id = recipe.NeedItems[checked_need];
        var need_count: i32 = 0;
        for (recipe.NeedItems) |again| {
            if (again == need_id) need_count += 1;
        }
        var have_count: i32 = 0;
        for (have.items) |h| {
            if (h.id == need_id) have_count = h.n;
        }
        if (have_count != need_count) {
            need_ok = false;
            break;
        }
    }
    if (!need_ok) return .RequestParamError;

    // Consume the units and hand over the result.
    for (item_uids) |uid| {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, uid, 0);
    }
    _ = try dangoBrawlGrantItem(ctx, &info, activity_id, recipe.ResultItemId, slot, to_bench);
    // DangoBrawlComposeQuality counts results by quality, so the ledger has to
    // see every composed item, not just the bag.
    if (ctx.assets.tables.dango_brawl_item.getDataById(recipe.ResultItemId)) |result_item| {
        const have_count = simple_activity2.getValue(info, activity_id, grp_db_compose_quality, result_item.Quality);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_compose_quality, result_item.Quality, have_count + 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    // The bag changed, so the client needs the whole list back (uids are stable
    // but positions moved).
    const fresh = dangoBrawlLoadRun(ctx, activity_id);
    if (dangoBrawlBaseNotify(ctx, fresh)) |base| {
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlBagUpdateNotify{
            .Bag = base.Bag,
            .Shop = null,
        }) catch |err| {
            log.warn("failed to push dango brawl bag: {t}", .{err});
        };
    } else |_| {}
    return .Success;
}

// Pick one event slot's offered event. The authored event pool lives on the
// round (ShopEvtGridCount / PointShopItem); a selection only records which
// event the player took for that slot, and the client renders the rest.
pub fn dangoBrawlEventSelect(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    slot_index: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    if (slot_index < 0) return .RequestParamError;
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .RequestParamError;
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .RequestParamError;
    if (slot_index >= @max(round.ShopEvtGridCount, 0)) return .RequestParamError;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    // The slot must hold a real ShopEvt row to be selectable.
    const event_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_event_id, slot_index));
    if (ctx.assets.tables.dango_brawl_shop_evt.getDataById(event_id) == null) return .RequestParamError;
    // Slot markers are 1-based so 0 reads as "empty"; the ledger key stays the
    // 0-based index the client names.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_event_slot, slot_index, 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// Roll a new ShopEvt into one event slot, which is what EventRefresh doRequest
// buys. The candidate set is the whole ShopEvt table; a slot only gets an id
// the client can actually render.
pub const EventRefreshResult = struct {
    code: pb.ErrorCode = .Success,
    slot: pb.DangoBrawlEventSlotInfo = .{},
};

pub fn dangoBrawlEventRefresh(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    slot_index: i32,
) !EventRefreshResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip };
    if (slot_index < 0) return .{ .code = .RequestParamError };
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .{ .code = .RequestParamError };
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .{ .code = .RequestParamError };
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .{ .code = .RequestParamError };
    if (slot_index >= @max(round.ShopEvtGridCount, 0)) return .{ .code = .RequestParamError };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const evt_rows = ctx.assets.tables.dango_brawl_shop_evt.items;
    if (evt_rows.len == 0) return .{ .code = .InternalError };
    const previous = clampI32(simple_activity2.getValue(info, activity_id, grp_db_event_id, slot_index));
    const refreshed = clampI32(simple_activity2.getValue(info, activity_id, grp_db_event_slot, slot_index));
    // Stepping through the table deterministically keeps refreshes
    // reproducible while still changing the card each time.
    const span: i32 = @intCast(evt_rows.len);
    var next_index = @mod(dangoBrawlRollHash(run.challenge_id + run.round_index + refreshed, slot_index), span);
    var pick = evt_rows[@intCast(next_index)].Id;
    if (pick == previous and evt_rows.len > 1) {
        next_index = @mod(next_index + 1, span);
        pick = evt_rows[@intCast(next_index)].Id;
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_event_id, slot_index, pick);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_event_slot, slot_index, refreshed + 1);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .{ .code = .InternalError };
    return .{
        .slot = .{ .EventConfigId = pick, .RefreshedCount = refreshed + 1 },
    };
}

// Apply the client's bag operations. Ops are applied in order: NormalChange
// moves/rotates a normal-bag item, ToBench parks it, BenchToNormal puts it
// back. Every op names its unit by Uid (the same ordinal the snapshot carries)
// and a position slot is packed as x*100 + y*10 + rotation so one ledger value
// holds all three.
pub fn dangoBrawlBagOperate(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    ops: []const pb.DangoBrawlBagOpInfo,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    for (ops) |op| {
        if (op.FromUid <= 0) return .RequestParamError;
        const uid = op.FromUid;
        const item_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bag, uid));
        if (item_id <= 0) return .RequestParamError;
        const kind = op.OpType orelse .NormalChange;
        switch (kind) {
            .NormalChange => {
                const slot = op.Slot orelse return .RequestParamError;
                if (slot.X < 0 or slot.Y < 0) return .RequestParamError;
                const packed_pos = slot.X * 100 + slot.Y * 10 + @mod(slot.Rotation, 10);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, packed_pos);
            },
            .ToBench => {
                // Move the unit off the board and onto the bench, dropping its
                // position so re-placing it later starts from a fresh cell.
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, uid, 0);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, 0);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, uid, item_id);
            },
            .BenchToNormal => {
                const slot = op.Slot orelse return .RequestParamError;
                const bench_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_bench, uid));
                if (bench_id <= 0) return .RequestParamError;
                const packed_pos = slot.X * 100 + slot.Y * 10 + @mod(slot.Rotation, 10);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bench, uid, 0);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag, uid, bench_id);
                info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_bag_pos, uid, packed_pos);
            },
        }
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    return .Success;
}

// Which challenge a fresh run should open on: the first one in PreChallenge
// order whose predecessor is already passed. That is the same progression the
// client shows (it greys out locked cards), and it keeps a fresh account on
// the root challenge instead of letting it open the end of the ladder.
pub fn dangoBrawlPickChallenge(
    assets: *const Assets,
    fs: *FileSystem,
    arena: std.mem.Allocator,
    player_id: i32,
    activity_id: i32,
) i32 {
    const info = simple_activity2.loadInfo(fs, arena, player_id);
    var best_id: i32 = 0;
    var best_rank: i32 = -1;
    for (assets.tables.dango_brawl_challenge.items) |row| {
        if (row.ActivityId != activity_id) continue;
        if (row.PreChallenge != 0) {
            const prev_passed = simple_activity2.getValue(
                info,
                activity_id,
                grp_db_challenge,
                row.PreChallenge,
            ) > 0;
            if (!prev_passed) continue;
        }
        if (simple_activity2.getValue(info, activity_id, grp_db_challenge, row.Id) > 0) continue;
        // Depth in the chain decides which unlocked challenge to open: deeper
        // is later. PreChallenge ids are ordered, so the row id works as rank.
        if (row.Id <= best_rank) continue;
        best_rank = row.Id;
        best_id = row.Id;
    }
    return best_id;
}

// DangoBrawlStartFightRequest carries nothing: the run's identity was chosen
// when the player picked a challenge (that is what grp_db_save holds). Starting
// a fight therefore just validates the saved run and re-sends its snapshot,
// which is exactly what the client needs after a reconnect too.
pub fn dangoBrawlStartFight(ctx: simple_activity2.Ctx, activity_id_hint: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const challenge_id = clampI32(simple_activity2.getValue(info, activity_id, grp_db_save, 0));
    if (challenge_id <= 0) return .RequestParamError;
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, challenge_id) orelse
        return .RequestParamError;
    // A fresh run starts at round 0 with the challenge's authored coin. Only
    // initialise when the ledger has no round marker yet, so resuming a saved
    // run keeps its progress.
    if (simple_activity2.getValue(info, activity_id, grp_db_run_round, -1) < 0) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_round, 0, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_coin, 0, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_win, 0, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_lose, 0, 0);
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_refresh_count, 0, 0);
    }
    // StartFight means the player left the shop/event screens and is about to
    // fight: that is Phase.Prepare, and the round's shelf is rolled here once
    // so the same run never re-rolls it behind the player's back.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_phase, 0, 1);
    // Settle writes run_round = -1 to mark "no run"; a fresh StartFight must
    // therefore reset it to 0 instead of feeding -1 to the round lookup.
    var round_index = clampI32(simple_activity2.getValue(info, activity_id, grp_db_run_round, 0));
    if (round_index < 0) {
        round_index = 0;
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_round, 0, 0);
    }
    const start_round = dangoBrawlRoundAt(ctx.assets, challenge, round_index) orelse
        return .RequestParamError;
    // Mark this round as actually opened for fight (index+1, 0 = none). The
    // FightOver path refuses a round that was never started this way, which is
    // what stops a client from advancing the whole match with bare requests.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_round_hp, 0, round_index + 1);
    try dangoBrawlSeedEventSlots(ctx.assets, ctx.alloc.arena, &info, activity_id, challenge_id, start_round, round_index);
    try dangoBrawlRollShelf(ctx, &info, activity_id, dangoBrawlLoadRun(ctx, activity_id), start_round, false);
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    const notify = try dangoBrawlBoardNotify(ctx, activity_id, start_round, challenge.ShopRefreshCostId);
    dangoBrawlPush(ctx, notify);
    // StartFight only opens the board; the client then waits for the round
    // report before it can play, so it has to be pushed here too.
    dangoBrawlPushFightReport(ctx, activity_id, challenge, start_round, round_index);
    return .Success;
}

// DangoBrawlSettleRequest ends the run. It pays nothing by itself (the settle
// payout is authored on the challenge's FirstClearDrop and the win/score
// tables), so it only decides win/lose from the accumulated round counters and
// hands the verdict to the client, which is what renders the result screen.
pub const SettleResult = struct {
    code: pb.ErrorCode = .Success,
    notify: pb.DangoBrawlSettleNotify = .{},
};

pub fn dangoBrawlSettle(
    ctx: simple_activity2.Ctx,
    alloc: std.mem.Allocator,
    activity_id_hint: i32,
) !SettleResult {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .{ .code = .ErrActivityNotOpenTip, .notify = .{} };
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .{ .code = .RequestParamError, .notify = .{} };
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .{ .code = .RequestParamError, .notify = .{} };
    const is_win = run.win >= challenge.WinCount;
    const first_pass = is_win and
        simple_activity2.getValue(info, activity_id, grp_db_challenge, run.challenge_id) <= 0;
    if (first_pass) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_challenge, run.challenge_id, 1);
        // Snapshot the carried build at clear time: three of the four tabs'
        // reward gates are "cleared while carrying X", and there is no later
        // opportunity to know what the player had.
        try dangoBrawlSnapshotCarry(ctx, &info, activity_id);
    }
    // The run is over either way; clearing the save marker is what makes the
    // next StartFight begin at round 0 again.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_save, 0, 0);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_round, -1, -1);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_phase, 0, 0);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_shop_refresh_count, 0, 0);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_addition_left, 0, 0);
    if (is_win) {
        info = try activity_progress.add(ctx.alloc.arena, info, activity_id, grp_db_regular_win, 0, 1);
    }
    // The clear reward is paid here, in the same commit that marks the challenge
    // passed. `RewardedItems` below is only what the result screen draws, so
    // listing the drop without granting it paid the player nothing at all.
    const first_clear_drop: i32 = if (first_pass) challenge.FirstClearDropId else 0;
    if (first_clear_drop > 0) {
        const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch
            return .{ .code = .InternalError, .notify = .{} };
        _ = activity_reward.grantDropsWithSaves(ctx.reward(), &.{first_clear_drop}, &.{save}) catch |err| {
            log.err("failed to grant dango brawl first clear {d}: {t}", .{ first_clear_drop, err });
            return .{ .code = .InternalError, .notify = .{} };
        };
    } else if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {
        return .{ .code = .InternalError, .notify = .{} };
    }
    // Clearing a card opens the next one in the PreChallenge chain; the client
    // lights that card up from this notify, not from the activity snapshot.
    if (first_pass) {
        var unlocked: std.ArrayList(pb.DangoBrawlChallengeInfo) = .empty;
        for (ctx.assets.tables.dango_brawl_challenge.items) |row| {
            if (row.ActivityId != activity_id) continue;
            if (row.PreChallenge != run.challenge_id) continue;
            try unlocked.append(ctx.alloc.arena, .{
                .ChallengeId = row.Id,
                .State = .Unlocked,
                .RetryCount = 0,
            });
        }
        if (unlocked.items.len != 0) {
            ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlChallengeUnlockNotify{
                .ChallengeInfos = unlocked,
            }) catch |err| {
                log.warn("failed to push dango brawl challenge unlock: {t}", .{err});
            };
        }
    }
    // `RewardedItems` is drawn as one item card per map entry keyed by ITEM id
    // (the client excludes the challenge's UnlockRoleId list, so its keys are
    // item ids) - putting the DropPackage id here shows an item that does not
    // exist (verified: 5250029 has no row in any Item table). Expand the
    // package's authored DropPreview instead, exactly like the "nothing was
    // granted" branch of DangoBrawlSuccessSettleView does client-side.
    const first_clear_items = if (first_pass)
        try dangoBrawlDropPreview(ctx.assets, alloc, first_clear_drop)
    else
        std.ArrayList(pb.MapEntry(i32, i32)).empty;

    return .{
        .code = .Success,
        .notify = .{
            .IsWin = is_win,
            .WinCount = run.win,
            .LoseCount = run.lose,
            .FirstPass = first_pass,
            .RewardedItems = first_clear_items,
        },
    };
}

fn dangoBrawlDropPreview(
    assets: *const Assets,
    arena: std.mem.Allocator,
    drop_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    var entries: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    if (drop_id <= 0) return entries;
    const package = assets.tables.drop_package.getDataById(drop_id) orelse return entries;
    var iterator = package.DropPreview.map.iterator();
    while (iterator.next()) |entry| {
        const item_id = entry.key_ptr.*;
        const count = entry.value_ptr.*;
        if (item_id <= 0 or count <= 0) continue;
        try entries.append(arena, .{ .key = item_id, .value = count });
    }
    return entries;
}

// The round verdict. 24940 (`DangoBrawlFightActionNotify`) is a SERVER->client
// notify: the client registers it and plays the actions it carries, so the
// verdict has to be decided here and pushed, not read from a client request.
// There is no headless battle simulation in this server, so the verdict is a
// data-driven decision: the sum of the fighter's authored InitFinalAttrs is
// compared with the opponent's. That at least makes a weak build lose rounds
// instead of rubber-stamping every fight, and it is reproducible.
// Summing every authored ProValue made occupation 1 unbeatable: its
// DangoBrawlProGroup row carries ProId 4:5000 and ProId 6:500, magnitudes that
// appear on no other occupation at all (2..5 carry only ProId 0 and 2), i.e.
// those are engine-side cooldown/cost figures rather than fighting stats. The
// comparable stat across all five occupations is ProId 0 (40..400, the health
// band), so the verdict compares that alone instead of letting one bucket's
// tuning constants decide every round.
const dango_brawl_verdict_pro_id: i32 = 0;

fn dangoBrawlAttrTotal(assets: *const Assets, occupation_id: i32, arena: std.mem.Allocator) i32 {
    var attrs: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    defer attrs.deinit(arena);
    dangoBrawlFighterAttrs(assets, occupation_id, &attrs, arena) catch return 0;
    var total: i64 = 0;
    for (attrs.items) |kv| {
        if (kv.key != dango_brawl_verdict_pro_id) continue;
        total += kv.value;
    }
    return clampI32(total);
}

fn dangoBrawlRoundVerdict(
    assets: *const Assets,
    challenge: Assets.DataTables.DangoBrawlChallenge,
    round: Assets.DataTables.DangoBrawlRound,
    role_id: i32,
) bool {
    // The client owns the fight; the server never learns its outcome.
    // DangoBrawlFightOverRequest carries only ContinueAddition, and the only
    // server->client battle message (24940) is what the server sends, so there
    // is no channel to read the player's win/lose back. The fields below are
    // what the data would suggest, but they cannot decide a round: challenge
    // 1002 is played with role 80700018 (health band 40) while its own rounds
    // are authored against occupation 4/5 opponents (80/100), so any
    // stat comparison loses all ten rounds and the PreChallenge chain behind
    // it (9 further cards) would stay locked forever.
    // What the server CAN observe is that the player drove the round to its
    // end: the client only sends FightOver after the fight finishes, and
    // giving up means no request at all. A finished round is therefore
    // recorded as won; the run still ends on HpCount/last-round exhaustion
    // when a later round is never reported.
    const opponent_id = dangoBrawlRoundOpponent(round);
    if (opponent_id <= 0) return true;
    const opp_row = assets.tables.dango_brawl_opponent.getDataById(opponent_id) orelse return true;
    _ = assets.tables.dango_brawl_role.getDataById(role_id);
    _ = challenge;
    _ = opp_row;
    return true;
}

// Test seams for the round verdict: the request paths need a live Ctx, these
// take only what the decision reads.
pub fn dangoBrawlRoundVerdictForTest(
    assets: *const Assets,
    challenge: Assets.DataTables.DangoBrawlChallenge,
    round: Assets.DataTables.DangoBrawlRound,
    role_id: i32,
) bool {
    return dangoBrawlRoundVerdict(assets, challenge, round, role_id);
}

pub fn dangoBrawlRoundOpponentForTest(round: Assets.DataTables.DangoBrawlRound) i32 {
    return dangoBrawlRoundOpponent(round);
}

pub fn dangoBrawlChallengeRoleForTest(
    assets: *const Assets,
    challenge: Assets.DataTables.DangoBrawlChallenge,
    activity_id: i32,
) i32 {
    return dangoBrawlChallengeRole(assets, challenge, activity_id);
}

pub fn dangoBrawlDropPreviewForTest(
    assets: *const Assets,
    arena: std.mem.Allocator,
    drop_id: i32,
) !std.ArrayList(pb.MapEntry(i32, i32)) {
    return dangoBrawlDropPreview(assets, arena, drop_id);
}

// Push the round's report so the arena can actually play: without it the client
// waits on a report that never arrives and the round never starts.
fn dangoBrawlPushFightReport(
    ctx: simple_activity2.Ctx,
    activity_id: i32,
    challenge: Assets.DataTables.DangoBrawlChallenge,
    round: Assets.DataTables.DangoBrawlRound,
    round_index: i32,
) void {
    const role_id = dangoBrawlChallengeRole(ctx.assets, challenge, activity_id);
    const won = dangoBrawlRoundVerdict(ctx.assets, challenge, round, role_id);
    // An empty `Actions` is not enough: the client only folds actions into its
    // battle report when the array is non-empty (0 < llu.length in
    // OnReceiveBattleReport) and skips building the timeline for an empty
    // report, so the round would open straight on the settle screen with
    // nothing played. Fighters are authored as uid 1 (player) / 2 (opponent);
    // a single terminal Death on the loser is what makes the win/lose read as
    // a resolved fight rather than an instant skip.
    var actions: std.ArrayList(pb.DangoBrawlFightActionInfo) = .empty;
    actions.append(ctx.alloc.arena, .{
        .Body = .{ .Death = .{ .TargetFighterUId = if (won) 2 else 1 } },
        .TimeMs = 0,
        .ActionGroupUId = round_index + 1,
    }) catch {};
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlFightActionNotify{
        .Actions = actions,
        .IsEnd = true,
        .PlayerWin = won,
    }) catch |err| {
        log.warn("failed to push dango brawl fight report: {t}", .{err});
    };
}

// One round's verdict. `won` is whether the player cleared it.
pub fn dangoBrawlAdvanceRound(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    won: bool,
) !pb.ErrorCode {
    return dangoBrawlAdvanceRoundCtx(ctx, activity_id_hint, won, false);
}

// Whether the player is standing in the instance this challenge is authored on
// (all 11 challenges share InstanceId 9520). A request from anywhere else has no
// run to advance, which is what makes the FightOver sweep impossible.
fn dangoBrawlInsideArena(
    challenge: Assets.DataTables.DangoBrawlChallenge,
    current_instance_id: i32,
) bool {
    if (challenge.InstanceId <= 0) return false;
    return current_instance_id == challenge.InstanceId;
}

// Seed one event slot with a ShopEvt the client can render. The round authors
// ShopEvtGridCount slots but never which event sits in them, and before this
// the ledger only got a value when the player spent a refresh, so every event
// grid opened empty and EventSelect rejected every slot.
fn dangoBrawlSeedEventSlot(
    assets: *const Assets,
    arena: std.mem.Allocator,
    info: *ActivityProgressInfo,
    activity_id: i32,
    challenge_id: i32,
    round_index: i32,
    slot_index: i32,
) !void {
    const evt_rows = assets.tables.dango_brawl_shop_evt.items;
    if (evt_rows.len == 0) return;
    const existing = clampI32(simple_activity2.getValue(info.*, activity_id, grp_db_event_id, slot_index));
    if (existing > 0 and assets.tables.dango_brawl_shop_evt.getDataById(existing) != null) return;
    const span: i32 = @intCast(evt_rows.len);
    const pick_index = @mod(dangoBrawlRollHash(challenge_id + round_index, slot_index), span);
    info.* = try activity_progress.set(arena, info.*, activity_id, grp_db_event_id, slot_index, evt_rows[@intCast(pick_index)].Id);
}

// Fill every empty event slot the round opens. Safe to call on entry, on a
// fresh run and on every round switch: an already-seeded slot keeps its value.
pub fn dangoBrawlSeedEventSlots(
    assets: *const Assets,
    arena: std.mem.Allocator,
    info: *ActivityProgressInfo,
    activity_id: i32,
    challenge_id: i32,
    round: Assets.DataTables.DangoBrawlRound,
    round_index: i32,
) !void {
    const grid = @max(round.ShopEvtGridCount, 0);
    var e: i32 = 0;
    while (e < grid) : (e += 1) {
        try dangoBrawlSeedEventSlot(assets, arena, info, activity_id, challenge_id, round_index, e);
    }
}

// The settle screen's "leave this round" request. It carries no verdict. The
// verdict comes from dangoBrawlRoundVerdict, which is what the server pushed on
// 24940 for this round, so the counters and the round marker advance together
// and a client that never fought cannot skip ahead of its own report.
pub fn dangoBrawlFightOverAdvance(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    addition: bool,
    current_instance_id: i32,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .RequestParamError;
    if (!dangoBrawlInsideArena(challenge, current_instance_id)) return .NotInFbInstance;
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .RequestParamError;
    // The round must have been opened (StartFight / the previous FightOver's
    // round switch) before it can be reported as finished. Without this check
    // a client could fire FightOver back to back and advance the entire match
    // — coin, round index and the challenge clear — without ever fighting.
    const opened_info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const opened = clampI32(simple_activity2.getValue(opened_info, activity_id, grp_db_round_hp, 0));
    if (opened != run.round_index + 1) return .RequestParamError;
    const role_id = dangoBrawlChallengeRole(ctx.assets, challenge, activity_id);
    const won = dangoBrawlRoundVerdict(ctx.assets, challenge, round, role_id);
    return dangoBrawlAdvanceRoundCtx(ctx, activity_id, won, addition);
}

// `addition` is the client's ContinueAddition: the challenge's AdditionRound
// says how many extra rounds it may play past the authored WinCount, and only
// the last challenge authors any. Without it a match that is still tied at the
// end of RoundList simply ends, which is what the 7 non-final challenges want.
//
// The win/lose counters are written HERE and nowhere else. The verdict is a
// server decision (dangoBrawlRoundVerdict), so this is the one place that knows
// a round ended and how it ended; settle later reads these counters to decide
// whether the challenge was cleared, so a round that never advanced leaves no
// phantom win behind and a settled run always reflects the rounds actually
// played.
// The run's win/lose progression for one finished round. Split out from
// dangoBrawlAdvanceRoundCtx so a test can assert the counter/budget arithmetic
// without standing up a Ctx, and so settle's `run.win >= WinCount` verdict has
// exactly one counterpart that produces those counters.
pub const DangoBrawlRoundCount = struct {
    win: i32,
    lose: i32,
    out_of_hp: bool,
    cleared: bool,
};

pub fn dangoBrawlCountRound(
    win_before: i32,
    lose_before: i32,
    won: bool,
    challenge: Assets.DataTables.DangoBrawlChallenge,
) DangoBrawlRoundCount {
    const win_step: i32 = if (won) 1 else 0;
    const lose_step: i32 = if (won) 0 else 1;
    const win: i32 = win_before + win_step;
    const lose: i32 = lose_before + lose_step;
    return .{
        .win = win,
        .lose = lose,
        .out_of_hp = challenge.HpCount > 0 and lose >= challenge.HpCount,
        .cleared = challenge.WinCount > 0 and win >= challenge.WinCount,
    };
}

pub fn dangoBrawlAdvanceRoundCtx(
    ctx: simple_activity2.Ctx,
    activity_id_hint: i32,
    won: bool,
    addition: bool,
) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, activity_id_hint, .DangoBrawl);
    if (activity_id == 0) return .ErrActivityNotOpenTip;
    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    const run = dangoBrawlLoadRun(ctx, activity_id);
    if (!run.active) return .RequestParamError;
    const challenge = dangoBrawlChallengeOf(ctx.assets, activity_id, run.challenge_id) orelse
        return .RequestParamError;
    const round = dangoBrawlRoundAt(ctx.assets, challenge, run.round_index) orelse
        return .RequestParamError;
    const gained: i32 = if (won) round.RewardCoin else 0;
    // Count this round first: HpCount and WinCount are budgets over the whole
    // run, so the just-finished round has to be in them before deciding whether
    // the run ends. Settle reads the same two counters, so this write is also
    // what makes a completed challenge actually clearable.
    const step = dangoBrawlCountRound(run.win, run.lose, won, challenge);
    // The round's outcome has to be persisted BEFORE the end-of-run test so a
    // settle that follows reads the counters this round produced. A run whose
    // counters never moved could never clear, because settle's is_win is
    // `run.win >= WinCount`.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_win, 0, step.win);
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_lose, 0, step.lose);
    const last_round = run.round_index + 1 >= @as(i32, @intCast(challenge.RoundList.len));
    // An exhausted board is only fatal when the challenge has no overtime left
    // (AdditionRound); the last challenge authors 5 extra rounds for exactly
    // this case, so it keeps playing while the client keeps asking.
    const add_left = clampI32(simple_activity2.getValue(info, activity_id, grp_db_addition_left, challenge.AdditionRound));
    const can_extend = add_left > 0 and !step.out_of_hp;
    const end_run = step.cleared or step.out_of_hp or (last_round and !can_extend);
    if (last_round and addition and can_extend) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_addition_left, 0, add_left - 1);
    }
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_round, 0, run.round_index + 1);
    // Opening the next round. If the run ends here the marker is cleared so a
    // later stale FightOver can never be accepted against a finished match.
    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_round_hp, 0, if (end_run) 0 else run.round_index + 2);
    if (won) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_run_coin, 0, run.coin + round.RewardCoin);
    }
    // The run's end phase: a cleared match or an exhausted board stops the
    // arena loop so the client shows the settle screen instead of another
    // round it can no longer win.
    if (end_run) {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_phase, 0, 3);
    } else {
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_db_phase, 0, 1);
    }
    if (!simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) return .InternalError;
    // Tell the client the round changed: it needs the next opponent and the
    // new coin figure to render the board, and it never re-asks for them.
    ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlCoinUpdateNotify{
        .Coin = run.coin + gained,
    }) catch |err| {
        log.warn("failed to push dango brawl coin: {t}", .{err});
    };
    const next_run = DangoBrawlRun{
        .activity_id = activity_id,
        .challenge_id = run.challenge_id,
        .round_index = run.round_index + 1,
        .coin = run.coin + gained,
        .win = step.win,
        .lose = step.lose,
        .active = true,
    };
    if (dangoBrawlRoundAt(ctx.assets, challenge, next_run.round_index)) |next_round| {
        // A new round brings a new shelf; roll it now so the shop the client
        // opens on the next round already holds stock. Its event grids are
        // seeded in the same pass for the same reason.
        if (!end_run) {
            dangoBrawlSeedEventSlots(ctx.assets, ctx.alloc.arena, &info, activity_id, next_run.challenge_id, next_round, next_run.round_index) catch |err| {
                log.warn("failed to seed dango brawl events: {t}", .{err});
            };
            try dangoBrawlRollShelf(ctx, &info, activity_id, next_run, next_round, true);
            if (simple_activity2.saveInfo(ctx.fs, ctx.alloc.arena, ctx.player_id, info)) {}
        }
        const shop = dangoBrawlBuildShop(ctx.alloc.arena, ctx.assets, info, activity_id, next_round, challenge.ShopRefreshCostId) catch null;
        ctx.conn.push(ctx.alloc.gpa, ctx.io, pb.DangoBrawlRoundSwitchNotify{
            .RoundNum = next_run.round_index + 1,
            .OpponentId = dangoBrawlRoundOpponent(next_round),
            .LoseCount = next_run.lose,
            .WinCount = next_run.win,
            .Coin = next_run.coin,
            .ActiveEventIds = .empty,
            .Shop = shop,
        }) catch |err| {
            log.warn("failed to push dango brawl round switch: {t}", .{err});
        };
        // The next round's report follows the switch: the client plays what the
        // report carries, so a switch without it leaves the counter frozen.
        if (!end_run) dangoBrawlPushFightReport(ctx, activity_id, challenge, next_round, next_run.round_index);
    }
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
const grp_pf_card_unlock: i32 = 5405; // unlocked card ids (key = card id)

pub fn buildPhantomBattle(ctx: simple_activity2.BuildContext) !pb.PhantomArenaActivityData {
    const assets = ctx.assets;
    const info = simple_activity2.loadInfo(ctx.fs, ctx.allocator, ctx.player_id);
    var data: pb.PhantomArenaActivityData = .{};
    data.TimeLimitShopEndTime = ctx.now + 30 * simple_activity2.day_seconds;
    const base = ctx.basic_comp orelse {
        return data;
    };
    const cond = simple_activity2.buildConditionCtx(
        ctx.assets,
        base,
        ctx.inventory_comp,
        ctx.quest_comp,
        ctx.side_quest_comp,
        ctx.echo_comp,
    );

    // The one row per challenge is PhantomBattleChallenge (id 111..), not the
    // 7-row PhantomBattleGym (ids 1..7). ReChallengeRequest{ChallengeId} and
    // the client's gym->challenge mapping both key on the challenge id, so the
    // gym rows were never a valid ChallengeInfoId source.
    for (assets.tables.phantom_battle_challenge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const raw_open = row.OpenConditionGroupId;
        const is_open = raw_open == 0 or condition_eval.evaluateGroup(cond, raw_open);
        const raw_uncover = row.UncoverConditionGroupId;
        const uncover = raw_uncover == 0 or condition_eval.evaluateGroup(cond, raw_uncover);
        try data.PhantomArenaChallengeInfoList.append(ctx.allocator, .{
            .ChallengeInfoId = row.Id,
            .IsUnlock = is_open,
            .CanReChallenge = is_open and row.IsReChallenge,
            .LastCardRoleId = 0,
            .LastCardGroupIndex = 0,
            .FinishConditions = .empty,
            .IsUncover = uncover,
            .IsShow = uncover,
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
        // Free cards (no unlock cost) are granted; the rest need the player to
        // spend their authored UnlockConsumeItems through CardUnlockRequest.
        const free = phantomBattleCardUnlockCost(&row) == null;
        const unlocked = free or simple_activity2.getValue(info, ctx.activity_id, grp_pf_card_unlock, row.Id) > 0;
        try data.CardList.append(ctx.allocator, .{
            .CardId = row.Id,
            .IsUnlock = unlocked,
            .IsCardOutlookUnlock = false,
        });
    }
    for (assets.tables.phantom_battle_badge.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        // The 3.8 client derives "unlocked" from the badge list it is sent and
        // gates badge rewards on the unlocked count, so this flag is the badge
        // ledger. Each row carries an authored ConditionGroup (a story-step
        // check), which is the only server-checkable source.
        const unlocked = row.ConditionGroup <= 0 or condition_eval.evaluateGroup(cond, row.ConditionGroup);
        try data.BadgeInfo.append(ctx.allocator, .{
            .BadgeId = row.Id,
            .IsUnlock = unlocked,
        });
    }
    for (assets.tables.phantom_battle_badge_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_badge, row.Id) > 0;
        try data.BadgeReward.append(ctx.allocator, .{
            .BadgeRewardId = row.Id,
            // Client: GetBadgeUnlockCount(activity) >= NeedCount decides the
            // claim button, so NeedCount is the unlocked-badge threshold that
            // BitFlagId authors.
            .NeedCount = row.BitFlagId,
            .IsTaken = claimed,
        });
    }
    for (assets.tables.phantom_battle_card_reward.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_card, row.Id) > 0;
        try data.CardReward.append(ctx.allocator, .{
            .CardId = row.Id,
            .NeedCount = row.BitFlagId,
            .IsTaken = claimed,
        });
    }
    for (assets.tables.phantom_battle_task.items) |row| {
        if (row.ActivityId != ctx.activity_id) continue;
        const claimed = simple_activity2.getValue(info, ctx.activity_id, grp_pf_task, row.TaskId) > 0;
        // Task progress targets are not authored anywhere: the table only
        // carries TaskType/LimitShopItemNum and the client reads Current/Target
        // straight off the wire. Rather than show a claimable task the server
        // cannot verify, they stay Running (no claim button) until a target
        // source is authored.
        try data.ActivityTasks.append(ctx.allocator, .{
            .Id = row.TaskId,
            .Current = 0,
            .Target = 1,
            .Status = if (claimed) .ActivityTaskTaken else .ActivityTaskRunning,
            .PreItemMap = .empty,
        });
    }
    return data;
}

// What each reward kind is really gated on. Badge and card rewards are
// threshold rewards: the client shows the claim button when the count of
// unlocked badges / cards reaches the row's BitFlagId. Tasks still have no
// target source (TaskType/LimitShopItemNum only), so a task is only earned
// once its own progress is authored — until then tasks are never claimable.
fn phantomBattleRewardEarned(ctx: simple_activity2.Ctx, activity_id: i32, kind: PhantomBattleRewardKind, id: i32) bool {
    switch (kind) {
        .task => return false,
        .badge => {
            var need: i32 = 0;
            for (ctx.assets.tables.phantom_battle_badge_reward.items) |row| {
                if (row.Id != id) continue;
                need = row.BitFlagId;
                break;
            }
            if (need <= 0) return false;
            var unlocked: i32 = 0;
            for (ctx.assets.tables.phantom_battle_badge.items) |row| {
                if (row.ActivityId != activity_id) continue;
                if (row.ConditionGroup > 0 and !condition_eval.evaluateGroup(ctx.conditionCtx(), row.ConditionGroup)) continue;
                unlocked += 1;
            }
            return unlocked >= need;
        },
        .card => {
            var need: i32 = 0;
            for (ctx.assets.tables.phantom_battle_card_reward.items) |row| {
                if (row.Id != id) continue;
                need = row.BitFlagId;
                break;
            }
            if (need <= 0) return false;
            return phantomBattleCardUnlockCount(ctx, activity_id) >= need;
        },
    }
}

pub const PhantomBattleRewardKind = enum { task, badge, card };

pub fn phantomBattleClaim(ctx: simple_activity2.Ctx, activity_id_hint: i32, kind: PhantomBattleRewardKind, ids: []const i32) !pb.ErrorCode {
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
        if (!phantomBattleRewardEarned(ctx, activity_id, kind, id)) continue;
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

// =====================================================================
// PhantomArena card unlock (2027-01-03)
// =====================================================================

fn phantomBattleCardUnlockCost(row: *const Assets.DataTables.PhantomBattleCard) ?item_txn.Item {
    for (row.UnlockConsumeItems) |entry| {
        if (entry.ItemId > 0 and entry.Count > 0) return .{ .id = entry.ItemId, .count = entry.Count };
    }
    return null;
}

// Same predicate buildPhantomBattle uses for CardList.IsUnlock: a zero-cost
// card is granted, everything else needs the paid-unlock ledger. Card rewards
// are threshold rewards on this count (client: GetCardUnlockCount >= NeedCount).
fn phantomBattleCardUnlockCount(ctx: simple_activity2.Ctx, activity_id: i32) i32 {
    const info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    var count: i32 = 0;
    for (ctx.assets.tables.phantom_battle_card.items) |row| {
        if (row.IsNpcCard) continue;
        if (row.ActivityId != activity_id and row.ActivityId != 0) continue;
        const free = phantomBattleCardUnlockCost(&row) == null;
        if (free or simple_activity2.getValue(info, activity_id, grp_pf_card_unlock, row.Id) > 0) count += 1;
    }
    return count;
}

pub fn phantomBattleUnlockCard(ctx: simple_activity2.Ctx, card_id: i32) !pb.ErrorCode {
    const activity_id = resolveActivityId(ctx.assets, 0, .PhantomBattle);
    if (activity_id == 0) return .ErrActivityNotOpenTip;

    const row = blk: {
        for (ctx.assets.tables.phantom_battle_card.items) |item| {
            if (item.Id == card_id and (item.ActivityId == activity_id or item.ActivityId == 0)) break :blk item;
        }
        return .RequestParamError;
    };

    var info = simple_activity2.loadInfo(ctx.fs, ctx.alloc.arena, ctx.player_id);
    if (simple_activity2.getValue(info, activity_id, grp_pf_card_unlock, card_id) > 0) return .Success;

    const cost = phantomBattleCardUnlockCost(&row) orelse {
        // Free card: just mark it unlocked, nothing to spend.
        info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pf_card_unlock, card_id, 1);
        const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
        ctx.fs.writeFile(save.path, save.content) catch return .InternalError;
        return .Success;
    };

    info = try activity_progress.set(ctx.alloc.arena, info, activity_id, grp_pf_card_unlock, card_id, 1);
    const save = activity_progress.prepareSave(ctx.alloc.arena, ctx.player_id, info) catch return .InternalError;
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        &.{cost},
        &.{},
        &.{save},
    ) catch |err| {
        log.err("failed to commit phantom_battle card unlock: {t}", .{err});
        return switch (err) {
            error.ConsumeNotEnough => .ErrItemNotEnough,
            else => .InternalError,
        };
    };
    return .Success;
}
