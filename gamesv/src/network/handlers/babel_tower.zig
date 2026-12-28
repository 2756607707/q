const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const Connection = @import("../Connection.zig");
const PlayerBabelTowerComponent = @import("../../logic/component/player/PlayerBabelTowerComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const babel_tower = @import("../../logic/helpers/babel_tower.zig");
const reward = @import("../../logic/helpers/reward.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");

const log = std.log.scoped(.babel_tower_handler);

fn saveState(fs: *FileSystem, alloc: mem.Alloc, babel_comp: *PlayerBabelTowerComponent) !void {
    try babel_comp.save(fs, alloc.arena);
}

fn containsId(items: []const i32, id: i32) bool {
    for (items) |item| {
        if (item == id) return true;
    }
    return false;
}

fn pushActivityItemCount(
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    inventory_comp: *const PlayerInventoryComponent,
    activity_id: i32,
) void {
    const item_id = babel_tower.activityItemId(assets, activity_id);
    if (item_id <= 0) return;
    const count = inventory_comp.info.normalItemCount(item_id);
    babel_tower.pushItemCount(conn, alloc, io, count);
}

fn validateNormalTask(
    assets: *const Assets,
    babel_comp: *const PlayerBabelTowerComponent,
    row: Assets.DataTables.BabelTowerTask,
) pb.ErrorCode {
    if (babel_comp.info.isNormalClaimed(row.TaskId)) return .BabelTowerTaskRewarded;
    if (!babel_tower.normalTaskComplete(assets, &babel_comp.info, row.LevelId)) {
        return .BabelTowerTaskNoComplete;
    }
    return .Success;
}

pub fn onBabelTowerSetShowNameRequest(
    txn: *Transaction(pb.BabelTowerSetShowNameRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    babel_comp: *PlayerBabelTowerComponent,
) !void {
    if (assets.tables.babel_tower_activity.getDataById(txn.message.ActivityId) == null) {
        txn.respond(.{ .ErrorCode = .BabelTowerActivityNoOpen });
        return;
    }

    babel_comp.info.setShowName(alloc.gpa, txn.message.ActivityId, txn.message.ShowName) catch |err| {
        log.err("failed to set babel tower show name: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    saveState(fs, alloc, babel_comp) catch |err| {
        log.err("failed to save babel tower show name: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onBabelTowerSelectDeTermRequest(
    txn: *Transaction(pb.BabelTowerSelectDeTermRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    babel_comp: *PlayerBabelTowerComponent,
) !void {
    const level = assets.tables.babel_tower_level.getDataById(txn.message.LevelId) orelse {
        txn.respond(.{ .ErrorCode = .BabelTowerLevelNoOpen });
        return;
    };

    var selected: std.ArrayList(i32) = .empty;
    for (txn.message.DeTermIds.items) |raw_id| {
        if (raw_id <= 0) continue;
        if (containsId(selected.items, raw_id)) continue;
        const row = assets.tables.babel_tower_de_term.getDataById(raw_id) orelse {
            txn.respond(.{ .ErrorCode = .BabelTowerDeEffectNoFind });
            return;
        };
        _ = row;
        const is_fixed = containsId(level.FixBabelDeTermds, raw_id);
        if (!is_fixed and !babel_tower.isDeTermUnlocked(assets, &babel_comp.info, raw_id)) {
            txn.respond(.{ .ErrorCode = .BabelTowerDeTermNoUnlock });
            return;
        }
        try selected.append(alloc.arena, raw_id);
    }

    if (!babel_tower.checkDeTermMutex(assets, level, selected.items)) {
        txn.respond(.{ .ErrorCode = .BabelTowerDeEffectMutex });
        return;
    }

    babel_comp.info.setDeTermSelection(alloc.gpa, level.Id, selected.items) catch |err| {
        log.err("failed to save babel tower deTerm selection for level {d}: {t}", .{ level.Id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    saveState(fs, alloc, babel_comp) catch |err| {
        log.err("failed to persist babel tower deTerm selection for level {d}: {t}", .{ level.Id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
    babel_tower.pushLevelInfos(txn.conn, alloc, io, assets, &babel_comp.info, level.ActivityId);
}

pub fn onBabelTowerResetLevelRequest(
    txn: *Transaction(pb.BabelTowerResetLevelRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    babel_comp: *PlayerBabelTowerComponent,
) !void {
    const level = assets.tables.babel_tower_level.getDataById(txn.message.LevelId) orelse {
        txn.respond(.{ .ErrorCode = .BabelTowerLevelNoOpen });
        return;
    };

    _ = babel_comp.info.resetLevel(alloc.gpa, level.Id) catch |err| {
        log.err("failed to reset babel tower level {d}: {t}", .{ level.Id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    saveState(fs, alloc, babel_comp) catch |err| {
        log.err("failed to persist babel tower reset level {d}: {t}", .{ level.Id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    txn.respond(.{ .ErrorCode = .Success });
    babel_tower.pushLevelInfos(txn.conn, alloc, io, assets, &babel_comp.info, level.ActivityId);
    babel_tower.pushUnlockNotifies(txn.conn, alloc, io, assets, &babel_comp.info);
}

pub fn onBabelTowerTaskRewardRequest(
    txn: *Transaction(pb.BabelTowerTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    babel_comp: *PlayerBabelTowerComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    var ids: std.ArrayList(i32) = .empty;
    if (req.TaskIds.items.len > 0) {
        try ids.appendSlice(alloc.arena, req.TaskIds.items);
    } else if (req.TaskId > 0) {
        try ids.append(alloc.arena, req.TaskId);
    } else {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    var rows: std.ArrayList(Assets.DataTables.BabelTowerTask) = .empty;
    for (ids.items) |task_id| {
        if (task_id <= 0) {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        }
        for (rows.items) |existing| {
            if (existing.TaskId == task_id) {
                txn.respond(.{ .ErrorCode = .BabelTowerTaskRewarded });
                return;
            }
        }
        const row = assets.tables.babel_tower_task.getDataById(task_id) orelse {
            txn.respond(.{ .ErrorCode = .BabelTowerTaskNoComplete });
            return;
        };
        if (req.ActivityId > 0 and row.ActivityId != req.ActivityId) {
            txn.respond(.{ .ErrorCode = .RequestParamError });
            return;
        }
        const code = validateNormalTask(assets, babel_comp, row);
        if (code != .Success) {
            txn.respond(.{ .ErrorCode = code });
            return;
        }
        try rows.append(alloc.arena, row);
    }

    for (rows.items) |row| {
        _ = babel_comp.info.markNormalClaimed(alloc.gpa, row.TaskId) catch |err| {
            log.err("failed to mark babel tower task {d} claimed: {t}", .{ row.TaskId, err });
            txn.respond(.{ .ErrorCode = .InternalError });
            return;
        };
    }
    saveState(fs, alloc, babel_comp) catch |err| {
        log.err("failed to persist babel tower task claims: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    for (rows.items) |row| {
        reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, row.DropId) catch |err| {
            log.err("failed to grant babel tower task {d} reward {d}: {t}", .{ row.TaskId, row.DropId, err });
        };
    }

    txn.respond(.{ .ErrorCode = .Success });

    if (rows.items.len > 0) {
        const activity_id = if (req.ActivityId > 0) req.ActivityId else rows.items[0].ActivityId;
        const now = babel_tower.nowSeconds(io);
        babel_tower.pushNormalQuestNotify(txn.conn, alloc, io, assets, &babel_comp.info, activity_id, now);
        pushActivityItemCount(txn.conn, alloc, io, assets, inventory_comp, activity_id);
    }
}

pub fn onBabelTowerDailyTaskRewardRequest(
    txn: *Transaction(pb.BabelTowerDailyTaskRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    babel_comp: *PlayerBabelTowerComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const task_id = txn.message.TaskId;
    const row = assets.tables.babel_tower_daily_task.getDataById(task_id) orelse {
        txn.respond(.{ .ErrorCode = .BabelTowerNoDailyTask });
        return;
    };

    const now = babel_tower.nowSeconds(io);
    const day = DailyResetScheduler.dayIndex(now);
    if (!babel_tower.isSelectedDailyTask(assets, row, day)) {
        txn.respond(.{ .ErrorCode = .BabelTowerNoDailyTask });
        return;
    }
    if (babel_comp.info.dailyClaimedOn(task_id, day)) {
        txn.respond(.{ .ErrorCode = .BabelTowerTaskRewarded });
        return;
    }

    _ = babel_comp.info.markDailyClaimed(alloc.gpa, task_id, day) catch |err| {
        log.err("failed to mark babel tower daily task {d} claimed: {t}", .{ task_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    saveState(fs, alloc, babel_comp) catch |err| {
        log.err("failed to persist babel tower daily task claim: {t}", .{err});
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };

    reward.grantReward(fs, txn.conn, io, alloc, assets, inventory_comp, basic_comp, row.DropId) catch |err| {
        log.err("failed to grant babel tower daily task {d} reward {d}: {t}", .{ task_id, row.DropId, err });
    };

    txn.respond(.{ .ErrorCode = .Success });
    babel_tower.pushDailyQuestNotify(txn.conn, alloc, io, assets, &babel_comp.info, row.ActivityId, now);
    pushActivityItemCount(txn.conn, alloc, io, assets, inventory_comp, row.ActivityId);
}

pub fn onBabelTowerSettlementRequest(
    txn: *Transaction(pb.BabelTowerSettlementRequest),
) !void {
    _ = txn.message;
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onBabelTowerRankDataRequest(
    txn: *Transaction(pb.BabelTowerRankDataRequest),
    alloc: mem.Alloc,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    babel_comp: *PlayerBabelTowerComponent,
) !void {
    const activity_id = txn.message.ActivityId;
    const info = &babel_comp.info;
    var floors: std.ArrayList(pb.BabelTowerRankFloor) = .empty;

    for (assets.tables.babel_tower_level.items) |level| {
        if (activity_id != 0 and level.ActivityId != activity_id) continue;
        const progress = info.findLevel(level.Id) orelse continue;
        if (!progress.passed and progress.best_star <= 0) continue;

        var role_entries: std.ArrayList(pb.BabelTowerRankRole) = .empty;
        for (progress.pass_role_ids) |role_id| {
            try role_entries.append(alloc.arena, .{
                .Q6n = role_id,
                .Ebs = 1,
            });
        }
        try floors.append(alloc.arena, .{
            .e8n = level.Id,
            .rxs = progress.best_star,
            .Y2s = progress.best_time,
            .Ph0 = role_entries,
        });
    }

    const self_rank: pb.BabelTowerRankInfo = .{
        .mPc = floors,
        .W5n = basic_comp.player_id,
        .H8n = try alloc.arena.dupe(u8, basic_comp.info.attributes.name),
        .dSs = basic_comp.info.attributes.head_photo,
        .w8d = 0,
        .L8d = 0,
        .lnc = info.showName(activity_id),
    };

    txn.respond(.{
        .ErrorCode = .Success,
        .SelfRank = self_rank,
        .FriendRanks = .empty,
    });
}
