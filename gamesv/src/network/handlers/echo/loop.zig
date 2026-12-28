const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../../handlers.zig").Transaction;
const mem = @import("../../../mem.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../../data/Assets.zig");
const PlayerEchoComponent = @import("../../../logic/component/player/PlayerEchoComponent.zig");
const PlayerBasicComponent = @import("../../../logic/component/player/PlayerBasicComponent.zig");
const PlayerInventoryComponent = @import("../../../logic/component/player/PlayerInventoryComponent.zig");
const EchoDropRegistry = @import("../../../fs/EchoDropRegistry.zig");
const echo_capture = @import("../../../logic/helpers/echo_capture.zig");
const region_activity = @import("../../../logic/helpers/region_activity.zig");
const Scene = @import("../../../logic/Scene.zig");
const world_spawn = @import("../../../logic/helpers/world_spawn.zig");
const PlayerWorldComponent = @import("../../../logic/component/player/PlayerWorldComponent.zig");

const log = std.log.scoped(.echo_loop);
const PlayerQuestComponent = @import("../../../logic/component/player/PlayerQuestComponent.zig");

fn recordTutorialCapture(qc: *PlayerQuestComponent, fs: *FileSystem, alloc: mem.Alloc, drop: EchoDropRegistry.Drop) !void {
    if (drop.entity_config_id != 139800002 or drop.monster_id != 390077021) return;
    try qc.info.addActionMark(alloc.gpa, 139000026, 176, 8, 390077021);
    try @import("../../../logic/quest_runner.zig").saveQuestInfo(fs, alloc, qc);
}

pub fn onCaptureEntityRequest(
    txn: *Transaction(pb.CaptureEntityRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    quest_comp: *PlayerQuestComponent,
    echo_comp: *PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    io: std.Io,
) !void {
    const creature_data_id = txn.message.CreatureDataId;
    const drop = EchoDropRegistry.find(alloc.gpa, fs, echo_comp.player_id, creature_data_id, 0) catch |err| {
        log.err("failed to read echo drop registry for player {d}: {t}", .{ echo_comp.player_id, err });
        txn.respond(.{ .ErrorCode = .ErrCaptureFail, .CreatureDataId = creature_data_id });
        return;
    } orelse {
        log.warn("capture request for unknown creature data id {d} (player {d})", .{ creature_data_id, echo_comp.player_id });
        txn.respond(.{ .ErrorCode = .ErrCaptureFail, .CreatureDataId = creature_data_id });
        return;
    };
    if (drop.captured or (drop.entity_config_id == 139800002 and
        (world_comp.findCaptureByNet(creature_data_id) == null or quest_comp.info.hasActionMark(139000026, 176, 8, 390077021)))) {
        txn.respond(.{ .ErrorCode = .ErrCaptureFail, .CreatureDataId = creature_data_id });
        return;
    }
    if (drop.monster_id == 0) {
        txn.respond(.{ .ErrorCode = .ErrCalabashMonsterNotFound, .CreatureDataId = creature_data_id });
        return;
    }

    const quality_override: ?i32 = if (drop.quality > 0) drop.quality else null;
    _ = echo_capture.captureMonster(
        alloc,
        fs,
        txn.conn,
        io,
        assets,
        echo_comp,
        basic_comp,
        inventory_comp,
        drop.monster_id,
        quality_override,
        false,
    ) catch |err| {
        if (err == error.NoPhantomItemForMonster) {
            txn.respond(.{ .ErrorCode = .ErrCalabashMonsterNotFound, .CreatureDataId = creature_data_id });
        } else {
            log.err("capture failed for creature {d} monster {d}: {t}", .{ creature_data_id, drop.monster_id, err });
            txn.respond(.{ .ErrorCode = .ErrCaptureFail, .CreatureDataId = creature_data_id });
        }
        return;
    };

    EchoDropRegistry.markCaptured(alloc.gpa, fs, echo_comp.player_id, creature_data_id) catch |err| {
        log.err("failed to mark echo drop {d} captured for player {d}: {t}", .{
            creature_data_id,
            echo_comp.player_id,
            err,
        });
    };
    try recordTutorialCapture(quest_comp, fs, alloc, drop);
    _ = region_activity.unlockPhantomsForCaptureId(
        alloc.gpa,
        alloc.arena,
        fs,
        assets,
        io,
        echo_comp.player_id,
        drop.monster_id,
        basic_comp,
        inventory_comp,
        txn.conn,
    );
    const world_ctx: world_spawn.Ctx = .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = txn.conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };
    world_spawn.scheduleCaptureRemoval(world_ctx, creature_data_id, 3_000);
    txn.respond(.{ .ErrorCode = .Success, .CreatureDataId = creature_data_id });
}

