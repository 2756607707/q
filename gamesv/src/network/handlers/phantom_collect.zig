const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const phantom_collect = @import("../../logic/helpers/phantom_collect.zig");

const log = std.log.scoped(.phantom_collect_handler);

pub fn onPhantomCollectRewardReceiveRequest(
    txn: *Transaction(pb.PhantomCollectRewardReceiveRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    echo_comp: *PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    io: std.Io,
) !void {
    const outcome = phantom_collect.claimReward(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        echo_comp,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest,
        echo_comp.player_id,
        txn.message.ActivityId,
        txn.message.Type,
    ) catch |err| {
        log.err("failed to claim phantom collect reward type {d} activity {d}: {t}", .{
            txn.message.Type,
            txn.message.ActivityId,
            err,
        });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .RewardItems = std.ArrayList(pb.MapEntry(i32, i32)).empty,
        });
        return;
    };
    if (outcome.code != .Success) {
        txn.respond(.{
            .ErrorCode = outcome.code,
            .RewardItems = std.ArrayList(pb.MapEntry(i32, i32)).empty,
        });
        return;
    }
    if (outcome.reward) |reward_pb| {
        txn.conn.push(alloc.gpa, io, pb.PhantomCollectUpdateNotify{
            .Reward = reward_pb,
            .ActivityId = txn.message.ActivityId,
        }) catch |err| {
            log.err("failed to push phantom collect update notify: {t}", .{err});
        };
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .RewardItems = outcome.reward_items,
    });
}
