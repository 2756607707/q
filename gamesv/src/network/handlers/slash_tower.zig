const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const slash_tower = @import("../../logic/helpers/slash_tower.zig");

const log = std.log.scoped(.slash_tower_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

pub fn onSlashAndTowerInfoRequest(
    txn: *Transaction(pb.SlashAndTowerInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = txn.message;
    const season = slash_tower.activeSeason(assets);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    const change = slash_tower.ensureSeason(&info, alloc.gpa, season);

    const levels = slash_tower.buildLevelPlays(alloc, assets, &info, season) catch |err| {
        log.err("failed to build slash tower levels for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .SlashLevelPlayInfo = .empty,
            .RewardsReceived = .empty,
            .BuffCache = .empty,
        });
        return;
    };
    const rewards = slash_tower.buildRewardIds(alloc.arena, &info) catch |err| {
        log.err("failed to build slash tower reward list for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .SlashLevelPlayInfo = .empty,
            .RewardsReceived = .empty,
            .BuffCache = .empty,
        });
        return;
    };
    const buff_cache = slash_tower.buildBuffCache(alloc.arena, assets, &info, season) catch |err| {
        log.err("failed to build slash tower buff cache for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .SlashLevelPlayInfo = .empty,
            .RewardsReceived = .empty,
            .BuffCache = .empty,
        });
        return;
    };
    const have_record = slash_tower.haveEndlessRecord(assets, &info, season);

    if (change.dirty) {
        slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
            log.err("failed to save slash tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SlashLevelPlayInfo = levels,
        .RewardsReceived = rewards,
        .CurSeasonEndTime = nowSeconds(io) + slash_tower.season_duration_seconds,
        .UpdateSeason = change.updated,
        .CurIsHaveRecord = have_record,
        .BuffCache = buff_cache,
    });
}

pub fn onSlashAndTowerScoreRewardRequest(
    txn: *Transaction(pb.SlashAndTowerScoreRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const outcome = slash_tower.claimScoreRewards(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        txn.message.StageId,
        txn.message.RewardIds.items,
    ) catch |err| {
        log.err("failed to claim slash tower score rewards for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .RewardIds = .empty });
        return;
    };
    txn.respond(.{
        .ErrorCode = outcome.code,
        .RewardIds = outcome.reward_ids,
    });
}

pub fn onSlashAndTowerSaveRecordRequest(
    txn: *Transaction(pb.SlashAndTowerSaveRecordRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const row = assets.tables.slash_and_tower_cfg.getDataById(txn.message.StageId) orelse {
        txn.respond(.{ .ErrorCode = .SlashAndTowerConfigErr });
        return;
    };
    const season = slash_tower.activeSeason(assets);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    const change = slash_tower.ensureSeason(&info, alloc.gpa, season);
    if (row.Season != info.season) {
        txn.respond(.{ .ErrorCode = .SlashAndTowerSeasonErr });
        return;
    }
    if (change.dirty) {
        slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
            log.err("failed to save slash tower info for player {d}: {t}", .{ basic_comp.player_id, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onSlashAndTowerResetRequest(
    txn: *Transaction(pb.SlashAndTowerResetRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    const row = assets.tables.slash_and_tower_cfg.getDataById(txn.message.StageId) orelse {
        txn.respond(.{ .ErrorCode = .SlashAndTowerConfigErr });
        return;
    };
    const season = slash_tower.activeSeason(assets);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    _ = slash_tower.ensureSeason(&info, alloc.gpa, season);
    if (row.Season != info.season) {
        txn.respond(.{ .ErrorCode = .SlashAndTowerSeasonErr });
        return;
    }

    info.clearRecord(alloc.gpa, txn.message.StageId);
    slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
        log.err("failed to save slash tower info after reset for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onSlashAndTowerRecommendRequest(
    txn: *Transaction(pb.SlashAndTowerRecommendRequest),
    assets: *const Assets,
) !void {
    if (assets.tables.slash_and_tower_cfg.getDataById(txn.message.StageId) == null) {
        txn.respond(.{ .ErrorCode = .SlashAndTowerConfigErr, .Teams = .empty });
        return;
    }
    txn.respond(.{ .ErrorCode = .Success, .Teams = .empty });
}

pub fn onSlashAndTowerReviewRequest(
    txn: *Transaction(pb.SlashAndTowerReviewRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = txn.message;
    const season = slash_tower.activeSeason(assets);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    const change = slash_tower.ensureSeason(&info, alloc.gpa, season);

    const outcome = slash_tower.buildReview(alloc, assets, &info, season) catch |err| {
        log.err("failed to build slash tower review for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Records = .empty });
        return;
    };
    if (change.dirty) {
        slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
            log.err("failed to save slash tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .MaxScore = outcome.max_score,
        .Records = outcome.records,
        .TotalScore = outcome.total_score,
    });
}

pub fn onEndLessHistoryRequest(
    txn: *Transaction(pb.EndLessHistoryRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
) !void {
    _ = txn.message;
    const season = slash_tower.activeSeason(assets);
    var info = slash_tower.loadInfo(alloc.gpa, fs, basic_comp.player_id);
    defer info.deinit(alloc.gpa);
    const change = slash_tower.ensureSeason(&info, alloc.gpa, season);

    const outcome = slash_tower.buildEndlessHistory(alloc, assets, &info, season) catch |err| {
        log.err("failed to build slash tower endless history for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (change.dirty) {
        slash_tower.saveInfo(fs, basic_comp.player_id, &info, alloc.arena) catch |err| {
            log.err("failed to save slash tower info for player {d}: {t}", .{ basic_comp.player_id, err });
        };
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .SelfRecord = outcome.self_record,
        .StageRecord = outcome.stage_record,
    });
}
