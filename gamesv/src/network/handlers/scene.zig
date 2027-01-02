const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const Scene = @import("../../logic/Scene.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const mem = @import("../../mem.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PositionComponent = @import("../../logic/component/entity/PositionComponent.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");
const entity_proto = @import("../../logic/helpers/entity_proto.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");

pub fn onSceneTraceRequest(txn: *Transaction(pb.JoinSceneNotifyConfirmRequest)) !void {
    const log = std.log.scoped(.scene_trace);
    log.debug("trace id: {d}", .{txn.message.SceneTraceId});

    txn.respond(.{});
}

pub fn onUpdateSceneDateRequest(
    txn: *Transaction(pb.UpdateSceneDateRequest),
    scene: *?Scene,
    io: std.Io,
    assets: *const Assets,
) !void {
    const real_now = (std.Io.Clock.real).now(io);
    const now = real_now.toSeconds();
    const base_day = DailyResetScheduler.dayIndex(now);
    const add_days: i64 = std.math.clamp(@as(i64, txn.message.AddDays), -7, 7);
    const day_i64 = base_day + add_days;
    const curr_date: u32 = if (day_i64 <= 0)
        0
    else
        @intCast(@min(day_i64, @as(i64, std.math.maxInt(u32))));
    if (scene.*) |*active_scene| {
        const rate = if (assets.tables.time_of_day.getDataById(1)) |row| row.Rate else 0;
        const minutes = active_scene.instance.map_time.gameMinutes(real_now.toMilliseconds(), rate);
        active_scene.instance.map_time = .{
            .elapsed_days = @divTrunc(minutes, 1440) + add_days,
            .hour = @mod(txn.message.Hour, 24),
            .minute = @mod(txn.message.Minute, 60),
            .owner_clock_time_span = real_now.toMilliseconds(),
        };
    }
    txn.respond(.{ .ErrorCode = .Success, .CurrDate = curr_date });
}

pub fn onEntityActiveRequest(
    txn: *Transaction(pb.EntityActiveRequest),
    entities: Scene.Query(&.{Scene.Entity}),
    scene: *Scene,
    alloc: mem.Alloc,
    assets: *const Assets,
    buff_timers: *BuffTimerScheduler,
    io: std.Io,
) !void {
    const log = std.log.scoped(.entity_active);
    log.debug("request id: {d}", .{txn.message.EntityId});

    const entity = entities.byNetId(txn.message.EntityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrSceneEntityNotExist });
        return;
    };
    const scene_entity: Scene.Entity = entity[0];

    const now_ms = (std.Io.Clock.awake).now(io).toMilliseconds();
    const entity_pb = try entity_proto.build(
        alloc,
        assets,
        scene,
        buff_timers,
        scene_entity.net_id,
        now_ms,
    );

    txn.respond(.{
        .ErrorCode = .Success,
        .IsVisible = entity_pb.IsVisible,
        .Rot = entity_pb.Rot,
        .Pos = entity_pb.Pos,
        .ComponentPbs = entity_pb.ComponentPbs,
    });
}

pub fn onPlayerMotionRequest(
    txn: *Transaction(pb.PlayerMotionRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    basic_comp: *const PlayerBasicComponent,
) !void {
    if (txn.message.Motion) |motion| {
        if (motion == .LimitDodge or motion == .CounterAttack) {
            daily_progress.bump(.{
                .gpa = alloc.gpa,
                .arena = alloc.arena,
                .fs = fs,
                .player_id = basic_comp.player_id,
            }, .dodge_counter, 1);
        }
    }
    txn.respond(.{ .ErrorId = .Success });
}

pub fn onTraceEntityPosRequest(
    txn: *Transaction(pb.TraceEntityPosRequest),
    scene: *Scene,
    position_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent }),
) !void {
    // 4.0 renamed EntityPositionRequest to TraceEntityPosRequest; ConfigId keeps
    // wire number 5 and DungeonInstanceId (#6) became DungeonId.
    const wanted = txn.message.ConfigId;
    if (wanted != 0) {
        var it = position_entities.iterator;
        while (it.next()) |comps| {
            const config = comps[1];
            if (config.config_id == wanted) {
                const location = comps[2].location;
                txn.respond(.{
                    .ErrorCode = .Success,
                    .Pos = .{ .X = location[0], .Y = location[1], .Z = location[2] },
                });
                return;
            }
        }
    }

    const location: [3]f32 = if (scene.instance.players.len > 0)
        scene.instance.players[0].location
    else
        .{ 0, 0, 0 };
    txn.respond(.{
        .ErrorCode = .Success,
        .Pos = .{
            .X = location[0],
            .Y = location[1],
            .Z = location[2],
        },
    });
}

