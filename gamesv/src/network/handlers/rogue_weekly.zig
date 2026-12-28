const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const RogueWeeklyState = @import("../../fs/RogueWeeklyState.zig");
const rogue_weekly = @import("../../logic/helpers/rogue_weekly.zig");
const Reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.rogue_weekly);

fn nowSeconds(io: std.Io) i64 {
    const clock: std.Io.Clock = .real;
    return clock.now(io).toSeconds();
}

pub fn onRogueWeeklyLastInfoRequest(
    txn: *Transaction(pb.RogueWeeklyLastInfoRequest),
) !void {
    _ = txn.message;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onRogueWeeklyRewardClaimRequest(
    txn: *Transaction(pb.RogueWeeklyRewardClaimRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const now = nowSeconds(io);
    const cycle = rogue_weekly.selectCycle(assets, now);
    if (cycle.cycle_id == 0) {
        txn.respond(.{ .ErrorCode = .RogueWeeklyCycleNoFind });
        return;
    }

    const requested = txn.message.RewardIds.items;
    if (requested.len == 0) {
        txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
        return;
    }

    const state_before = rogue_weekly.loadState(fs, alloc.arena, basic_comp.player_id) catch |err| {
        log.err("failed to load rogue weekly state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
        return;
    };
    const active_claimed = if (state_before.cycle_id == cycle.cycle_id)
        state_before.claimed_ids
    else
        &[_]i32{};

    const score = rogue_weekly.currentScore(assets, inventory_comp);
    var drop_packages: std.ArrayList(i32) = .empty;
    try drop_packages.ensureTotalCapacity(alloc.arena, requested.len);

    for (requested, 0..) |reward_id, index| {
        if (std.mem.indexOfScalar(i32, requested[0..index], reward_id) != null) {
            txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
            return;
        }
        const row = assets.tables.rogue_weekly_reward.getDataById(reward_id) orelse {
            txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardNotFind });
            return;
        };
        if (row.CycleId != cycle.cycle_id or std.mem.indexOfScalar(i32, active_claimed, reward_id) != null) {
            txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
            return;
        }
        if (score < row.Score) {
            txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
            return;
        }
        const drop_package_id = rogue_weekly.rewardDropPackage(assets, basic_comp, row.TargetReward) orelse {
            txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardNotFind });
            return;
        };
        drop_packages.appendAssumeCapacity(drop_package_id);
    }

    const new_claimed = try alloc.arena.alloc(i32, active_claimed.len + requested.len);
    if (active_claimed.len != 0) @memcpy(new_claimed[0..active_claimed.len], active_claimed);
    @memcpy(new_claimed[active_claimed.len..], requested);

    const next_state: RogueWeeklyState = .{
        .cycle_id = cycle.cycle_id,
        .claimed_ids = new_claimed,
    };
    rogue_weekly.saveState(fs, alloc.arena, basic_comp.player_id, next_state) catch |err| {
        log.err("failed to save rogue weekly state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .RogueWeeklyCycleAwardStateNotMatch });
        return;
    };

    for (drop_packages.items) |drop_package_id| {
        Reward.grantReward(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            drop_package_id,
        ) catch |err| {
            log.err("failed to grant rogue weekly reward package {d} for player {d}: {t}", .{
                drop_package_id,
                basic_comp.player_id,
                err,
            });
        };
    }

    var claimed_out: std.ArrayList(i32) = .empty;
    try claimed_out.appendSlice(alloc.arena, requested);
    txn.respond(.{
        .ErrorCode = .Success,
        .RewardIds = claimed_out,
    });
}
