const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const role_tower = @import("../../logic/helpers/role_tower.zig");

const log = std.log.scoped(.role_tower_handler);

fn nowSeconds(io: std.Io) i64 {
    return (std.Io.Clock.real).now(io).toSeconds();
}

/// Server-side RoleTower RPCs. The 3.8 client never sends any of these (its
/// activity panel is read-only for role tower), so the wire ids and field
/// layout are ours; they exist so a client build with role-tower UI, or an
/// admin tool, can enter a stage, settle a floor and claim the reward ladder.
pub fn onRoleTowerEnterRequest(
    txn: *Transaction(pb.RoleTowerEnterRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
) !void {
    const challenge_id = txn.message.ChallengeId;
    const stage_id = txn.message.StageId;
    const result = try role_tower.enterStage(assets, alloc.arena, challenge_id, stage_id);
    txn.respond(.{
        .ErrorCode = result.code,
        .StageInfo = result.stage_info,
        .FloorIds = result.floor_ids,
    });
}

pub fn onRoleTowerSettleRequest(
    txn: *Transaction(pb.RoleTowerSettleRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *@import("../../logic/component/player/PlayerBasicComponent.zig"),
) !void {
    var state = role_tower.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to load role tower state for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    defer state.deinit(alloc.gpa);

    var role_ids: std.ArrayList(i32) = .empty;
    for (txn.message.Roles.items) |role| {
        if (role.RoleIdOrTrialRoleId <= 0) continue;
        role_ids.append(alloc.arena, role.RoleIdOrTrialRoleId) catch continue;
    }

    const now = nowSeconds(io);
    const result = role_tower.settleFloor(
        alloc.gpa,
        &state,
        assets,
        txn.message.ChallengeId,
        txn.message.StageId,
        txn.message.FloorId,
        txn.message.RemainTimeMs,
        txn.message.CostTimeMs,
        role_ids.items,
        now,
    ) catch |err| {
        log.err("failed to settle role tower floor for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (result.code != .Success) {
        txn.respond(.{ .ErrorCode = result.code });
        return;
    }

    role_tower.saveState(fs, alloc.arena, basic_comp.player_id, state) catch |err| {
        log.err("failed to save role tower state for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    var best: ?pb.RoleTowerBestRecord = null;
    if (state.findRecordConst(txn.message.StageId)) |record| {
        best = .{
            .ChallengeId = txn.message.ChallengeId,
            .PassedFloorCount = record.passed_floor_count,
            .RemainTimeMs = record.remain_time_ms,
            .CostTimeMs = record.cost_time_ms,
            .SettleTime = record.settle_time,
            .IsAllPassed = record.is_all_passed,
        };
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .IsAllPassed = result.is_all_passed,
        .PassedFloorCount = result.passed_floor_count,
        .BestRecord = best,
    });
}

pub fn onRoleTowerRewardRequest(
    txn: *Transaction(pb.RoleTowerRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *@import("../../logic/component/player/PlayerBasicComponent.zig"),
    inventory_comp: *@import("../../logic/component/player/PlayerInventoryComponent.zig"),
) !void {
    var state = role_tower.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to load role tower state for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    defer state.deinit(alloc.gpa);

    const grant = role_tower.prepareReward(
        alloc.gpa,
        alloc.arena,
        assets,
        &state,
        txn.message.RewardId,
        txn.message.ScoreRewardId,
    ) catch |err| {
        log.err("failed to prepare role tower reward for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (grant.code != .Success) {
        txn.respond(.{ .ErrorCode = grant.code });
        return;
    }

    role_tower.saveState(fs, alloc.arena, basic_comp.player_id, state) catch |err| {
        log.err("failed to save role tower state for {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    role_tower.grantRewards(
        fs,
        txn.conn,
        io,
        alloc,
        assets,
        inventory_comp,
        basic_comp,
        grant.drop_ids.items,
    );

    var claimed: std.ArrayList(i32) = .empty;
    if (txn.message.RewardId > 0) claimed.append(alloc.arena, txn.message.RewardId) catch {};
    if (txn.message.ScoreRewardId > 0) claimed.append(alloc.arena, txn.message.ScoreRewardId) catch {};
    txn.respond(.{ .ErrorCode = .Success, .RewardIds = claimed });
}