pub fn onSceneLoadingFinishRequest(
    txn: *Transaction(pb.SceneLoadingFinishRequest),
    events: *EventQueue,
    fs: *FileSystem,
    conn: *@import("../Connection.zig"),
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    txn.respond(.{ .ErrorCode = .Success });
    if (std.Io.Dir.readFileAlloc(std.Io.Dir.cwd(), fs.io, "assets/scripts/misc_patches/flow_ender.js", alloc.gpa, std.Io.Limit.unlimited)) |js| {
        defer alloc.gpa.free(js);
        conn.push(alloc.gpa, io, pb.JSPatchNotify{ .Content = js }) catch |err| {
            std.log.scoped(.scene).warn("failed to push flow_ender.js patch: {t}", .{err});
        };
    } else |err| {
        std.log.scoped(.scene).warn("flow_ender.js unavailable ({t}); continuing quest resume", .{err});
    }
    // Scene entry sets PlayerQuestComponent.scene_loading and only the
    // quest_resume event runs onSceneLoaded to clear it and re-send any flow
    // held during loading; this request is its sole trigger.
    try events.enqueue(.quest_resume, .{});
}

// The occupant id the vehicle seat ledger stores for a connected player: the
// controlled role's net id (what CheckVehicleCondition reads), falling back to
// the player id only when the role is not spawned yet.
fn roleOccupantId(
    scene: *Scene,
    player_id: i32,
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) i64 {
    const formation_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse return player_id;
    if (formation_idx >= scene.formation_info.formations.len) return player_id;
    const cur_role = scene.formation_info.formations[formation_idx].cur_role;
    var it = controlled_roles.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.entity_type != .player or config.config_type != .character) continue;
        if (cur_role != 0 and config.config_id != cur_role) continue;
        const net = comps[0].net_id;
        if (net > 0 and scene.net_id_map.get(net) != null) return net;
    }
    return player_id;
}

fn currentRolePosition(
    scene: *Scene,
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) ?*Scene.Entity.PositionComponent {
    const formation_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse return null;
    if (formation_idx >= scene.formation_info.formations.len) return null;
    const cur_role = scene.formation_info.formations[formation_idx].cur_role;
    var it = controlled_roles.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.entity_type == .player and config.config_type == .character and config.config_id == cur_role) {
            return comps[2];
        }
    }
    return null;
}

