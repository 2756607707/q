const std = @import("std");
const pb = @import("proto").pb;
const Transaction = @import("../handlers.zig").Transaction;
const Connection = @import("../Connection.zig");
const Scene = @import("../../logic/Scene.zig");
const PlayerID = @import("../../logic/PlayerID.zig");
const mem = @import("../../mem.zig");
const EventQueue = @import("../../logic/EventQueue.zig");
const PositionComponent = @import("../../logic/component/entity/PositionComponent.zig");
const FileSystem = @import("common").FileSystem;
const Assets = @import("../../data/Assets.zig");
const BuffTimerScheduler = @import("../../logic/schedulers/BuffTimerScheduler.zig");
const DailyResetScheduler = @import("../../logic/schedulers/DailyResetScheduler.zig");
const entity_proto = @import("../../logic/helpers/entity_proto.zig");
const tower_flow = @import("../../logic/helpers/tower_flow.zig");
const daily_progress = @import("../../logic/helpers/daily_progress.zig");
const PlayerBasicComponent = @import("../../logic/component/player/PlayerBasicComponent.zig");

// PlayerMotionRequest.Motion: 8 = 极限闪避, 9 = 逆势回击.
const motion_limit_dodge: i32 = 8;
const motion_counter_attack: i32 = 9;

pub fn onSceneTraceRequest(txn: *Transaction(pb.SceneTraceRequest)) !void {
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
    const add_days: i64 = @intCast(txn.message.AddDays);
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
    std.log.scoped(.scene_date).debug("scene date update add_days={d} hour={d} minute={d} reason={?} date={d}", .{
        txn.message.AddDays, txn.message.Hour, txn.message.Minute, txn.message.Reason, curr_date,
    });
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

    const entity = entities.byNetId(txn.message.EntityId) orelse return error.EntityNotFound;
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
        // CreatureController opens an error tip and skips SetEntityEnable when
        // Q4n !== KRs, which would leave the entity dormant on every activation.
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
        const motion_id = @intFromEnum(motion);
        if (motion_id == motion_limit_dodge or motion_id == motion_counter_attack) {
            daily_progress.bump(.{
                .gpa = alloc.gpa,
                .arena = alloc.arena,
                .fs = fs,
                .player_id = basic_comp.player_id,
            }, .dodge_counter, 1);
        }
    }
    // PlayerMotionResponse declares ErrorId@8; the callback ignores it, but a
    // client-side `undefined` error id on a motion reply is still a false
    // failure signal, so answer with Success.
    txn.respond(.{ .ErrorId = .Success });
}

/// The client asks for the position of one entity by its config id
/// (`MapUtil.GetEntityPosition` → `RequestEntityPosition(instanceId, pbDataId)`),
/// e.g. to aim a quest tracker arrow. The request carries the config id in
/// `ConfigId` and the dungeon in `DungeonInstanceId`. Answering with the player's
/// own position (what this used to do) points every tracker back at the player.
pub fn onEntityPositionRequest(
    txn: *Transaction(pb.EntityPositionRequest),
    scene: *Scene,
    position_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent }),
) !void {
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
    // CreatureController.SceneLoadingFinishRequest opens an error tip whenever
    // Q4n !== KRs, and a null Optional ErrorCode is dropped from the wire
    // (undefined !== 0), so every scene entry would raise one. Set it.
    txn.respond(.{ .ErrorCode = .Success });
    const js = try std.Io.Dir.readFileAlloc(std.Io.Dir.cwd(), fs.io, "assets/scripts/misc_patches/flow_ender.js", alloc.gpa, std.Io.Limit.unlimited);
    defer alloc.gpa.free(js);
    try conn.push(alloc.gpa, io, pb.JSPatchNotify{ .Content = js });
    try events.enqueue(.quest_resume, .{});
}

fn currentRolePosition(
    scene: *Scene,
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) ?*Scene.Entity.PositionComponent {
    const cur_role = scene.formation_info.formations[@intCast(scene.formation_info.cur_formation)].cur_role;
    var it = controlled_roles.iterator;
    while (it.next()) |comps| {
        const config = comps[1];
        if (config.entity_type == .player and config.config_type == .character and config.config_id == cur_role) {
            return comps[2];
        }
    }
    return null;
}

