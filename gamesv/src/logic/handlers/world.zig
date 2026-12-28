const std = @import("std");
const common = @import("common");
const mem = @import("../../mem.zig");
const EventQueue = @import("../EventQueue.zig");
const Scene = @import("../Scene.zig");
const Connection = @import("../../network/Connection.zig");
const Assets = @import("../../data/Assets.zig");
const world_spawn = @import("../helpers/world_spawn.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");

const FileSystem = common.FileSystem;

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
    echo_comp: ?*PlayerEchoComponent,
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
        .echo_comp = echo_comp,
    };
}

pub fn onAfterSceneJoin(
    _: EventQueue.Dequeue(.after_scene_join),
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, conn, fs, assets, alloc, io, null);
    world_spawn.onSceneJoin(ctx) catch |err| {
        std.log.scoped(.world).err("failed to spawn world entities after scene join: {t}", .{err});
    };
}

pub fn onQuestTick(
    event: EventQueue.Dequeue(.quest_tick),
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    if (event.data.now_ms < world_comp.next_tick_ms) return;
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, conn, fs, assets, alloc, io, null);
    world_spawn.tick(ctx) catch |err| {
        std.log.scoped(.world).err("failed to tick world spawner: {t}", .{err});
    };
}

pub fn onQuestEntityDead(
    event: EventQueue.Dequeue(.quest_entity_dead),
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    echo_comp: *PlayerEchoComponent,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const ctx = buildCtx(scene, world_comp, basic_comp, inventory_comp, conn, fs, assets, alloc, io, echo_comp);
    world_spawn.onEntityDead(ctx, event.data.net_id);
}
