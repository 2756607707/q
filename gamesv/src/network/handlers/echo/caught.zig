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
const Scene = @import("../../../logic/Scene.zig");
const world_spawn = @import("../../../logic/helpers/world_spawn.zig");
const PlayerWorldComponent = @import("../../../logic/component/player/PlayerWorldComponent.zig");
const PlayerQuestComponent = @import("../../../logic/component/player/PlayerQuestComponent.zig");
const Connection = @import("../../Connection.zig");
const CombatRequestTxn = @import("../combat.zig").CombatRequestTxn;

const log = std.log.scoped(.echo_loop);

fn recordTutorialCapture(qc: *PlayerQuestComponent, fs: *FileSystem, alloc: mem.Alloc, drop: EchoDropRegistry.Drop) !void {
    if (drop.entity_config_id != 139800002 or drop.monster_id != 390077021) return;
    try qc.info.addActionMark(alloc.gpa, 139000026, 176, 8, 390077021);
    try @import("../../../logic/quest_runner.zig").saveQuestInfo(fs, alloc, qc);
}

fn performCapture(
    info_opt: ?pb.CaughtInfo,
    conn: *Connection,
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
) pb.ErrorCode {
    const info = info_opt orelse return .ErrCaptureFail;
    // Absorb only completes when the client says the capture ended; the
    // intermediate fight-state reports are informational.
    if (!info.IsEnd) return .Success;

    const creature_data_id = info.CaughtInfoId;
    const drop = EchoDropRegistry.find(alloc.gpa, fs, echo_comp.player_id, creature_data_id, 0) catch |err| {
        log.err("failed to read echo drop registry for player {d}: {t}", .{ echo_comp.player_id, err });
        return .ErrCaptureFail;
    } orelse {
        log.warn("capture request for unknown creature data id {d} (player {d})", .{ creature_data_id, echo_comp.player_id });
        return .ErrCaptureFail;
    };
    if (drop.captured or (drop.entity_config_id == 139800002 and
        (world_comp.findCaptureByNet(creature_data_id) == null or quest_comp.info.hasActionMark(139000026, 176, 8, 390077021))))
    {
        return .ErrCaptureFail;
    }
    if (drop.monster_id == 0) {
        return .ErrCalabashMonsterNotFound;
    }

    const quality_override: ?i32 = if (drop.quality > 0) drop.quality else null;
    _ = echo_capture.captureMonster(
        alloc,
        fs,
        conn,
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
            return .ErrCalabashMonsterNotFound;
        } else {
            log.err("capture failed for creature {d} monster {d}: {t}", .{ creature_data_id, drop.monster_id, err });
            return .ErrCaptureFail;
        }
    };

    EchoDropRegistry.markCaptured(alloc.gpa, fs, echo_comp.player_id, creature_data_id) catch |err| {
        log.err("failed to mark echo drop {d} captured for player {d}: {t}", .{
            creature_data_id,
            echo_comp.player_id,
            err,
        });
    };
    recordTutorialCapture(quest_comp, fs, alloc, drop) catch |err| {
        log.err("failed to record tutorial capture for {d}: {t}", .{ creature_data_id, err });
    };
    // The region-activity phantom unlock (3.8 unlockPhantomsForCaptureId) is a
    // P1 activity surface living in region_activity.zig, which this tree does
    // not carry. The absorb above already grants the echo, so the capture loop
    // is complete without it.
    const world_ctx: world_spawn.Ctx = .{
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
    world_spawn.scheduleCaptureRemoval(world_ctx, creature_data_id, 3_000);
    return .Success;
}

// 4.0 has no CaptureEntityRequest; the client reports the kill-and-absorb in
// CaughtRequest{Info{Attacker, CaughtInfoId, IsEnd}} where CaughtInfoId is the
// capture entity's net id. The server-side drop registry (EchoDropRegistry)
// already recorded monster/template/quality when the capture entity spawned,
// so this is the same absorb path 3.8 ran.
pub fn onCaughtRequest(
    txn: *Transaction(pb.CaughtRequest),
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
    const code = performCapture(
        txn.message.Info,
        txn.conn,
        alloc,
        fs,
        assets,
        quest_comp,
        echo_comp,
        basic_comp,
        inventory_comp,
        scene,
        world_comp,
        io,
    );
    txn.respond(.{ .ErrorCode = code });
}

/// Inner combat-channel variant: the same CaughtRequest payload can arrive
/// wrapped in CombatRequestData.Message and awaits the same response.
pub fn CaughtRequest(
    txn: *CombatRequestTxn(.CaughtRequest),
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
    conn: *Connection,
) !void {
    const code = performCapture(
        txn.payload.Info,
        conn,
        alloc,
        fs,
        assets,
        quest_comp,
        echo_comp,
        basic_comp,
        inventory_comp,
        scene,
        world_comp,
        io,
    );
    txn.respond(.{ .ErrorCode = code });
}

/// Some clients report the capture completion over the combat push channel;
/// there is no response slot, so the capture outcome is only logged.
pub fn CaughtPush(
    push: pb.CaughtPush,
    conn: *Connection,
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
    const code = performCapture(
        push.Info,
        conn,
        alloc,
        fs,
        assets,
        quest_comp,
        echo_comp,
        basic_comp,
        inventory_comp,
        scene,
        world_comp,
        io,
    );
    if (code != .Success) {
        log.warn("capture push failed with {s}", .{@tagName(code)});
    }
}
