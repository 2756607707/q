const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerPhotoMemoryComponent = @import("../../logic/component/player/PlayerPhotoMemoryComponent.zig");
const PhotoMemoryHelper = @import("../../logic/helpers/photo_memory.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const reward = @import("../../logic/helpers/reward.zig");

const log = std.log.scoped(.photo_memory);

pub fn onPhotographShotRequest(txn: *Transaction(pb.PhotographShotRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onPhotoMemoryRequest(
    txn: *Transaction(pb.PhotoMemoryRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    photo_comp: *const PlayerPhotoMemoryComponent,
) !void {
    txn.respond(.{
        .Item = try PhotoMemoryHelper.buildItems(
            alloc.arena,
            assets,
            basic_comp,
            quest_comp,
            side_quest,
            photo_comp.info,
        ),
    });
}

pub fn onFragmentMemoryRewardRequest(
    txn: *Transaction(pb.FragmentMemoryRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest: *const PlayerSideQuestComponent,
    photo_comp: *PlayerPhotoMemoryComponent,
) !void {
    const ctx: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest,
    };

    var code: pb.ErrorCode = .Success;
    var to_claim: std.ArrayList(i32) = .empty;
    for (txn.message.Ids.items) |id| {
        if (containsInt(to_claim.items, id)) continue;
        const collect = assets.tables.photo_memory_collect.getDataById(id) orelse {
            code = .ErrPhotoMemoryCollectConfig;
            break;
        };
        const topic = assets.tables.photo_memory_topic.getDataById(collect.TopicID) orelse {
            code = .ErrPhotoMemoryCollectConfig;
            break;
        };
        if (collect.DropId <= 0 or assets.tables.drop_package.getDataById(collect.DropId) == null) {
            code = .ErrPhotoMemoryCollectConfig;
            break;
        }
        if (photo_comp.info.isRewarded(id)) {
            code = .ErrPhotoMemoryCollectRewarded;
            break;
        }
        if (!condition_eval.evaluateGroup(ctx, topic.ConditionGroupId) or
            !PhotoMemoryHelper.collectUnlocked(ctx, collect))
        {
            code = .ErrPhotoMemoryCollectLock;
            break;
        }
        try to_claim.append(alloc.arena, id);
    }

    if (code != .Success) {
        txn.respond(.{ .ErrorCode = code });
        return;
    }

    const realtime_clock: std.Io.Clock = .real;
    const now_ms = realtime_clock.now(io).toMilliseconds();

    for (to_claim.items) |id| {
        _ = photo_comp.info.markRewarded(alloc.gpa, id) catch |err| {
            log.err("failed to mark photo memory {d} rewarded for {d}: {t}", .{ id, photo_comp.player_id, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    photo_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save photo memory reward state for {d}: {t}", .{ photo_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    for (to_claim.items) |id| {
        const collect = assets.tables.photo_memory_collect.getDataById(id) orelse continue;
        reward.grantReward(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            collect.DropId,
        ) catch |err| {
            log.err("failed to grant photo memory {d} reward {d}: {t}", .{ id, collect.DropId, err });
        };
        txn.conn.push(alloc.gpa, io, pb.FragmentMemoryCollectNotify{
            .Info = .{
                .s5n = id,
                .o5n = 3,
                .kBs = now_ms,
            },
        }) catch |err| {
            log.err("failed to push photo memory collect notify for {d}: {t}", .{ id, err });
        };
    }

    txn.respond(.{ .ErrorCode = .Success });
}

fn containsInt(values: []const i32, needle: i32) bool {
    for (values) |value| {
        if (value == needle) return true;
    }
    return false;
}
