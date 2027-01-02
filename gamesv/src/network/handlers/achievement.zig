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
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.achievement_handler);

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
    txn: *Transaction(pb.AchievementUpdateRequest),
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

pub fn onAchievementClaimRequest(
    txn: *Transaction(pb.AchievementClaimRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = achievement.loadInfo(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.achievement_handler, "failed to load achievement info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Id = txn.message.Id, .IsGroupId = txn.message.IsGroupId });
        return;
    };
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
    const claim_result = if (txn.message.IsGroupId)
        achievement.claimGroup(&ctx, &info, txn.message.Id, achievement.nowSeconds(io))
    else
        achievement.claimAchievement(&ctx, &info, txn.message.Id);
    const outcome = claim_result catch |err| {
        log_capture.err(.achievement_handler, "failed to commit achievement claim {d} for player {d}: {t}", .{
            txn.message.Id,
            basic_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError, .Id = txn.message.Id, .IsGroupId = txn.message.IsGroupId });
        return;
    };
    txn.respond(.{
        .ErrorCode = outcome.code,
        .Id = txn.message.Id,
        .IsGroupId = txn.message.IsGroupId,
        .ItemMap = outcome.reward_items,
    });
}

// 4.0 claim entry: same fields as the 3.8 AchievementClaimRequest but the
// response is {ErrorCode, ErrorParams, ItemMap} (no Id/IsGroupId echo).
pub fn onAchievementReceiveRequest(
    txn: *Transaction(pb.AchievementReceiveRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var info = achievement.loadInfo(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.achievement_handler, "failed to load achievement info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .ErrorParams = .empty, .ItemMap = .empty });
        return;
    };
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
    const claim_result = if (txn.message.IsGroupId)
        achievement.claimGroup(&ctx, &info, txn.message.Id, achievement.nowSeconds(io))
    else
        achievement.claimAchievement(&ctx, &info, txn.message.Id);
    const outcome = claim_result catch |err| {
        log_capture.err(.achievement_handler, "failed to commit achievement receive {d} for player {d}: {t}", .{
            txn.message.Id,
            basic_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError, .ErrorParams = .empty, .ItemMap = .empty });
        return;
    };
    txn.respond(.{
        .ErrorCode = outcome.code,
        .ErrorParams = .empty,
        .ItemMap = outcome.reward_items,
    });
}
