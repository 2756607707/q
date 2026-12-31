const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const doll_grab = @import("../../logic/helpers/doll_grab.zig");
const log_capture = @import("../../log_capture.zig");

pub fn onDollSmallMapInfoRequest(
    txn: *Transaction(pb.DollSmallMapInfoRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const response = doll_grab.buildSmallMapInfo(alloc, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.doll_handler, "failed to build doll small map info for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(response);
}

pub fn onDollGrabActionRequest(
    txn: *Transaction(pb.DollGrabActionRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const req = txn.message;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = doll_grab.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.doll_handler, "failed to load doll grab state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Action = req.Action, .EntityId = req.EntityId });
        return;
    };
    const ctx: doll_grab.Context = .{
        .alloc = alloc,
        .fs = fs,
        .conn = txn.conn,
        .io = io,
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .now = std.Io.Clock.real.now(io).toSeconds(),
    };
    const outcome = doll_grab.applyAction(&ctx, &state, req) catch |err| {
        log_capture.err(.doll_handler, "failed to apply doll grab action {d} for player {d}: {t}", .{
            req.Action,
            basic_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError, .Action = req.Action, .EntityId = req.EntityId });
        return;
    };
    if (outcome.code != .Success) {
        txn.respond(.{
            .ErrorCode = outcome.code,
            .Action = req.Action,
            .EntityId = outcome.entity_id,
            .SessionScore = outcome.session_score,
            .HighScore = outcome.high_score,
            .AccumulatedScore = outcome.accumulated_score,
        });
        return;
    }
    var grab_infos: std.ArrayList(pb.DollGrabItemInfo) = .empty;
    if (outcome.grab_item) |info| try grab_infos.append(alloc.arena, info);
    var item_ids: std.ArrayList(i32) = .empty;
    try item_ids.appendSlice(alloc.arena, outcome.item_ids);
    txn.respond(.{
        .ErrorCode = .Success,
        .Action = req.Action,
        .EntityId = outcome.entity_id,
        .SessionScore = outcome.session_score,
        .HighScore = outcome.high_score,
        .AccumulatedScore = outcome.accumulated_score,
        .GrabItemInfos = grab_infos,
        .ItemIds = item_ids,
    });
}
