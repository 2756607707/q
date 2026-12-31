const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const FileSystem = common.FileSystem;
const file_util = @import("../../fs/file_util.zig");
const DartState = @import("../../fs/DartState.zig");
const item_txn = @import("item_txn.zig");
const world_reward = @import("world_reward.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
};

pub fn loadState(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !DartState {
    const loaded = try file_util.loadZon(
        DartState,
        arena,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, DartState.data_path },
    );
    return loaded orelse DartState{};
}

pub fn hasFinished(state: *const DartState, level_id: i32) bool {
    for (state.finished_levels) |id| {
        if (id == level_id) return true;
    }
    return false;
}

pub fn markFinished(arena: std.mem.Allocator, state: *DartState, level_id: i32) !void {
    if (hasFinished(state, level_id)) return;
    const next = try arena.alloc(i32, state.finished_levels.len + 1);
    @memcpy(next[0..state.finished_levels.len], state.finished_levels);
    next[state.finished_levels.len] = level_id;
    state.finished_levels = next;
}

pub fn groupLevels(assets: *const Assets, group_id: i32) []const i32 {
    const row = assets.tables.dart_level_group.getDataById(group_id) orelse return &.{};
    return row.LevelGroup;
}

fn saveState(ctx: *const Context, state: *const DartState) !FileSystem.Save {
    return .{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.player_id, DartState.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, state),
    };
}

const log = std.log.scoped(.dart);

pub const FinishOutcome = struct {
    code: pb.ErrorCode = .Success,
    first_clear: bool = false,
};

fn failedOutcome(code: pb.ErrorCode) FinishOutcome {
    return .{ .code = code, .first_clear = false };
}

pub fn applyFinish(
    ctx: *const Context,
    state: *DartState,
    level_id: i32,
) !FinishOutcome {
    if (level_id <= 0) return failedOutcome(.RequestParamError);
    const row = ctx.assets.tables.dart_level.getDataById(level_id) orelse
        return failedOutcome(.ErrDartLevelConfigNotFound);
    // DartLevel.UnlockId lists the levels that must be cleared first; the 4.0
    // client enforces it locally and its server reports
    // ErrDartLevelPreLevelNotFinish, so mirror that check.
    for (row.UnlockId) |pre| {
        if (!hasFinished(state, pre)) return failedOutcome(.ErrDartLevelPreLevelNotFinish);
    }
    if (hasFinished(state, level_id)) return failedOutcome(.ErrDartLevelAlreadyFinish);

    try markFinished(ctx.alloc.arena, state, level_id);

    var grants: std.ArrayList(item_txn.Item) = .empty;
    if (row.RewardId > 0) {
        var resolved: std.ArrayList(world_reward.Item) = .empty;
        try world_reward.resolveReward(ctx.assets, row.RewardId, &resolved, ctx.alloc.arena);
        for (resolved.items) |item| {
            if (item.id <= 0 or item.count <= 0) continue;
            try grants.append(ctx.alloc.arena, .{ .id = item.id, .count = item.count });
        }
    }

    const save = try saveState(ctx, state);
    const extras = [_]FileSystem.Save{save};
    const empty_consumes: []const item_txn.Item = &.{};
    _ = item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        empty_consumes,
        grants.items,
        &extras,
    ) catch |err| switch (err) {
        error.EmptyReward => {
            // A level whose DropPackage resolves to nothing still records the
            // clear; the DartLevel table may legitimately carry no reward.
            ctx.fs.writeFile(save.path, save.content) catch |werr| {
                log.err("failed to save dart state for player {d}: {t}", .{ ctx.player_id, werr });
                return werr;
            };
        },
        else => return err,
    };

    log.info("dart level {d} finished for player {d} (reward {d})", .{ level_id, ctx.player_id, row.RewardId });
    return .{ .code = .Success, .first_clear = true };
}
