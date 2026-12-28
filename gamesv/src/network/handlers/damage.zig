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
) !void {
    const request: pb.DamageExecuteRequest = txn.payload;
    const damage = assets.tables.damage.getDataById(request.DamageId) orelse {
        txn.respond(.{ .ErrorCode = .ErrConfDamageNotFound });
        return;
    };

    var combat_receive_pack: std.ArrayList(pb.CombatReceiveData) = .empty;

    const execute_data = try damage_helper.damageEntity(
        &combat_receive_pack,
        request,
        &damage,
        assets,
        scene,
        fs,
        io,
        query,
        alloc,
    );

    if (execute_data.KilledTarget) {
        const net_id = execute_data.TargetEntityId;
        if (scene.net_id_map.get(net_id)) |index| {
            const config_id = scene.entities.items(.config)[index].config_id;
            try combat_receive_pack.append(alloc.arena, .{ .Message = .{ .CombatNotifyData = .{
                .CombatCommon = .{ .EntityId = net_id },
                .Message = .{ .EntityLivingStatusNotify = .{
                    .Id = net_id,
                    .LivingStatus = .Dead,
                } },
            } } });
            scene.setBattleEntityActive(alloc.gpa, net_id, false) catch {};
            events.enqueue(.quest_entity_dead, .{
                .config_id = config_id,
                .net_id = net_id,
            }) catch {};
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
