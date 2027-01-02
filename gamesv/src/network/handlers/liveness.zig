const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const PlayerLivenessComponent = @import("../../logic/component/player/PlayerLivenessComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerResetComponent = @import("../../logic/component/player/PlayerResetComponent.zig");
const PlayerMapComponent = @import("../../logic/component/player/PlayerMapComponent.zig");
const Reward = @import("../../logic/helpers/reward.zig");
const liveness_helper = @import("../../logic/helpers/liveness.zig");
const achievement = @import("../../logic/helpers/achievement.zig");
const achievement_families = @import("../../logic/helpers/achievement_families.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const log_capture = @import("../../log_capture.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.liveness_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn makeContext(
    txn_conn: *@import("../../network/Connection.zig"),
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    assets: *const Assets,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: ?*const PlayerResetComponent,
    map_comp: ?*const PlayerMapComponent,
) liveness_helper.Context {
    return .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = txn_conn,
        .io = io,
        .liveness_comp = liveness_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
        .reset_comp = reset_comp,
        .map_comp = map_comp,
    };
}

pub fn onLivenessRequest(
    txn: *Transaction(pb.LivenessRequest),
    alloc: mem.Alloc,
    io: std.Io,
    assets: *const Assets,
    fs: *FileSystem,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *const PlayerResetComponent,
    map_comp: *const PlayerMapComponent,
) !void {
    const ctx = makeContext(
        txn.conn,
        alloc,
        fs,
        io,
        assets,
        liveness_comp,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        reset_comp,
        map_comp,
    );
    const now = nowSeconds(io);
    _ = try liveness_helper.ensureDaily(&ctx, now);
    const info = try liveness_helper.buildInfoPb(&ctx, now);
    txn.respond(.{ .LivenessInfo = info });
}

pub fn onLivenessTakeRequest(
    txn: *Transaction(pb.LivenessTakeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    liveness_comp: *PlayerLivenessComponent,
    inventory_comp: *PlayerInventoryComponent,
    basic_comp: *PlayerBasicComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *const PlayerResetComponent,
    map_comp: *const PlayerMapComponent,
) !void {
    const ctx = makeContext(
        txn.conn,
        alloc,
        fs,
        io,
        assets,
        liveness_comp,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        reset_comp,
        map_comp,
    );
    const now = nowSeconds(io);
    _ = try liveness_helper.ensureDaily(&ctx, now);

    const resp = try liveness_helper.claimMilestones(&ctx, txn.message.Ids.items);
    txn.respond(resp);
    if (resp.ErrorCode) |code| {
        if (code == .Success) liveness_helper.pushUpdate(&ctx, now);
    }
}

pub fn onLivenessTaskClaimRequest(
    txn: *Transaction(pb.LivenessTaskClaimRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *const PlayerResetComponent,
    map_comp: *const PlayerMapComponent,
) !void {
    const ctx = makeContext(
        txn.conn,
        alloc,
        fs,
        io,
        assets,
        liveness_comp,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        reset_comp,
        map_comp,
    );
    const now = nowSeconds(io);
    _ = liveness_helper.ensureDaily(&ctx, now) catch |err| {
        log_capture.err(.liveness_handler, "failed to prepare daily liveness for player {d}: {t}", .{ liveness_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const resp = liveness_helper.claimTasks(&ctx, txn.message.TaskIds.items) catch |err| {
        log_capture.err(.liveness_handler, "failed to commit liveness task claim for player {d}: {t}", .{ liveness_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (resp.ErrorCode) |code| {
        if (code != .Success) {
            txn.respond(.{ .ErrorCode = code });
            return;
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .TaskIds = resp.TaskIds,
        .LivenessInfo = liveness_helper.buildInfoPb(&ctx, now) catch null,
        .LivenessCount = liveness_comp.info.liveness_count,
    });
}

// 4.0 entry for the daily-task reward: same payload as the 3.8 name, but the
// response only echoes the accepted task ids (the client refreshes its own
// liveness panel from the notify instead).
pub fn onLivenessTaskTakeRequest(
    txn: *Transaction(pb.LivenessTaskTakeRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    liveness_comp: *PlayerLivenessComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
    reset_comp: *const PlayerResetComponent,
    map_comp: *const PlayerMapComponent,
) !void {
    const ctx = makeContext(
        txn.conn,
        alloc,
        fs,
        io,
        assets,
        liveness_comp,
        basic_comp,
        inventory_comp,
        quest_comp,
        side_quest_comp,
        echo_comp,
        reset_comp,
        map_comp,
    );
    const now = nowSeconds(io);
    _ = liveness_helper.ensureDaily(&ctx, now) catch |err| {
        log_capture.err(.liveness_handler, "failed to prepare daily liveness for player {d}: {t}", .{ liveness_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    const resp = liveness_helper.claimTasks(&ctx, txn.message.TaskIds.items) catch |err| {
        log_capture.err(.liveness_handler, "failed to commit liveness task take for player {d}: {t}", .{ liveness_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    if (resp.ErrorCode) |code| {
        if (code != .Success) {
            txn.respond(.{ .ErrorCode = code });
            return;
        }
    }
    try txn.conn.push(alloc.gpa, io, pb.LivenessUpdateNotify{
        .LivenessInfo = liveness_helper.buildInfoPb(&ctx, now) catch null,
    });
    txn.respond(.{ .ErrorCode = .Success, .TaskIds = resp.TaskIds });
}
