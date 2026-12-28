const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const mem = @import("../../mem.zig");
const AchievementInfo = @import("../../fs/AchievementInfo.zig");
const achievement = @import("../../logic/helpers/achievement.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.achievement_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn loadOrEmpty(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) AchievementInfo {
    return achievement.loadInfo(scratch, fs, player_id) catch |err| blk: {
        log.err("failed to load achievement info for player {d}: {t}", .{ player_id, err });
        break :blk AchievementInfo{};
    };
}

pub fn onAchievementInfoRequest(
    txn: *Transaction(pb.AchievementInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const groups = try achievement.buildGroupInfos(alloc, assets, &info);
    const stats = achievement.computeStats(assets, &info);

    txn.respond(.{
        .AchievementGroupInfoList = groups,
        .AchievementFinishedStar = stats.star,
        .FinishedAchievementNum = stats.finished,
    });
}

pub fn onUpdateAchievementInfoRequest(
    txn: *Transaction(pb.UpdateAchievementInfoRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const entries = try achievement.buildFlatEntries(alloc, assets, &info);

    txn.respond(.{
        .ErrorCode = .Success,
        .AchievementEntryList = entries,
    });
}

pub fn onAchievementFinishRequest(
    txn: *Transaction(pb.AchievementFinishRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const ctx: achievement.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .inventory_comp = inventory_comp,
        .basic_comp = basic_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };

    const code = achievement.finishAchievement(
        &ctx,
        &info,
        txn.message.AchievementId,
        nowSeconds(io),
    ) catch |err| blk: {
        log.err("failed to finish achievement {d}: {t}", .{ txn.message.AchievementId, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onAchievementGetRewardRequest(
    txn: *Transaction(pb.AchievementGetRewardRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const ctx: achievement.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .inventory_comp = inventory_comp,
        .basic_comp = basic_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };

    const outcome = (if (txn.message.Flag)
        achievement.claimGroup(&ctx, &info, txn.message.AchievementId, nowSeconds(io))
    else
        achievement.claimAchievement(&ctx, &info, txn.message.AchievementId)) catch |err| blk: {
        log.err("failed to claim achievement reward {d} flag={}: {t}", .{
            txn.message.AchievementId,
            txn.message.Flag,
            err,
        });
        break :blk achievement.ClaimOutcome{ .code = .InternalError };
    };

    txn.respond(.{
        .ErrorCode = outcome.code,
        .RewardItems = outcome.reward_items,
        .Strings = .empty,
    });
}

pub fn onAchievementGetMultiRewardRequest(
    txn: *Transaction(pb.AchievementGetMultiRewardRequest),
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const ctx: achievement.Context = .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn.conn,
        .io = io,
        .inventory_comp = inventory_comp,
        .basic_comp = basic_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };

    const achievement_ids = txn.message.Types.items;
    const group_ids = txn.message.Ids.items;
    if (achievement_ids.len == 0 and group_ids.len == 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    var seen_achievements: std.array_hash_map.Auto(i32, void) = .empty;
    defer seen_achievements.deinit(scratch);
    for (achievement_ids) |id| {
        const gop = try seen_achievements.getOrPut(scratch, id);
        if (gop.found_existing) {
            txn.respond(.{ .ErrorCode = .AchievementEntryIsReceive });
            return;
        }
        const code = achievement.validateAchievementClaim(assets, &info, id);
        if (code != .Success) {
            txn.respond(.{ .ErrorCode = code });
            return;
        }
    }

    var seen_groups: std.array_hash_map.Auto(i32, void) = .empty;
    defer seen_groups.deinit(scratch);
    for (group_ids) |id| {
        const gop = try seen_groups.getOrPut(scratch, id);
        if (gop.found_existing) {
            txn.respond(.{ .ErrorCode = .AchievementGroupEntryIsReceive });
            return;
        }
        const code = achievement.validateGroupClaim(assets, &info, id);
        if (code != .Success) {
            txn.respond(.{ .ErrorCode = code });
            return;
        }
    }

    const now = nowSeconds(io);
    for (achievement_ids) |id| {
        const outcome = achievement.claimAchievement(&ctx, &info, id) catch |err| blk: {
            log.err("failed to claim multi achievement {d}: {t}", .{ id, err });
            break :blk achievement.ClaimOutcome{ .code = .InternalError };
        };
        if (outcome.code != .Success) {
            txn.respond(.{ .ErrorCode = outcome.code });
            return;
        }
    }
    for (group_ids) |id| {
        const outcome = achievement.claimGroup(&ctx, &info, id, now) catch |err| blk: {
            log.err("failed to claim multi achievement group {d}: {t}", .{ id, err });
            break :blk achievement.ClaimOutcome{ .code = .InternalError };
        };
        if (outcome.code != .Success) {
            txn.respond(.{ .ErrorCode = outcome.code });
            return;
        }
    }

    var types_echo: std.ArrayList(i32) = .empty;
    try types_echo.appendSlice(alloc.arena, achievement_ids);
    var ids_echo: std.ArrayList(i32) = .empty;
    try ids_echo.appendSlice(alloc.arena, group_ids);
    txn.respond(.{
        .ErrorCode = .Success,
        .Types = types_echo,
        .Ids = ids_echo,
    });
}
