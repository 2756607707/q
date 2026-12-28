const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");
const WeeklyFrameworkState = @import("../../fs/WeeklyFrameworkState.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");
const weekly = @import("../../logic/helpers/weekly_framework.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.weekly_framework_handler);

fn nowSeconds(io: std.Io) i64 {
    const realtime_clock: std.Io.Clock = .real;
    return realtime_clock.now(io).toSeconds();
}

fn loadOrEmpty(
    scratch: std.mem.Allocator,
    fs: *FileSystem,
    player_id: i32,
) WeeklyFrameworkState {
    return weekly.loadState(scratch, fs, player_id) catch |err| blk: {
        log.err("failed to load weekly framework state for player {d}: {t}", .{ player_id, err });
        break :blk .{};
    };
}

fn makeContext(
    conn: *@import("../../network/Connection.zig"),
    alloc: mem.Alloc,
    fs: *FileSystem,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    scratch: std.mem.Allocator,
) weekly.Context {
    return .{
        .alloc = alloc,
        .fs = fs,
        .assets = assets,
        .conn = conn,
        .io = io,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .player_id = basic_comp.player_id,
        .scratch = scratch,
    };
}

pub fn onWeeklyFrameworkInfoRequest(
    txn: *Transaction(pb.WeeklyFrameworkInfoRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var state = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const ctx = makeContext(txn.conn, alloc, fs, io, assets, basic_comp, inventory_comp, scratch);
    const now = nowSeconds(io);

    _ = try weekly.rolloverIfNeeded(&ctx, &state, now);
    const info = try weekly.buildInfoPb(&ctx, state, now);
    txn.respond(.{
        .ErrorCode = .Success,
        .FrameworkInfo = info,
    });
}

pub fn onWeeklyFrameworkScoreRewardRequest(
    txn: *Transaction(pb.WeeklyFrameworkScoreRewardRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();

    var state = loadOrEmpty(scratch, fs, basic_comp.player_id);
    const ctx = makeContext(txn.conn, alloc, fs, io, assets, basic_comp, inventory_comp, scratch);
    const now = nowSeconds(io);

    _ = try weekly.rolloverIfNeeded(&ctx, &state, now);
    const code = weekly.claimScoreRewards(&ctx, &state, txn.message.Ids.items, now) catch |err| blk: {
        log.err("failed to claim weekly score rewards for player {d}: {t}", .{
            basic_comp.player_id,
            err,
        });
        break :blk pb.ErrorCode.InternalError;
    };
    txn.respond(.{ .ErrorCode = code });
    if (code == .Success) {
        weekly.pushInfoNotify(&ctx, state, now);
    }
}