pub fn onVehicleRequest(
    txn: *Transaction(pb.VehicleRequest),
    scene: *Scene,
    alloc: mem.Alloc,
    fs: *FileSystem,
    sender: PlayerID,
    vehicles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.PositionComponent, *Scene.Entity.VehicleComponent }),
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) !void {
    // 4.0 renamed VehicleManipulateRequest to VehicleRequest; Seat (#3) became
    // SeatId and IsEntering (#12) became IsGetOn, wire numbers unchanged.
    const vehicle, const vehicle_position, const vehicle_comp = vehicles.byNetId(txn.message.EntityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrVehicleEntityNotExist });
        return;
    };

    // This request names only the vehicle; the caller is whoever is connected,
    // which is enough for PlayerInVehicle. Leaving clears the caller's claim,
    // not the whole vehicle (other passengers keep their seats).
    const occupant = roleOccupantId(scene, sender.id, controlled_roles);
    vehicle_comp.setSeat(alloc.gpa, txn.message.SeatId, occupant, txn.message.IsGetOn) catch {};
    if (txn.message.IsGetOn) {
        if (currentRolePosition(scene, controlled_roles)) |role_position| {
            vehicle_position.location = role_position.location;
            vehicle_position.rotation = role_position.rotation;
        }
    }

    try scene.saveComponents(fs, alloc.gpa, vehicle, &.{ Scene.Entity.PositionComponent, Scene.Entity.VehicleComponent });
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn VehicleFinishRequest(txn: *Transaction(pb.VehicleFinishRequest)) !void {
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onEntityEnterVehicleRequest(
    txn: *Transaction(pb.EntityEnterVehicleRequest),
    alloc: mem.Alloc,
    fs: *FileSystem,
    scene: *Scene,
    sender: PlayerID,
    vehicles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.VehicleComponent }),
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) !void {
    const vehicle, const vehicle_comp = vehicles.byNetId(txn.message.VehicleCreatureId) orelse {
        txn.respond(.{ .ErrorCode = .ErrVehicleEntityNotExist });
        return;
    };

    // EntityId is the occupant the request names (a player or an NPC actor);
    // that is exactly what UsingVehicle's TargetVehicle check needs. Falling
    // back to the controlled role keeps leaving working when it is zero; the
    // seat ledger is read against role net ids, never the player id.
    const occupant: i64 = if (txn.message.EntityId != 0)
        txn.message.EntityId
    else
        roleOccupantId(scene, sender.id, controlled_roles);
    vehicle_comp.setSeat(alloc.gpa, txn.message.Seat, occupant, txn.message.IsEntering) catch {};
    try scene.saveComponents(fs, alloc.gpa, vehicle, &.{Scene.Entity.VehicleComponent});
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMovePackagePush(
    txn: *Transaction(pb.MovePackagePush),
    movable_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
    qc: *@import("../../logic/component/player/PlayerQuestComponent.zig"),
    dc: *@import("../../logic/component/player/PlayerDungeonComponent.zig"),
    events: *EventQueue,
) !void {
    const log = std.log.scoped(.client_movement);

    for (txn.message.MovingEntities.items) |data| {
        const entity, const position_comp = movable_entities.byNetId(data.EntityId) orelse {
            log.warn(
                "entity with id {d} is not movable (originator: {d}, sender: {d})",
                .{ data.EntityId, data.Originator, sender.id },
            );
            continue;
        };
        const controlled_by_player = controlled_entities.byNetId(data.EntityId) != null;

        const last_move_replay = if (data.MoveInfos.items.len > 0) data.MoveInfos.items[data.MoveInfos.items.len - 1] else {
            log.warn(
                "received empty movement data for entity with id {d} (originator: {d}, sender: {d})",
                .{ data.EntityId, data.Originator, sender.id },
            );
            continue;
        };

        if (last_move_replay.Location) |location| {
            if (controlled_by_player) {
                for (scene.instance.players) |*player| {
                    if (player.id == sender.id) {
                        if (scene.instance_id == 1526 or scene.instance_id == 1541) {
                            @import("../../logic/quest_runner.zig").onDungeonWalk(scene, qc, dc, data.EntityId, last_move_replay, player.location);
                        }
                        player.location = .{ location.X, location.Y, location.Z };
                    }
                }
            }
            position_comp.location = .{ location.X, location.Y, location.Z };

            if (last_move_replay.Rotation) |rotation| {
                if (controlled_by_player) {
                    for (scene.instance.players) |*player| {
                        if (player.id == sender.id) {
                            player.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
                        }
                    }
                }
                position_comp.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
            }

            try events.enqueue(.entity_movement, .{ .entity = entity });
        }
    }
}

pub fn onEntitySimplyMoveInfoPackagePush(
    txn: *Transaction(pb.EntitySimplyMoveInfoPackagePush),
    movable_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
    events: *EventQueue,
) !void {
    const log = std.log.scoped(.client_movement);

    for (txn.message.MoveInfos.items) |data| {
        const entity, const position_comp = movable_entities.byNetId(data.EntityId) orelse {
            log.warn(
                "entity with id {d} is not movable (simply move push, sender: {d})",
                .{ data.EntityId, sender.id },
            );
            continue;
        };
        const controlled_by_player = controlled_entities.byNetId(data.EntityId) != null;

        if (data.Location) |location| {
            if (controlled_by_player) {
                for (scene.instance.players) |*player| {
                    if (player.id == sender.id) {
                        player.location = .{ location.X, location.Y, location.Z };
                    }
                }
            }
            position_comp.location = .{ location.X, location.Y, location.Z };

            if (data.Rotation) |rotation| {
                if (controlled_by_player) {
                    for (scene.instance.players) |*player| {
                        if (player.id == sender.id) {
                            player.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
                        }
                    }
                }
                position_comp.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
            }

            try events.enqueue(.entity_movement, .{ .entity = entity });
        } else if (data.Rotation) |rotation| {
            if (controlled_by_player) {
                for (scene.instance.players) |*player| {
                    if (player.id == sender.id) {
                        player.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
                    }
                }
            }
            position_comp.rotation = .{ rotation.Roll, rotation.Pitch, rotation.Yaw };
            try events.enqueue(.entity_movement, .{ .entity = entity });
        }
    }
}

pub fn onApplySceneClientEntityIncIdRequest(
    txn: *Transaction(pb.ApplySceneClientEntityIncIdRequest),
    scene: *Scene,
    alloc: mem.Alloc,
    fs: *FileSystem,
    sender: @import("../../logic/PlayerID.zig"),
    config_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent }),
) !void {
    const log = std.log.scoped(.apply_scene_client_entity_inc_id);
    for (txn.message.EntityConfigId.items, 0..) |config_id, i| {
        log.debug("received entity config id [{d}]: {d}", .{ i, config_id });
    }

    var client_entity_info_list: std.ArrayList(pb.ClientEntityInfoPb) = .empty;

    for (txn.message.EntityConfigId.items) |config_id| {
        var found_net_id: ?i64 = null;

        var it = config_entities.iterator;
        while (it.next()) |comps| {
            const entity = comps[0];
            const config = comps[1];
            if (config.config_id == config_id) {
                found_net_id = entity.net_id;
                break;
            }
        }

        if (found_net_id == null) {
            const entity = try scene.spawn(alloc.gpa, fs, .{
                Scene.Entity.ConfigComponent{
                    .camp = 0,
                    .state = .default,
                    .entity_type = .scene_entity,
                    .config_type = .template,
                    .config_id = config_id,
                },
                Scene.Entity.PositionComponent{
                    .location = [_]f32{ -10000.0, -10000.0, -10000.0 },
                    .rotation = [_]f32{ 0.0, 0.0, 0.0 },
                },
                Scene.Entity.PlayerIDComponent{ .id = sender.id },
                Scene.Entity.ActorVisibleMarker{},
            });
            log.debug("spawned client entity config_id={d} net_id={d}", .{ config_id, entity.net_id });
            found_net_id = entity.net_id;
        }

        const net_id = found_net_id.?;
        const info: pb.ClientEntityInfoPb = .{
            .EntityConfigId = config_id,
            .IsClientEntityConfig = true,
            .DOLLARFy = .{ .IncId = net_id },
            .WFy = .{ .ServerRealExist = true },
        };

        try client_entity_info_list.append(alloc.arena, info);
    }

    txn.respond(.{
        .ErrorCode = .Success,
        .InstId = scene.instance_id,
        .ClientEntityInfo = client_entity_info_list,
    });
}
