const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const FileSystem = common.FileSystem;
const file_util = @import("../../fs/file_util.zig");
const DartState = @import("../../fs/DartState.zig");
const log_capture = @import("../../log_capture.zig");
const dart = @import("../../logic/helpers/dart.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");

// DartLevelFinishRequest{LevelId} is sent after the client-run match settles.
// The response carries only ErrorCode, so first-clear rewards go out through
// the ordinary item notifications inside dart.applyFinish.
pub fn onDartLevelFinishRequest(
    txn: *Transaction(pb.DartLevelFinishRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const level_id = txn.message.LevelId;
    if (level_id <= 0) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }
    const ctx: dart.Context = .{
        .alloc = alloc,
        .fs = fs,
        .conn = conn,
        .io = io,
        .assets = assets,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
    };
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    var state = dart.loadState(scratch_state.allocator(), fs, basic_comp.player_id) catch |err| {
        log_capture.err(.dart_handler, "failed to load dart state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    // The ledger is copied into alloc.arena before any grant touches the save.
    const outcome = dart.applyFinish(&ctx, &state, level_id) catch |err| {
        log_capture.err(.dart_handler, "failed to finish dart level {d} for player {d}: {t}", .{
            level_id,
            basic_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = outcome.code });
}

// DartLevelGroupRequest{LevelGroupId} answers with the group ladder
// (DartLevelGroup.LevelGroup) minus the levels not cleared yet.
pub fn onDartLevelGroupRequest(
    txn: *Transaction(pb.DartLevelGroupRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const group_id = txn.message.LevelGroupId;
    var level_ids: std.ArrayList(i32) = .empty;
    const row = assets.tables.dart_level_group.getDataById(group_id) orelse {
        txn.respond(.{ .ErrorCode = .ErrDartLevelGroupConfigNotFound, .LevelId = level_ids });
        return;
    };
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const state = dart.loadState(scratch_state.allocator(), fs, basic_comp.player_id) catch DartState.default;
    for (row.LevelGroup) |level_id| {
        if (dart.hasFinished(&state, level_id)) {
            try level_ids.append(alloc.arena, level_id);
        }
    }
    txn.respond(.{ .ErrorCode = .Success, .LevelId = level_ids });
}

// DartLevelItemRequest has no fields; the response reports the equipped dart.
pub fn onDartLevelItemRequest(
    txn: *Transaction(pb.DartLevelItemRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const state = dart.loadState(scratch_state.allocator(), fs, basic_comp.player_id) catch DartState.default;
    txn.respond(.{ .ErrorCode = .Success, .DartItemId = state.equipped_dart_id });
}

// DartLevelEquipRequest{DartItemId} selects the dart; unknown ids are
// rejected with ErrDartItemConfigNotFound.
pub fn onDartLevelEquipRequest(
    txn: *Transaction(pb.DartLevelEquipRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
) !void {
    const dart_item_id = txn.message.DartItemId;
    if (dart_item_id <= 0 or assets.tables.dart_item.getDataById(dart_item_id) == null) {
        txn.respond(.{ .ErrorCode = .ErrDartItemConfigNotFound });
        return;
    }
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    var state = dart.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.dart_handler, "failed to load dart state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    state.equipped_dart_id = dart_item_id;
    const path = try std.fmt.allocPrint(alloc.arena, "player/{d}/{s}", .{ basic_comp.player_id, DartState.data_path });
    const content = try file_util.serializeZon(alloc.arena, state);
    fs.writeFile(path, content) catch |err| {
        log_capture.err(.dart_handler, "failed to save dart equip for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError });
        return;
    };
    txn.respond(.{ .ErrorCode = .Success });
}
