const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const time_point_reward = @import("../../logic/helpers/time_point_reward.zig");

const log = std.log.scoped(.time_point_reward);

pub fn onTimePointRewardGetRequest(
    txn: *Transaction(pb.TimePointRewardGetRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const reward_id = txn.message.Id;
    const row = assets.tables.time_point_reward_activity.getDataById(reward_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTimePointRewardActivityConfigNotFound });
        return;
    };
    const ids = [_]i32{reward_id};
    const code = time_point_reward.claimRewards(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        row.ActivityId,
        &ids,
    ) catch |err| blk: {
        log.err("failed to claim time point reward {d}: {t}", .{ reward_id, err });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}

pub fn onTimePointRewardBatchGetRequest(
    txn: *Transaction(pb.TimePointRewardBatchGetRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const code = time_point_reward.claimRewards(
        fs,
        alloc,
        assets,
        txn.conn,
        io,
        basic_comp,
        inventory_comp,
        basic_comp.player_id,
        txn.message.ActivityId,
        txn.message.RewardIds.items,
    ) catch |err| blk: {
        log.err("failed to batch claim time point rewards: {t}", .{err});
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
}
