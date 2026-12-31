const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../../logic/component/player/PlayerEchoComponent.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../../logic/component/player/PlayerSideQuestComponent.zig");
const condition_eval = @import("../../logic/helpers/condition_eval.zig");
const red_name = @import("../../logic/helpers/red_name.zig");
const log_capture = @import("../../log_capture.zig");

fn makeConditionCtx(
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
) condition_eval.Ctx {
    return .{
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .quest_comp = quest_comp,
        .side_quest_comp = side_quest_comp,
        .echo_comp = echo_comp,
    };
}

fn errorResponse(req: pb.RedNameInfoRequest) pb.RedNameInfoResponse {
    return .{ .ErrorCode = .InternalError, .ActivityId = req.ActivityId };
}

pub fn onRedNameInfoRequest(
    txn: *Transaction(pb.RedNameInfoRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
) !void {
    const req = txn.message;
    var state = red_name.loadState(alloc.gpa, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.red_name_handler, "failed to load red name state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(errorResponse(req));
        return;
    };
    defer state.deinit(alloc.gpa);
    const cond_ctx = makeConditionCtx(assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp);
    const response = red_name.buildInfoResponse(alloc, assets, state, req.ActivityId, cond_ctx) catch |err| {
        log_capture.err(.red_name_handler, "failed to build red name info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(errorResponse(req));
        return;
    };
    txn.respond(response);
}

pub fn onRedNameClearRequest(
    txn: *Transaction(pb.RedNameClearRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *const PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
) !void {
    const req = txn.message;
    var state = red_name.loadState(alloc.gpa, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.red_name_handler, "failed to load red name state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .ActivityId = req.ActivityId,
            .PlayId = req.PlayId,
            .IsBoss = req.IsBoss,
        });
        return;
    };
    defer state.deinit(alloc.gpa);
    const cond_ctx = makeConditionCtx(assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp);
    const outcome = red_name.applyClear(alloc, assets, state, req, cond_ctx) catch |err| {
        log_capture.err(.red_name_handler, "failed to apply red name clear for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .ActivityId = req.ActivityId,
            .PlayId = req.PlayId,
            .IsBoss = req.IsBoss,
        });
        return;
    };
    if (outcome.next_state) |next_state| {
        red_name.saveState(alloc, fs, basic_comp.player_id, next_state) catch |err| {
            log_capture.err(.red_name_handler, "failed to save red name state for player {d}: {t}", .{ basic_comp.player_id, err });
            var failed = outcome.response;
            failed.ErrorCode = .InternalError;
            txn.respond(failed);
            return;
        };
    }
    txn.respond(outcome.response);
}

pub fn onRedNameClaimRequest(
    txn: *Transaction(pb.RedNameClaimRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    quest_comp: *const PlayerQuestComponent,
    side_quest_comp: *const PlayerSideQuestComponent,
    echo_comp: *const PlayerEchoComponent,
) !void {
    const req = txn.message;
    var state = red_name.loadState(alloc.gpa, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.red_name_handler, "failed to load red name state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .ActivityId = req.ActivityId,
            .PlayId = req.PlayId,
            .IsBoss = req.IsBoss,
        });
        return;
    };
    defer state.deinit(alloc.gpa);
    const cond_ctx = makeConditionCtx(assets, basic_comp, inventory_comp, quest_comp, side_quest_comp, echo_comp);
    const outcome = red_name.claimReward(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        inventory_comp,
        basic_comp,
        state,
        req,
        cond_ctx,
    ) catch |err| {
        log_capture.err(.red_name_handler, "red name claim failed for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{
            .ErrorCode = .InternalError,
            .ActivityId = req.ActivityId,
            .PlayId = req.PlayId,
            .IsBoss = req.IsBoss,
        });
        return;
    };
    txn.respond(.{
        .ErrorCode = outcome.code,
        .ActivityId = req.ActivityId,
        .PlayId = req.PlayId,
        .IsBoss = req.IsBoss,
        .Claimed = outcome.claimed,
        .ItemMap = outcome.item_map,
    });
}
