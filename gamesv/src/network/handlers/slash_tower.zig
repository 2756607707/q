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
    const now = nowSeconds(io);
    const season = slash_tower.activeSeasonAt(now);
    const season_window = @import("../../logic/helpers/season_schedule.zig").slashWindow(now);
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
            txn.respond(.{
                .ErrorCode = .InternalError,
                .SlashLevelPlayInfo = .empty,
                .RewardsReceived = .empty,
                .BuffCache = .empty,
            });
            return;
        };
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .SlashLevelPlayInfo = levels,
        .RewardsReceived = rewards,
        .CurSeasonEndTime = season_window.end,
        .UpdateSeason = change.updated,
        .CurIsHaveRecord = have_record,
        .BuffCache = buff_cache,
    });
}
