const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const InventoryInfo = @import("../../fs/InventoryInfo.zig");
const ActivityProgressInfo = @import("../../fs/ActivityProgressInfo.zig");
const comp_util = @import("../../logic/component/comp_util.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const scratch_card = @import("../../logic/helpers/scratch_card.zig");
const activity_progress = @import("../../logic/helpers/activity_progress.zig");
const Reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.scratch_card);

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

fn waveplateSpentToday(reset_comp: *const PlayerResetComponent, today: i64) i32 {
    if (reset_comp.info.waveplate_spent_day != today) return 0;
    return @max(reset_comp.info.waveplate_spent_today, 0);
}

fn saveInventory(fs: *FileSystem, alloc: mem.Alloc, inventory_comp: *const PlayerInventoryComponent) void {
    const path = std.fmt.allocPrint(alloc.arena, "player/{}/{s}", .{
        inventory_comp.player_id,
        InventoryInfo.data_path,
    }) catch |err| {
        log.err("failed to build inventory path: {t}", .{err});
        return;
    };
    comp_util.saveStruct(fs, inventory_comp.info, path, alloc.arena) catch |err| {
        log.err("failed to save inventory: {t}", .{err});
    };
}

pub fn onScratchTicketInfoRequest(
    txn: *Transaction(pb.ScratchTicketInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    reset_comp: *const PlayerResetComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    if (scratch_card.getActivity(assets, activity_id) == null) {
        txn.respond(.{
            .ErrorCode = .ScratchCardNoActivityConfig,
            .Data = null,
        });
        return;
    }
    const now = nowSeconds(io);
    const today = DailyResetScheduler.dayIndex(now);
    const spent = waveplateSpentToday(reset_comp, today);

    const ticked = scratch_card.tickConditions(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        activity_id,
        spent,
        today,
    ) catch |err| blk: {
        log.warn("failed to tick scratch conditions for activity {d}: {t}", .{ activity_id, err });
        break :blk scratch_card.TickResult{};
    };
    _ = ticked;

    const data = scratch_card.buildActivityData(
        alloc.arena,
        assets,
        fs,
        basic_comp.player_id,
        activity_id,
        spent,
    ) catch |err| {
        log.err("failed to build scratch activity data {d}: {t}", .{ activity_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .Data = null,
        });
        return;
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .Data = data,
    });
}

pub fn onScratchTicketRewardRequest(
    txn: *Transaction(pb.ScratchTicketRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const round_id = txn.message.RoundId;
    const cell_index = txn.message.CellIndex;

    const round = scratch_card.getRound(assets, round_id) orelse {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardNoRoundConfig,
            .LeftRewardItems = .empty,
        });
        return;
    };
    const activity_id = round.ActivityId;
    const activity = scratch_card.getActivity(assets, activity_id) orelse {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardNoActivityConfig,
            .LeftRewardItems = .empty,
        });
        return;
    };

    const total = scratch_card.roundCellCount(round);
    if (cell_index < 0 or cell_index >= total) {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardIllegalIndex,
            .LeftRewardItems = .empty,
        });
        return;
    }
    const reward = scratch_card.rewardAt(assets, round_id, cell_index) orelse {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardNoRandomReward,
            .LeftRewardItems = .empty,
        });
        return;
    };

    const player_id = basic_comp.player_id;
    var info = scratch_card.loadInfo(fs, alloc.arena, player_id) catch |err| blk: {
        log.warn("failed to load activity progress for player {d}: {t}", .{ player_id, err });
        break :blk ActivityProgressInfo{};
    };

    if (!scratch_card.previousRoundComplete(assets, info, round)) {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardRoundNoUnlock,
            .LeftRewardItems = .empty,
        });
        return;
    }
    if (scratch_card.isCellRevealed(info, activity_id, cell_index)) {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ScratchCardIndexRewarded,
            .LeftRewardItems = .empty,
        });
        return;
    }
    if (activity.ItemId <= 0 or inventory_comp.info.normalItemCount(activity.ItemId) < 1) {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ErrItemNotEnough,
            .LeftRewardItems = .empty,
        });
        return;
    }

    const consumed = InventoryInfo.consumeNormalItem(
        &inventory_comp.info,
        alloc.gpa,
        activity.ItemId,
        1,
    ) catch |err| {
        log.err("failed to consume scratch item {d}: {t}", .{ activity.ItemId, err });
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .InternalError,
            .LeftRewardItems = .empty,
        });
        return;
    };
    if (!consumed) {
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .ErrItemNotEnough,
            .LeftRewardItems = .empty,
        });
        return;
    }
    saveInventory(fs, alloc, inventory_comp);

    info = activity_progress.set(
        alloc.arena,
        info,
        activity_id,
        scratch_card.group_revealed,
        cell_index,
        1,
    ) catch |err| {
        log.err("failed to update scratch state: {t}", .{err});
        txn.respond(.{
            .RewardItems = .empty,
            .DirectionType = 0,
            .CellRewards = .empty,
            .ErrorCode = .InternalError,
            .LeftRewardItems = .empty,
        });
        return;
    };

    scratch_card.saveInfo(fs, alloc.arena, player_id, info) catch |err| {
        log.err("failed to save scratch state for player {d}: {t}", .{ player_id, err });
    };

    var update_items: std.ArrayList(pb.NormalItem) = .empty;
    try update_items.append(alloc.arena, .{
        .Id = activity.ItemId,
        .Count = inventory_comp.info.normalItemCount(activity.ItemId),
        .ExpireTime = 0,
    });
    txn.conn.push(alloc.gpa, io, pb.NormalItemUpdateNotify{
        .NormalItemList = update_items,
        .NoTips = false,
    }) catch |err| {
        log.warn("failed to push scratch item update: {t}", .{err});
    };

    Reward.grantItem(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        reward.ItemId,
        reward.Count,
    ) catch |err| {
        log.err("failed to grant scratch reward item {d}x{d}: {t}", .{
            reward.ItemId,
            reward.Count,
            err,
        });
    };

    var reward_items: std.ArrayList(pb.MapEntry(i32, i32)) = .empty;
    try reward_items.append(alloc.arena, .{ .key = reward.ItemId, .value = reward.Count });
    var cell_rewards: std.ArrayList(pb.MapEntry(i32, pb.ScratchCardRewardData)) = .empty;
    try cell_rewards.append(alloc.arena, .{ .key = cell_index, .value = reward });
    const left_rewards = scratch_card.buildLeftRewardItems(
        alloc.arena,
        assets,
        info,
        activity_id,
        round_id,
    ) catch |err| blk: {
        log.warn("failed to build scratch left reward items: {t}", .{err});
        break :blk std.ArrayList(pb.MapEntry(i32, i32)).empty;
    };

    txn.respond(.{
        .RewardItems = reward_items,
        .DirectionType = 0,
        .CellRewards = cell_rewards,
        .ErrorCode = .Success,
        .LeftRewardItems = left_rewards,
    });
}
