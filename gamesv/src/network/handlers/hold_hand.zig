const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const mem = @import("../../mem.zig");
const Scene = @import("../../logic/Scene.zig");
const PlayerQuestComponent = @import("../../logic/component/player/PlayerQuestComponent.zig");
const PlayerEntityTemplates = @import("../../logic/templates/PlayerEntityTemplates.zig");

const log = std.log.scoped(.hold_hand);

/// 4.0's holding-hands contract: the client owns the binding (component 339)
/// but only builds it after this request answers Success; a GM/script release
/// arrives from the server as StopHoldHandNotify. The server keeps the
/// relation the client asked for so CheckIsCharacterHoldingHands can decide
/// from that, instead of leaving the condition stalled on a client-only truth.
pub fn onHoldHandRequest(
    txn: *Transaction(pb.HoldHandRequest),
    scene: *Scene,
    qc: *PlayerQuestComponent,
    alloc: mem.Alloc,
) !void {
    const msg = txn.message;
    const scene_id = scene.instance_id;

    if (!msg.IsHold) {
        qc.removeHoldHand(alloc.gpa, scene_id, msg.EntityId);
        qc.removeHoldHand(alloc.gpa, scene_id, msg.TargetEntityId);
        txn.respond(.{ .ErrorCode = .Success });
        return;
    }

    if (msg.EntityId == 0 or msg.TargetEntityId == 0 or msg.EntityId == msg.TargetEntityId) {
        txn.respond(.{ .ErrorCode = .RequestParamError });
        return;
    }

    if (resolveEntity(scene, qc.player_id, msg.EntityId) == null) {
        log.warn("hold hand: leader {d} is not in scene {d}", .{ msg.EntityId, scene_id });
        txn.respond(.{ .ErrorCode = .ComponentNotExist });
        return;
    }
    if (resolveEntity(scene, qc.player_id, msg.TargetEntityId) == null) {
        log.warn("hold hand: follower {d} is not in scene {d}", .{ msg.TargetEntityId, scene_id });
        txn.respond(.{ .ErrorCode = .ComponentNotExist });
        return;
    }

    try qc.setHoldHand(alloc.gpa, scene_id, msg.EntityId, msg.TargetEntityId, msg.HandType, msg.ActionType);
    txn.respond(.{ .ErrorCode = .Success });
}

/// EntityId is either a live net id or a config id the scene has already
/// spawned; a player id of 0 means "the caller's own scene entity".
fn resolveEntity(scene: *Scene, player_own_id: i32, entity_id: i64) ?void {
    if (entity_id == 0) {
        _ = PlayerEntityTemplates.findPlayerSceneEntity(scene, player_own_id) orelse return null;
        return {};
    }
    const slice = scene.entities.slice();
    const configs = slice.items(.config);
    const ids = slice.items(.entity_id);
    const wanted = std.math.cast(i32, entity_id);
    for (configs, 0..) |cfg, i| {
        if (ids[i].net_id == entity_id) return {};
        if (wanted) |value| {
            if (cfg.config_id == value) return {};
        }
    }
    return null;
}
