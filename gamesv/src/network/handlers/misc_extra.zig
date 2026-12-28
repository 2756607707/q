const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const common = @import("common");
const mem = @import("../../mem.zig");
const Assets = @import("../../data/Assets.zig");
const Scene = @import("../../logic/Scene.zig");
const Connection = @import("../../network/Connection.zig");
const world_spawn = @import("../../logic/helpers/world_spawn.zig");
const PlayerWorldComponent = @import("../../logic/component/player/PlayerWorldComponent.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../logic/component/player/PlayerInventoryComponent.zig");

const FileSystem = common.FileSystem;
const log = std.log.scoped(.world_handler);

pub fn onTeamRecommendRequest(
    txn: *Transaction(pb.TeamRecommendRequest),
) !void {
    txn.respond(.{ .TeamRecommendList = .empty });
}

pub fn onRoleTagChangeRequest(
    txn: *Transaction(pb.RoleTagChangeRequest),
) !void {
    _ = txn.message;
    txn.respond(.{ .ErrorCode = .Success });
}

fn buildCtx(
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) world_spawn.Ctx {
    return .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };
}

pub fn onGetRewardTreasureBoxRequest(
    txn: *Transaction(pb.GetRewardTreasureBoxRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(
        scene,
        world_comp,
        basic_comp,
        inventory_comp,
        txn.conn,
        fs,
        assets,
        alloc,
        io,
    );
    const entity_id = txn.message.EntityId;
    if (!world_spawn.onTreasureBox(ctx, entity_id)) {
        _ = world_spawn.grantEntityRewardFallback(ctx, entity_id) catch |err| {
            log.err("failed to grant fallback entity reward for {d}: {t}", .{ entity_id, err });
        };
    }
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDropRequest(
    txn: *Transaction(pb.AnimalDropRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(
        scene,
        world_comp,
        basic_comp,
        inventory_comp,
        txn.conn,
        fs,
        assets,
        alloc,
        io,
    );
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDieRequest(
    txn: *Transaction(pb.AnimalDieRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(
        scene,
        world_comp,
        basic_comp,
        inventory_comp,
        txn.conn,
        fs,
        assets,
        alloc,
        io,
    );
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onAnimalDestroyRequest(
    txn: *Transaction(pb.AnimalDestroyRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    maybe_scene: *?Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const scene: *Scene = if (maybe_scene.*) |*s| s else {
        txn.respond(.{ .ErrorCode = .Success });
        return;
    };
    const ctx = buildCtx(
        scene,
        world_comp,
        basic_comp,
        inventory_comp,
        txn.conn,
        fs,
        assets,
        alloc,
        io,
    );
    _ = world_spawn.onAnimalDrop(ctx, txn.message.EntityId);
    txn.respond(.{ .ErrorCode = .Success });
}
