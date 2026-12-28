const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const PlayerSceneComponent = @import("../../logic/component/player/PlayerSceneComponent.zig");
const teleport_unlock = @import("../../logic/helpers/teleport_unlock.zig");
const TeleportState = @import("../../fs/TeleportState.zig");
const LevelEntityConfig = @import("../../data/tables/LevelEntityConfig.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const Scene = @import("../../logic/Scene.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const Assets = @import("../../data/Assets.zig");

const log = std.log.scoped(.teleport);

pub fn onTeleportDataRequest(
    txn: *Transaction(pb.TeleportDataRequest),
    fs: *FileSystem,
    alloc: mem.Alloc,
    scene_comp: *PlayerSceneComponent,
) !void {
    var state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch |err| blk: {
        log.warn("failed to load teleport state for player {d}: {t}", .{ scene_comp.player_id, err });
        break :blk TeleportState{};
    };
    defer state.deinit(alloc.gpa);

    var ids: std.ArrayList(i32) = .empty;
    try ids.appendSlice(alloc.arena, state.unlocked);
    txn.respond(.{ .ErrorCode = .Success, .Ids = ids });
}

pub fn onTeleportTransferRequest(
    txn: *Transaction(pb.TeleportTransferRequest),
    fs: *FileSystem,
    scene: *Scene,
    assets: *const Assets,
    events: *EventQueue,
    alloc: mem.Alloc,
    scene_comp: *PlayerSceneComponent,
    io: std.Io,
) !void {
    const teleporter = assets.tables.teleporter.getDataById(txn.message.Id) orelse {
        txn.respond(.{ .ErrorCode = .ErrTeleportIdNotExist });
        return;
    };

    var state = teleport_unlock.loadState(alloc.gpa, alloc.arena, fs, scene_comp.player_id) catch |err| blk: {
        log.warn("failed to load teleport state for player {d}: {t}", .{ scene_comp.player_id, err });
        break :blk TeleportState{};
    };
    defer state.deinit(alloc.gpa);
    if (!state.has(txn.message.Id)) {
        txn.respond(.{ .ErrorCode = .ErrTeleportIdNotActivate });
        return;
    }

    const entity_cfg: *const LevelEntityConfig = for (assets.tables.level_entity_config.items) |*cfg| {
        if (cfg.EntityId == teleporter.TeleportEntityConfigId and cfg.MapId == teleporter.MapId)
            break cfg;
    } else {
        txn.respond(.{ .ErrorCode = .ErrTeleportCreatureIdNotExist });
        return;
    };

    if (entity_cfg.Transform.len < 3) {
        txn.respond(.{ .ErrorCode = .ErrTeleportEntityNotExist });
        return;
    }
    const raw = entity_cfg.Transform[0];
    const scale = entity_cfg.Transform[2];
    const sx = if (scale.X != 0) scale.X else 100.0;
    const sy = if (scale.Y != 0) scale.Y else 100.0;
    const sz = if (scale.Z != 0) scale.Z else 100.0;

    const x = raw.X / sx;
    const y = raw.Y / sy;
    const z = raw.Z / sz;

    if (scene_comp.last_scene_info.instance_id == teleporter.MapId) {
        try txn.conn.push(alloc.gpa, io, pb.TeleportNotify{
            .MapId = teleporter.MapId,
            .Pos = .{ .X = x, .Y = y, .Z = z },
        });
    } else {
        try txn.conn.push(alloc.gpa, io, pb.LeaveSceneNotify{
            .PlayerId = scene_comp.player_id,
            .SceneId = "",
            .TransitionOption = .{},
        });
        scene_comp.last_scene_info.instance_id = teleporter.MapId;
        try scene.saveLastScene(scene_comp, fs, alloc.gpa);
        try events.enqueue(.initial_scene_join, .{ .location = .{ x, y, z } });
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .MapId = teleporter.MapId,
        .PosX = x,
        .PosY = y,
        .PosZ = z,
    });
}