pub fn onBatchCaptureEntityRequest(
    txn: *Transaction(pb.BatchCaptureEntityRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    quest_comp: *PlayerQuestComponent,
    echo_comp: *PlayerEchoComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    io: std.Io,
) !void {
    const instance_id = txn.message.InstanceId;
    var captured_ids: std.ArrayList(i64) = .empty;
    const world_ctx: world_spawn.Ctx = .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = txn.conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };

    for (txn.message.CreatureDataIds.items) |creature_data_id| {
        const drop = EchoDropRegistry.find(
            alloc.gpa,
            fs,
            echo_comp.player_id,
            creature_data_id,
            instance_id,
        ) catch null orelse continue;
        if (drop.captured or drop.monster_id == 0) continue;
        if (drop.entity_config_id == 139800002 and (world_comp.findCaptureByNet(creature_data_id) == null or
            quest_comp.info.hasActionMark(139000026, 176, 8, 390077021))) continue;

        const quality_override: ?i32 = if (drop.quality > 0) drop.quality else null;
        _ = echo_capture.captureMonster(
            alloc,
            fs,
            txn.conn,
            io,
            assets,
            echo_comp,
            basic_comp,
            inventory_comp,
            drop.monster_id,
            quality_override,
            false,
        ) catch |err| {
            log.warn("batch capture failed for creature {d} monster {d}: {t}", .{
                creature_data_id,
                drop.monster_id,
                err,
            });
            continue;
        };

        EchoDropRegistry.markCaptured(alloc.gpa, fs, echo_comp.player_id, creature_data_id) catch |err| {
            log.err("failed to mark echo drop {d} captured for player {d}: {t}", .{
                creature_data_id,
                echo_comp.player_id,
                err,
            });
        };
        try recordTutorialCapture(quest_comp, fs, alloc, drop);
        _ = region_activity.unlockPhantomsForCaptureId(
            alloc.gpa,
            alloc.arena,
            fs,
            assets,
            io,
            echo_comp.player_id,
            drop.monster_id,
            basic_comp,
            inventory_comp,
            txn.conn,
        );
        world_spawn.scheduleCaptureRemoval(world_ctx, creature_data_id, 3_000);
        try captured_ids.append(alloc.arena, creature_data_id);
    }

    txn.respond(.{
        .ErrorCode = if (captured_ids.items.len == 0) .ErrCaptureFail else .Success,
        .CreatureDataIds = captured_ids,
    });
}

pub fn onBatchCollectRequest(
    txn: *Transaction(pb.BatchCollectRequest),
    alloc: mem.Alloc,
    io: std.Io,
    fs: *FileSystem,
    assets: *const Assets,
    scene: *Scene,
    world_comp: *PlayerWorldComponent,
    basic_comp: *PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
) !void {
    const ctx: world_spawn.Ctx = .{
        .scene = scene,
        .world_comp = world_comp,
        .basic_comp = basic_comp,
        .inventory_comp = inventory_comp,
        .conn = txn.conn,
        .fs = fs,
        .assets = assets,
        .alloc = alloc,
        .io = io,
    };
    var ids: std.ArrayList(i64) = .empty;
    for (txn.message.EntityIds.items) |entity_id| {
        if (entity_id == 0) continue;
        switch (world_spawn.collectEntity(ctx, entity_id)) {
            .not_managed, .consumed => try ids.append(alloc.arena, entity_id),
            .rejected => {},
        }
    }
    txn.respond(.{
        .ErrorCode = .Success,
        .EntityIds = ids,
    });
}
