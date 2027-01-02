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

// 4.0 splits the single DollGrabActionRequest into per-event requests. Each
// carries the machine's entity inc id (and item for grabs); they all reuse the
// same applyAction path, only the response shape differs.
fn dollGrabContext(
    txn_conn: *@import("../Connection.zig"),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) doll_grab.Context {
    return .{
        .alloc = alloc,
        .fs = fs,
        .conn = txn_conn,
        .io = io,
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .now = std.Io.Clock.real.now(io).toSeconds(),
    };
}

fn runDollAction(
    txn: anytype,
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    action: i32,
    entity_inc_id: i32,
    item_uni_id: i32,
    showcase_entity_id: i32,
) !doll_grab.Outcome {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = doll_grab.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.doll_handler, "failed to load doll grab state for player {d}: {t}", .{ basic_comp.player_id, err });
        return .{ .code = .InternalError, .entity_id = entity_inc_id };
    };

    const ctx = dollGrabContext(txn.conn, alloc, io, fs, assets, basic_comp, inventory_comp);
    const req: pb.DollGrabActionRequest = .{
        .Action = action,
        .EntityId = entity_inc_id,
        .ItemId = item_uni_id,
        .ShowcaseEntityId = showcase_entity_id,
    };
    return doll_grab.applyAction(&ctx, &state, req) catch |err| {
        log_capture.err(.doll_handler, "failed to apply doll action {d} for player {d}: {t}", .{ action, basic_comp.player_id, err });
        return .{ .code = .InternalError, .entity_id = entity_inc_id };
    };
}

const doll_action_start: i32 = @intFromEnum(doll_grab.Action.start);
const doll_action_grab: i32 = @intFromEnum(doll_grab.Action.grab);
const doll_action_stop: i32 = @intFromEnum(doll_grab.Action.stop);
const doll_action_pause_start: i32 = @intFromEnum(doll_grab.Action.pause_start);
const doll_action_pause_end: i32 = @intFromEnum(doll_grab.Action.pause_end);
const doll_action_time_ball: i32 = @intFromEnum(doll_grab.Action.time_ball);
const doll_action_deliver: i32 = @intFromEnum(doll_grab.Action.deliver);

pub fn onDollGarbStartRequest(
    txn: *Transaction(pb.DollGarbStartRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_start, entity_inc_id, 0, 0);
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onDollGrabRequest(
    txn: *Transaction(pb.DollGrabRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_grab, entity_inc_id, txn.message.ItemUniId, 0);
    var grab_infos: std.ArrayList(pb.DollGrabItemInfo) = .empty;
    if (outcome.grab_item) |info| try grab_infos.append(alloc.arena, info);
    txn.respond(.{ .ErrorCode = outcome.code, .GrabItemInfos = grab_infos });
}

pub fn onDollGrabTimeBallRequest(
    txn: *Transaction(pb.DollGrabTimeBallRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_time_ball, entity_inc_id, txn.message.ItemUniId, 0);
    var grab_infos: std.ArrayList(pb.DollGrabItemInfo) = .empty;
    if (outcome.grab_item) |info| try grab_infos.append(alloc.arena, info);
    txn.respond(.{ .ErrorCode = outcome.code, .GrabItemInfos = grab_infos });
}

pub fn onDollGrabStopRequest(
    txn: *Transaction(pb.DollGrabStopRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_stop, entity_inc_id, 0, 0);
    txn.respond(.{
        .ErrorCode = outcome.code,
        .SessionScore = outcome.session_score,
        .HighScore = outcome.high_score,
        .AccumulatedScore = outcome.accumulated_score,
    });
}

pub fn onDollGrabPauseStartRequest(
    txn: *Transaction(pb.DollGrabPauseStartRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_pause_start, entity_inc_id, 0, 0);
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onDollGrabPauseEndRequest(
    txn: *Transaction(pb.DollGrabPauseEndRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_pause_end, entity_inc_id, 0, 0);
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onDollGarbInsertCoinRequest(
    txn: *Transaction(pb.DollGarbInsertCoinRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    // EntityIncId is i64 on the wire; a garbage value must be rejected, not
    // panic the whole (single-process) server under ReleaseSafe.
    const entity_inc_id: i32 = std.math.cast(i32, txn.message.EntityIncId) orelse {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    };
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_start, entity_inc_id, 0, 0);
    txn.respond(.{ .ErrorCode = outcome.code });
}

pub fn onDollDeliveryRequest(
    txn: *Transaction(pb.DollDeliveryRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const outcome = try runDollAction(txn, alloc, io, fs, assets, basic_comp, inventory_comp, doll_action_deliver, 0, 0, txn.message.EntityCfgId);
    var item_ids: std.ArrayList(i32) = .empty;
    try item_ids.appendSlice(alloc.arena, outcome.item_ids);
    txn.respond(.{ .ErrorCode = outcome.code, .ItemIds = item_ids });
}
