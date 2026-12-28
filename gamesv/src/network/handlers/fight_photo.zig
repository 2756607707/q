const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerFightPhotoComponent = @import("../../logic/component/player/PlayerFightPhotoComponent.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const fight_photo = @import("../../logic/helpers/fight_photo.zig");
const reward = @import("../../logic/helpers/reward.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.fight_photo_handler);

pub fn onFightPhotoSettleRequest(
    txn: *Transaction(pb.FightPhotoSettleRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    fight_comp: *PlayerFightPhotoComponent,
    dungeon_comp: *const PlayerDungeonComponent,
) !void {
    _ = txn.message;
    const cfg = fight_photo.findLevelByInstId(assets, dungeon_comp.info.current_instance_id) orelse {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };

    const changed = fight_comp.info.markLevelFinished(alloc.gpa, cfg.Id) catch |err| {
        log.err("failed to mark fight photo level {d} finished for player {d}: {t}", .{
            cfg.Id,
            fight_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (changed) {
        fight_comp.save(fs, alloc.arena) catch |err| {
            log.err("failed to save fight photo state for player {d}: {t}", .{ fight_comp.player_id, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }

    const activity_id = fight_photo.findActivityIdForLevel(assets, cfg.Id);
    if (activity_id != 0) {
        const levels = try fight_photo.buildLevelsForActivity(alloc, assets, fight_comp.info, activity_id);
        txn.conn.push(alloc.gpa, io, pb.FightPhotoLevelDataUpdateNotify{ .levels = levels }) catch |err| {
            log.err("failed to push fight photo level update for player {d}: {t}", .{ fight_comp.player_id, err });
        };
        const statuses = try fight_photo.buildTaskStatuses(alloc, assets, fight_comp.info, activity_id);
        txn.conn.push(alloc.gpa, io, pb.FightPhotoResultNotify{
            .gG_ = cfg.Id,
            .S9n = fight_photo.findGroupIdForLevel(assets, cfg.Id),
            .ErrorCode = 0,
            .Success = true,
            .TaskStatuses = statuses,
            .ActivityId = activity_id,
        }) catch |err| {
            log.err("failed to push fight photo result for player {d}: {t}", .{ fight_comp.player_id, err });
        };
    }

    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onFightPhotoTaskRewardRequest(
    txn: *Transaction(pb.FightPhotoTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    fight_comp: *PlayerFightPhotoComponent,
) !void {
    const task_ids = txn.message.TaskIds.items;
    if (task_ids.len == 0) {
        txn.respond(.{ .ErrorCode = .PhotoFightRewardInvalidInput });
        return;
    }

    var activity_id = txn.message.ActivityId;
    if (activity_id == 0) {
        if (assets.tables.photo_fight_reward.getDataById(task_ids[0])) |first| {
            activity_id = first.ActivityId;
        }
    }
    if (activity_id == 0) {
        txn.respond(.{ .ErrorCode = .PhotoFightRewardCfgNotFound });
        return;
    }

    var seen: std.ArrayList(i32) = .empty;
    var to_claim: std.ArrayList(Assets.DataTables.PhotoFightReward) = .empty;
    for (task_ids) |task_id| {
        for (seen.items) |existing| {
            if (existing == task_id) {
                txn.respond(.{ .ErrorCode = .PhotoFightRewardInvalidInput });
                return;
            }
        }
        const row = assets.tables.photo_fight_reward.getDataById(task_id) orelse {
            txn.respond(.{ .ErrorCode = .PhotoFightRewardCfgNotFound });
            return;
        };
        if (row.ActivityId != activity_id) {
            txn.respond(.{ .ErrorCode = .PhotoFightRewardCfgNotFound });
            return;
        }
        if (fight_comp.info.isTaskRewarded(task_id)) {
            txn.respond(.{ .ErrorCode = .PhotoFightAlreadyRewarded });
            return;
        }
        if (!fight_comp.info.isLevelFinished(row.Target)) {
            txn.respond(.{ .ErrorCode = .PhotoFightCannotRewarded });
            return;
        }
        if (row.RewardId <= 0 or assets.tables.drop_package.getDataById(row.RewardId) == null) {
            txn.respond(.{ .ErrorCode = .PhotoFightRewardCfgNotFound });
            return;
        }
        try seen.append(alloc.arena, task_id);
        try to_claim.append(alloc.arena, row);
    }

    for (to_claim.items) |row| {
        _ = fight_comp.info.markTaskRewarded(alloc.gpa, row.Id) catch |err| {
            log.err("failed to mark fight photo task {d} rewarded for player {d}: {t}", .{
                row.Id,
                fight_comp.player_id,
                err,
            });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    fight_comp.save(fs, alloc.arena) catch |err| {
        log.err("failed to save fight photo state for player {d}: {t}", .{ fight_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    for (to_claim.items) |row| {
        reward.grantReward(
            fs,
            txn.conn,
            io,
            alloc,
            assets,
            inventory_comp,
            basic_comp,
            row.RewardId,
        ) catch |err| {
            log.err("failed to grant fight photo task {d} reward {d}: {t}", .{ row.Id, row.RewardId, err });
        };
    }

    const statuses = try fight_photo.buildTaskStatuses(alloc, assets, fight_comp.info, activity_id);
    txn.respond(.{
        .ErrorCode = .Success,
        .TaskStatuses = statuses,
    });
}
