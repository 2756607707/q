const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const ActivityExtraInfo = @import("../../fs/ActivityExtraInfo.zig");
const PlayerActivityExtraComponent = @import("../../logic/component/player/PlayerActivityExtraComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");

const log = std.log.scoped(.activity_extra);

pub fn onActivityReadRequest(
    txn: *Transaction(pb.ActivityReadRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const activity_id = txn.message.ActivityId;
    if (assets.tables.activity.getDataById(activity_id) == null) {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    }
    if (ActivityExtraInfo.isActivityRead(activity_extra.info, activity_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    const next = try ActivityExtraInfo.withReadActivity(alloc.arena, activity_extra.info, activity_id);
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save activity read state {d} for {d}: {t}", .{
            activity_id,
            activity_extra.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onActivityPreOpenRequest(
    txn: *Transaction(pb.ActivityPreOpenRequest),
    activity_extra: *PlayerActivityExtraComponent,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    echo_comp: *const PlayerEchoComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    fs: *FileSystem,
    alloc: mem.Alloc,
) !void {
    const activity_id = txn.message.ActivityId;
    const config = assets.tables.activity.getDataById(activity_id) orelse {
        txn.respond(.{ .ErrorCode = .ActivityConfigNotFind });
        return;
    };
    if (config.PreOpenCondition <= 0) {
        txn.respond(.{ .ErrorCode = .ErrActivityPreOpenLock });
        return;
    }
    if (ActivityExtraInfo.isActivityPreOpen(activity_extra.info, activity_id)) {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }
    const condition_context: condition_eval.Ctx = .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .shop_comp = null,
    };
    if (!condition_eval.evaluateGroup(condition_context, config.PreOpenCondition)) {
        txn.respond(.{ .ErrorCode = .ErrActivityPreOpenLock });
        return;
    }

    const next = try ActivityExtraInfo.withPreopenActivity(alloc.arena, activity_extra.info, activity_id);
    activity_extra.applyInfo(fs, alloc.gpa, alloc.arena, next) catch |err| {
        log.err("failed to save activity preopen state {d} for {d}: {t}", .{
            activity_id,
            activity_extra.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}
