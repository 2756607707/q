const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const dispatch = @import("combat.zig");
const Scene = @import("../../logic/Scene.zig");
const Connection = @import("../../network/Connection.zig");
const Entity = @import("../../logic/Scene.zig").Entity;
const Assets = @import("../../data/Assets.zig");
const FileSystem = @import("common").FileSystem;
const Transaction = @import("../handlers.zig").Transaction;
const EventQueue = @import("../../logic/EventQueue.zig");
const damage_helper = @import("../../logic/helpers/damage.zig");
const death_revive = @import("../../logic/helpers/death_revive.zig");
const quest_spawn = @import("../../logic/helpers/quest_spawn.zig");
const PlayerDungeonComponent = @import("../../logic/component/player/PlayerDungeonComponent.zig");
const route_log = std.log.scoped(.route_trace);

// TODO: make energy regen be based on the damage context as current approach suffers an issue with multi-target.
pub fn DamageExecuteRequest(
    txn: *dispatch.CombatRequestTxn(.DamageExecuteRequest),
    assets: *const Assets,
    scene: *Scene,
    fs: *FileSystem,
    query: Scene.Query(&.{
        Entity,
        *Entity.FightBuffComponent,
        *Entity.AttributeComponent,
    }),
    events: *EventQueue,
    io: std.Io,
    alloc: mem.Alloc,
    conn: *Connection,
    dungeon_comp: *PlayerDungeonComponent,
) !void {
    const request: pb.DamageExecuteRequest = txn.payload;
    const damage = assets.tables.damage.getDataById(request.DamageId) orelse {
        txn.respond(.{ .ErrorCode = .ErrConfDamageNotFound });
        return;
    };

    var combat_receive_pack: std.ArrayList(pb.CombatReceiveData) = .empty;

    // A lethal hit must be able to queue its quest event before mutating life.
    try events.deque.ensureUnusedCapacity(events.arena, 1);
    const execute_data = damage_helper.damageEntity(
        &combat_receive_pack,
        request,
        &damage,
        assets,
        scene,
        fs,
        io,
        query,
        alloc,
    ) catch |err| switch (err) {
        error.InvalidDamageEntity => {
            txn.respond(.{ .ErrorCode = .ErrEntityNotFound });
            return;
        },
        else => return err,
    };

    const target_config: i64 = if (scene.net_id_map.get(request.TargetEntityId)) |index|
        scene.entities.items(.config)[index].config_id
    else
        0;
    route_log.info("damage scene={d} attacker={d} target={d} target_config={d} damage_id={d} damage={d} change_life={d} killed={}", .{
        scene.instance_id,
        execute_data.AttackerEntityId,
        execute_data.TargetEntityId,
        target_config,
        request.DamageId,
        execute_data.Damage,
        execute_data.ChangeLife,
        execute_data.KilledTarget,
    });

    if (execute_data.KilledTarget) {
        const net_id = execute_data.TargetEntityId;
        if (scene.net_id_map.get(net_id)) |index| {
            const config_id = scene.entities.items(.config)[index].config_id;
            if (try scene.markEntityDead(alloc.gpa, net_id)) {
                try events.enqueue(.quest_entity_dead, .{ .config_id = config_id, .net_id = net_id });
                try combat_receive_pack.append(alloc.arena, .{ .Message = .{ .CombatNotifyData = .{
                    .CombatCommon = .{ .EntityId = net_id },
                    .Message = .{ .EntityLivingStatusNotify = .{
                        .Id = net_id,
                        .LivingStatus = .Dead,
                    } },
                } } });
                scene.setBattleEntityActive(alloc.gpa, net_id, false) catch {};
                // The client only opens its death screen from PlayerDeadNotify
                // (see death_revive.zig); without it the revive request that
                // follows never arrives. Death detection here is the single
                // place that sees the lethal hit and the current role.
                if (death_revive.notifyFor(assets, scene, net_id)) |notify| {
                    // The overworld revive point is the nearest Resurrection
                    // anchor to where the player fell, so the death position
                    // is latched here before the revive request arrives.
                    if (notify.IsAutoRevive) {
                        if (scene.entities.items(.position)[index]) |position| {
                            dungeon_comp.revive_anchor_map = quest_spawn.resolveMapId(assets, scene.instance_id);
                            dungeon_comp.revive_anchor = position.location;
                            dungeon_comp.revive_anchor_rot = position.rotation;
                        }
                    }
                    conn.push(alloc.gpa, io, notify) catch |err| {
                        route_log.warn("player dead notify failed for {d}: {t}", .{ net_id, err });
                    };
                }
            }
        }
    }

    try txn.receive_data_pack.appendSlice(alloc.arena, combat_receive_pack.items);

    txn.respond(.{
        .ErrorCode = .Success,
        .AttackerEntityId = execute_data.AttackerEntityId,
        .TargetEntityId = execute_data.TargetEntityId,
        .Damage = execute_data.Damage,
        .PartIndex = execute_data.PartIndex,
        .IsCrit = execute_data.IsCrit,
        .KilledTarget = execute_data.KilledTarget,
        .ChangeLife = execute_data.ChangeLife,
        .ElementType = execute_data.ElementType,
    });
}

pub fn HitEndPush(_: pb.HitEndPush) !void {}
