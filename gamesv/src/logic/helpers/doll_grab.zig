const std = @import("std");
const pb = @import("proto").pb;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Connection = @import("../../network/Connection.zig");
const FileSystem = common.FileSystem;
const file_util = @import("../../fs/file_util.zig");
const DollGrabState = @import("../../fs/DollGrabState.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const Reward = @import("reward.zig");
const item_txn = @import("item_txn.zig");

const log = std.log.scoped(.doll_grab);

/// Custom 4.0 protocol action codes for the DollGrab machine lifecycle.
/// Every reward comes from DollGrabItemsCsv.DropId; scoring comes from
/// InfiniteModeScore and time balls from AddTime.
pub const Action = enum(i32) {
    start = 1,
    grab = 2,
    stop = 3,
    pause_start = 4,
    pause_end = 5,
    time_ball = 6,
    deliver = 7,
};

pub const Context = struct {
    alloc: mem.Alloc,
    fs: *FileSystem,
    conn: *Connection,
    io: std.Io,
    assets: *const Assets,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    player_id: i32,
    now: i64,
};

pub const Outcome = struct {
    code: pb.ErrorCode = .Success,
    entity_id: i32 = 0,
    session_score: i32 = 0,
    high_score: i32 = 0,
    accumulated_score: i32 = 0,
    grab_item: ?pb.DollGrabItemInfo = null,
    item_ids: []const i32 = &.{},
};

pub fn loadState(arena: std.mem.Allocator, fs: *FileSystem, player_id: i32) !DollGrabState {
    const loaded = try file_util.loadZon(
        DollGrabState,
        arena,
        arena,
        fs,
        "player/{d}/{s}",
        .{ player_id, DollGrabState.data_path },
    );
    return loaded orelse DollGrabState{};
}

fn satAdd(a: i32, b: i32) i32 {
    return std.math.add(i32, a, b) catch std.math.maxInt(i32);
}

fn deepCopy(arena: std.mem.Allocator, state: DollGrabState) !DollGrabState {
    const machines = try arena.alloc(DollGrabState.MachineState, state.machines.len);
    for (state.machines, 0..) |machine, i| {
        var copy = machine;
        copy.pending_item_ids = try arena.dupe(i32, machine.pending_item_ids);
        machines[i] = copy;
    }
    const deliveries = try arena.alloc(DollGrabState.DeliveryState, state.deliveries.len);
    for (state.deliveries, 0..) |delivery, i| {
        var copy = delivery;
        copy.doll_ids = try arena.dupe(i32, delivery.doll_ids);
        deliveries[i] = copy;
    }
    return .{
        .machines = machines,
        .deliveries = deliveries,
        .collected = try arena.dupe(DollGrabState.ItemCount, state.collected),
    };
}

fn machineIndex(state: *const DollGrabState, entity_id: i32) ?usize {
    for (state.machines, 0..) |machine, index| {
        if (machine.entity_id == entity_id) return index;
    }
    return null;
}

fn putMachine(arena: std.mem.Allocator, state: *DollGrabState, entry: DollGrabState.MachineState) !void {
    const next = try arena.alloc(DollGrabState.MachineState, state.machines.len + 1);
    var written: usize = 0;
    var replaced = false;
    for (state.machines) |machine| {
        if (machine.entity_id == entry.entity_id) {
            next[written] = entry;
            replaced = true;
        } else {
            next[written] = machine;
        }
        written += 1;
    }
    if (!replaced) next[written] = entry;
    state.machines = if (replaced) next[0..written] else next[0 .. written + 1];
}

fn collectedCount(state: *const DollGrabState, item_id: i32) i32 {
    for (state.collected) |entry| {
        if (entry.item_id == item_id) return entry.count;
    }
    return 0;
}

fn setCollectedCount(arena: std.mem.Allocator, state: *DollGrabState, item_id: i32, count: i32) !void {
    for (state.collected) |*entry| {
        if (entry.item_id == item_id) {
            entry.count = count;
            return;
        }
    }
    const next = try arena.alloc(DollGrabState.ItemCount, state.collected.len + 1);
    @memcpy(next[0..state.collected.len], state.collected);
    next[state.collected.len] = .{ .item_id = item_id, .count = count };
    state.collected = next;
}

fn appendPending(arena: std.mem.Allocator, machine: *DollGrabState.MachineState, item_id: i32) !void {
    const next = try arena.alloc(i32, machine.pending_item_ids.len + 1);
    @memcpy(next[0..machine.pending_item_ids.len], machine.pending_item_ids);
    next[machine.pending_item_ids.len] = item_id;
    machine.pending_item_ids = next;
}

fn appendDrop(
    assets: *const Assets,
    drop_id: i32,
    grants: *std.ArrayList(item_txn.Item),
    arena: std.mem.Allocator,
) !usize {
    if (drop_id <= 0) return 0;
    var resolved: std.ArrayList(Reward.Item) = .empty;
    try Reward.resolveReward(assets, drop_id, &resolved, arena);
    var added: usize = 0;
    for (resolved.items) |item| {
        if (item.id <= 0 or item.count <= 0) continue;
        try grants.append(arena, .{ .id = item.id, .count = item.count });
        added += 1;
    }
    return added;
}

fn commit(
    ctx: *const Context,
    next: DollGrabState,
    grants: []const item_txn.Item,
) !void {
    const save: FileSystem.Save = .{
        .path = try std.fmt.allocPrint(ctx.alloc.arena, "player/{d}/{s}", .{ ctx.player_id, DollGrabState.data_path }),
        .content = try file_util.serializeZon(ctx.alloc.arena, next),
    };
    const extras = [_]FileSystem.Save{save};
    const empty_consumes: []const item_txn.Item = &.{};
    _ = try item_txn.transact(
        ctx.alloc,
        ctx.fs,
        ctx.conn,
        ctx.io,
        ctx.assets,
        ctx.inventory_comp,
        ctx.basic_comp,
        empty_consumes,
        grants,
        &extras,
    );
}

fn outcomeFor(state: *const DollGrabState, entity_id: i32) Outcome {
    if (machineIndex(state, entity_id)) |index| {
        const machine = state.machines[index];
        return .{
            .entity_id = entity_id,
            .session_score = machine.session_score,
            .high_score = machine.high_score,
            .accumulated_score = machine.accumulated_score,
        };
    }
    return .{ .entity_id = entity_id };
}

pub fn applyAction(ctx: *const Context, state: *DollGrabState, req: pb.DollGrabActionRequest) !Outcome {
    const action = std.enums.fromInt(Action, req.Action) orelse {
        return .{ .code = .RequestParamError, .entity_id = req.EntityId };
    };
    var next = try deepCopy(ctx.alloc.arena, state.*);
    var grants: std.ArrayList(item_txn.Item) = .empty;
    return switch (action) {
        .start => blk: {
            if (req.EntityId <= 0) break :blk Outcome{ .code = .ErrGrabMachineEntityNotConfig, .entity_id = req.EntityId };
            var machine: DollGrabState.MachineState = if (machineIndex(&next, req.EntityId)) |index|
                next.machines[index]
            else
                DollGrabState.MachineState{ .entity_id = req.EntityId };
            if (machine.playing) break :blk Outcome{ .code = .ErrPlayerAlreadyPlaying, .entity_id = req.EntityId };
            machine.playing = true;
            machine.paused = false;
            machine.session_score = 0;
            machine.pending_item_ids = &.{};
            try putMachine(ctx.alloc.arena, &next, machine);
            try commit(ctx, next, grants.items);
            state.* = next;
            break :blk outcomeFor(state, req.EntityId);
        },
        .grab, .time_ball => blk: {
            const index = machineIndex(&next, req.EntityId) orelse
                break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            var machine = next.machines[index];
            if (!machine.playing) break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            if (machine.paused) break :blk Outcome{ .code = .ErrDollGrabAlreadyPaused, .entity_id = req.EntityId };
            const row = ctx.assets.tables.doll_grab_items_csv.getDataById(req.ItemId) orelse
                break :blk Outcome{ .code = .ErrGrabItemNotInConfig, .entity_id = req.EntityId };
            const have = collectedCount(&next, row.Id);
            if (row.MaxGetCount > 0 and have >= row.MaxGetCount)
                break :blk Outcome{ .code = .ErrItemHasBeenClipped, .entity_id = req.EntityId };
            if (action == .time_ball and row.AddTime <= 0)
                break :blk Outcome{ .code = .ErrGrabItemTypeMismatch, .entity_id = req.EntityId };

            const grab_item: pb.DollGrabItemInfo = .{ .ItemId = row.Id, .ItemCount = have + 1 };
            if (row.AddTime > 0) {
                try setCollectedCount(ctx.alloc.arena, &next, row.Id, have + 1);
            } else if (row.InfiniteModeScore > 0) {
                try setCollectedCount(ctx.alloc.arena, &next, row.Id, have + 1);
                machine.session_score = satAdd(machine.session_score, row.InfiniteModeScore);
                if (machine.session_score > machine.high_score) machine.high_score = machine.session_score;
                try putMachine(ctx.alloc.arena, &next, machine);
            } else {
                if (row.DropId <= 0) break :blk Outcome{ .code = .ErrDollGrabNoCsvConfig, .entity_id = req.EntityId };
                const added = try appendDrop(ctx.assets, row.DropId, &grants, ctx.alloc.arena);
                if (added == 0) break :blk Outcome{ .code = .ErrDollMachineDropReward, .entity_id = req.EntityId };
                try setCollectedCount(ctx.alloc.arena, &next, row.Id, have + 1);
                if (row.BindingItemId > 0) {
                    try appendPending(ctx.alloc.arena, &machine, row.Id);
                    try putMachine(ctx.alloc.arena, &next, machine);
                }
            }
            try commit(ctx, next, grants.items);
            state.* = next;
            var outcome = outcomeFor(state, req.EntityId);
            outcome.grab_item = grab_item;
            break :blk outcome;
        },
        .stop => blk: {
            const index = machineIndex(&next, req.EntityId) orelse
                break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            var machine = next.machines[index];
            if (!machine.playing) break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            machine.accumulated_score = satAdd(machine.accumulated_score, machine.session_score);
            if (machine.session_score > machine.high_score) machine.high_score = machine.session_score;
            machine.session_score = 0;
            machine.playing = false;
            machine.paused = false;
            try putMachine(ctx.alloc.arena, &next, machine);
            try commit(ctx, next, grants.items);
            state.* = next;
            break :blk outcomeFor(state, req.EntityId);
        },
        .pause_start => blk: {
            const index = machineIndex(&next, req.EntityId) orelse
                break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            var machine = next.machines[index];
            if (!machine.playing) break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            if (machine.paused) break :blk Outcome{ .code = .ErrDollGrabAlreadyPaused, .entity_id = req.EntityId };
            machine.paused = true;
            try putMachine(ctx.alloc.arena, &next, machine);
            try commit(ctx, next, grants.items);
            state.* = next;
            break :blk outcomeFor(state, req.EntityId);
        },
        .pause_end => blk: {
            const index = machineIndex(&next, req.EntityId) orelse
                break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            var machine = next.machines[index];
            if (!machine.playing) break :blk Outcome{ .code = .ErrPlayerNotStartedPlaying, .entity_id = req.EntityId };
            if (!machine.paused) break :blk Outcome{ .code = .ErrDollGrabNotPaused, .entity_id = req.EntityId };
            machine.paused = false;
            try putMachine(ctx.alloc.arena, &next, machine);
            try commit(ctx, next, grants.items);
            state.* = next;
            break :blk outcomeFor(state, req.EntityId);
        },
        .deliver => blk: {
            const showcase = if (req.ShowcaseEntityId > 0) req.ShowcaseEntityId else req.EntityId;
            if (showcase <= 0) break :blk Outcome{ .code = .ErrGrabShowcaseEntityNotConfig, .entity_id = req.EntityId };
            var delivered: std.ArrayList(i32) = .empty;
            var machine_indices: [1]usize = undefined;
            var index_count: usize = 0;
            if (req.EntityId > 0) {
                const idx = machineIndex(&next, req.EntityId) orelse
                    break :blk Outcome{ .code = .ErrPlayerBagNotDoll, .entity_id = req.EntityId };
                machine_indices[0] = idx;
                index_count = 1;
            } else {
                // No machine specified: collect pending dolls from the first
                // machine that has any so delivery stays deterministic.
                var found = false;
                for (next.machines, 0..) |machine, idx| {
                    if (machine.pending_item_ids.len == 0) continue;
                    machine_indices[0] = idx;
                    index_count = 1;
                    found = true;
                    break;
                }
                if (!found) break :blk Outcome{ .code = .ErrPlayerBagNotDoll, .entity_id = req.EntityId };
            }
            var delivery_index: ?usize = null;
            for (next.deliveries, 0..) |delivery, idx| {
                if (delivery.showcase_entity_id == showcase) {
                    delivery_index = idx;
                    break;
                }
            }
            for (machine_indices[0..index_count]) |idx| {
                const pending = next.machines[idx].pending_item_ids;
                for (pending) |row_id| {
                    const row = ctx.assets.tables.doll_grab_items_csv.getDataById(row_id) orelse
                        break :blk Outcome{ .code = .ErrDollGrabNoCsvConfig, .entity_id = req.EntityId };
                    if (row.BindingItemId <= 0)
                        break :blk Outcome{ .code = .ErrPlayerBagNotDoll, .entity_id = req.EntityId };
                    if (std.mem.indexOfScalar(i32, delivered.items, row.BindingItemId) != null)
                        break :blk Outcome{ .code = .ErrDollIsDelivered, .entity_id = req.EntityId };
                    if (delivery_index) |d_idx| {
                        if (std.mem.indexOfScalar(i32, next.deliveries[d_idx].doll_ids, row.BindingItemId) != null)
                            break :blk Outcome{ .code = .ErrDollIsDelivered, .entity_id = req.EntityId };
                    }
                    try delivered.append(ctx.alloc.arena, row.BindingItemId);
                }
            }
            if (delivered.items.len == 0)
                break :blk Outcome{ .code = .ErrPlayerBagNotDoll, .entity_id = req.EntityId };
            if (delivery_index) |d_idx| {
                var delivery = next.deliveries[d_idx];
                const merged = try ctx.alloc.arena.alloc(i32, delivery.doll_ids.len + delivered.items.len);
                @memcpy(merged[0..delivery.doll_ids.len], delivery.doll_ids);
                @memcpy(merged[delivery.doll_ids.len..], delivered.items);
                delivery.doll_ids = merged;
                next.deliveries[d_idx] = delivery;
            } else {
                const deliveries = try ctx.alloc.arena.alloc(DollGrabState.DeliveryState, next.deliveries.len + 1);
                @memcpy(deliveries[0..next.deliveries.len], next.deliveries);
                deliveries[next.deliveries.len] = .{
                    .showcase_entity_id = showcase,
                    .doll_ids = try ctx.alloc.arena.dupe(i32, delivered.items),
                };
                next.deliveries = deliveries;
            }
            // Delivered item rows leave the machine's pending list.
            for (machine_indices[0..index_count]) |idx| {
                var machine = next.machines[idx];
                var kept: std.ArrayList(i32) = .empty;
                for (machine.pending_item_ids) |row_id| {
                    const row = ctx.assets.tables.doll_grab_items_csv.getDataById(row_id) orelse continue;
                    if (row.BindingItemId > 0 and std.mem.indexOfScalar(i32, delivered.items, row.BindingItemId) != null) continue;
                    try kept.append(ctx.alloc.arena, row_id);
                }
                machine.pending_item_ids = try ctx.alloc.arena.dupe(i32, kept.items);
                try putMachine(ctx.alloc.arena, &next, machine);
            }
            try commit(ctx, next, grants.items);
            state.* = next;
            var outcome = outcomeFor(state, req.EntityId);
            outcome.item_ids = try ctx.alloc.arena.dupe(i32, delivered.items);
            break :blk outcome;
        },
    };
}

pub fn buildSmallMapInfo(
    alloc: mem.Alloc,
    fs: *FileSystem,
    player_id: i32,
) !pb.DollSmallMapInfoResponse {
    const a = alloc.arena;
    var scratch_state = std.heap.ArenaAllocator.init(alloc.gpa);
    defer scratch_state.deinit();
    const state = loadState(scratch_state.allocator(), fs, player_id) catch |err| blk: {
        log.warn("failed to load doll grab state for player {d}: {t}", .{ player_id, err });
        break :blk DollGrabState{};
    };
    var response: pb.DollSmallMapInfoResponse = .{ .ErrorCode = .Success };
    if (state.machines.len > 0) {
        var score_infos: std.ArrayList(pb.UnlimitedScoreInfo) = .empty;
        for (state.machines) |machine| {
            try score_infos.append(a, .{
                .entityId = machine.entity_id,
                .HighestScore = machine.high_score,
                .AccumulatedScore = machine.accumulated_score,
            });
        }
        try response.SceneUnlimitedScoreInfos.append(a, .{
            .instId = 0,
            .UnlimitedScoreInfos = score_infos,
        });
    }
    if (state.deliveries.len > 0) {
        var delivery_infos: std.ArrayList(pb.DollDeliveryInfo) = .empty;
        for (state.deliveries) |delivery| {
            var dolls: std.ArrayList(i32) = .empty;
            try dolls.appendSlice(a, delivery.doll_ids);
            try delivery_infos.append(a, .{
                .ShowcaseEntityId = delivery.showcase_entity_id,
                .DeliveredDolls = dolls,
            });
        }
        try response.SceneDollDeliveryInfos.append(a, .{
            .instId = 0,
            .DollDeliveryInfos = delivery_infos,
        });
    }
    return response;
}
