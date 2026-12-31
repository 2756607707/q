const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Transaction = @import("../handlers.zig").Transaction;
const FileSystem = common.FileSystem;
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const honami = @import("../../logic/helpers/honami_story.zig");
const activity_new40 = @import("../../logic/helpers/activity_new40.zig");
const log_capture = @import("../../log_capture.zig");

pub fn onHonamiStoryActionRequest(
    txn: *Transaction(pb.HonamiStoryActionRequest),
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

    var state = honami.loadState(scratch, fs, basic_comp.player_id) catch |err| {
        log_capture.err(.honami, "failed to load honami state for player {d}: {t}", .{ basic_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .InternalError, .Action = req.Action });
        return;
    };
    const ctx: honami.Context = .{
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
    const outcome = honami.applyAction(&ctx, &state, req) catch |err| {
        log_capture.err(.honami, "failed to apply honami action {d} for player {d}: {t}", .{
            req.Action,
            basic_comp.player_id,
            err,
        });
        txn.respond(.{ .ErrorCode = .InternalError, .Action = req.Action });
        return;
    };
    if (outcome.code != .Success) {
        txn.respond(.{
            .ErrorCode = outcome.code,
            .Action = req.Action,
            .ErrorParams = outcome.error_params,
        });
        return;
    }
    const activity_id = if (outcome.activity_id > 0) outcome.activity_id else honami.defaultActivityId(assets);
    const data = activity_new40.buildHonamiStory(.{
        .allocator = alloc.arena,
        .assets = assets,
        .fs = fs,
        .player_id = basic_comp.player_id,
        .activity_id = activity_id,
        .now = ctx.now,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
    }) catch |err| blk: {
        log_capture.err(.honami, "failed to rebuild honami data after action {d}: {t}", .{ req.Action, err });
        break :blk null;
    };
    txn.respond(.{
        .ErrorCode = .Success,
        .Action = req.Action,
        .HonamiStoryActivityData = data,
    });
}