pub fn onVehicleManipulateRequest(
    txn: *Transaction(pb.VehicleManipulateRequest),
    scene: *Scene,
    alloc: mem.Alloc,
    fs: *FileSystem,
    vehicles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.PositionComponent, *Scene.Entity.VehicleComponent }),
    controlled_roles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent, *Scene.Entity.PositionComponent, *Scene.Entity.DirectControlMarker }),
) !void {
    const vehicle, const vehicle_position, const vehicle_comp = vehicles.byNetId(txn.message.EntityId) orelse {
        txn.respond(.{ .ErrorCode = .ErrVehicleEntityNotExist });
        return;
    };

    vehicle_comp.occupied = txn.message.IsEntering;
    if (txn.message.IsEntering) {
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
    vehicles: Scene.Query(&.{ Scene.Entity, *Scene.Entity.VehicleComponent }),
) !void {
    const vehicle, const vehicle_comp = vehicles.byNetId(txn.message.VehicleCreatureId) orelse {
        txn.respond(.{ .ErrorCode = .ErrVehicleEntityNotExist });
        return;
    };

    vehicle_comp.occupied = txn.message.IsEntering;
    try scene.saveComponents(fs, alloc.gpa, vehicle, &.{Scene.Entity.VehicleComponent});
    txn.respond(.{ .ErrorCode = .Success });
}

pub fn onMovePackagePush(
    txn: *Transaction(pb.MovePackagePush),
    movable_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.PositionComponent }),
    controlled_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.DirectControlMarker }),
    scene: *Scene,
    sender: PlayerID,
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
                        player.location = .{ location.X, location.Y, location.Z };
                    }
                }
            }
            position_comp.location = .{ location.X, location.Y, location.Z };

            if (last_move_replay.Rotation) |rotation| {
                log.info("move rot entity={d} roll={d:.1} pitch={d:.1} yaw={d:.1} loc=({d:.0},{d:.0},{d:.0})", .{
                    data.EntityId, rotation.Roll, rotation.Pitch, rotation.Yaw,
                    location.X, location.Y, location.Z,
                });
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

pub fn onApplySceneClientEntityIncIdRequest(
    txn: *Transaction(pb.ApplySceneClientEntityIncIdRequest),
    scene: *Scene,
    alloc: mem.Alloc,
    fs: *FileSystem,
    assets: *const Assets,
    basic_comp: *const PlayerBasicComponent,
    sender: @import("../../logic/PlayerID.zig"),
    config_entities: Scene.Query(&.{ Scene.Entity, *Scene.Entity.ConfigComponent }),
) !void {
    const log = std.log.scoped(.apply_scene_client_entity_inc_id);
    for (txn.message.EntityConfigId.items, 0..) |config_id, i| {
        log.debug("received entity config id [{d}]: {d}", .{ i, config_id });
    }

    const babel_level = tower_flow.findBabelLevelByInstId(assets, scene.instance_id);
    const slash_stage = tower_flow.findActiveSlashStageForInstance(assets, scene.instance_id);
    const tower_inst = assets.tables.instance_dungeon.getDataById(scene.instance_id);
    const in_babel = babel_level != null and tower_inst != null;
    const in_slash = slash_stage != null and tower_inst != null;
    const tower_sim = in_babel or in_slash;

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
            if (in_babel and tower_inst != null) {
                if (tower_flow.findBabelKillable(assets, tower_inst.?, config_id)) |killable| {
                    const entity = try tower_flow.spawnBabelKillable(
                        scene,
                        fs,
                        assets,
                        basic_comp,
                        alloc,
                        &killable,
                        tower_inst.?.EntityLevel,
                        sender.id,
                    );
                    log.debug("spawned babel killable config_id={d} net_id={d}", .{ config_id, entity.net_id });
                    found_net_id = entity.net_id;
                }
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
            .WFy = .{ .ServerRealExist = !tower_sim },
        };

        try client_entity_info_list.append(alloc.arena, info);
    }

    txn.respond(.{
        .ErrorCode = 0,
        .InstId = scene.instance_id,
        .ClientEntityInfo = client_entity_info_list,
    });
}
