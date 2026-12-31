const std = @import("std");
const pb = @import("proto").pb;
const mem = @import("../../mem.zig");
const FileSystem = @import("common").FileSystem;
const sliceToArrayList = @import("../component/entity/EntityComponentStorage.zig").sliceToArrayList;
const Assets = @import("../../data/Assets.zig");
const RoleEntityTemplates = @import("../templates/RoleEntityTemplates.zig");
const PlayerEntityTemplates = @import("../templates/PlayerEntityTemplates.zig");
const EventQueue = @import("../EventQueue.zig");
const PlayerID = @import("../PlayerID.zig");
const Scene = @import("../Scene.zig");
const SceneInstance = @import("../../fs/SceneInstance.zig");
const Connection = @import("../../network/Connection.zig");
const BuffTimerScheduler = @import("../schedulers/BuffTimerScheduler.zig");
const DirtySaveQueue = @import("../schedulers/DirtySaveQueue.zig");
const PlayerBasicComponent = @import("../component/player/PlayerBasicComponent.zig");
const PlayerSceneComponent = @import("../component/player/PlayerSceneComponent.zig");
const PlayerRoleComponent = @import("../component/player/PlayerRoleComponent.zig");
const PlayerWeaponComponent = @import("../component/player/PlayerWeaponComponent.zig");
const PlayerMotorComponent = @import("../component/player/PlayerMotorComponent.zig");
const PlayerEchoComponent = @import("../component/player/PlayerEchoComponent.zig");
const PlayerMechaComponent = @import("../component/player/PlayerMechaComponent.zig");
const file_util = @import("../../fs/file_util.zig");
const FormationInfo = @import("../../fs/FormationInfo.zig");
const RoleInfo = @import("../../fs/RoleInfo.zig");
const autopilot = @import("../helpers/autopilot.zig");
const Entity = Scene.Entity;
const Io = std.Io;
const quest_runner = @import("../quest_runner.zig");
const PlayerQuestComponent = @import("../component/player/PlayerQuestComponent.zig");
const PlayerSideQuestComponent = @import("../component/player/PlayerSideQuestComponent.zig");
const PlayerInventoryComponent = @import("../component/player/PlayerInventoryComponent.zig");
const PlayerWorldComponent = @import("../component/player/PlayerWorldComponent.zig");
const PlayerDungeonComponent = @import("../component/player/PlayerDungeonComponent.zig");
const lahai_roi_dungeon_id = 906;
const roulette_slot_count = 8;
const fresh_player = @import("../helpers/fresh_player.zig");

fn rouletteSkillIds(arena: std.mem.Allocator, ids: []const i32) !std.ArrayList(i32) {
    const items = try arena.alloc(i32, roulette_slot_count);
    @memset(items, 0);
    const count = @min(ids.len, roulette_slot_count);
    @memcpy(items[0..count], ids[0..count]);
    return sliceToArrayList(i32, items);
}

fn notifyTransportRoadways(fs: *FileSystem, alloc: mem.Alloc, scene: *Scene, conn: *Connection, assets: *const Assets, io: std.Io) !void {
    const instance_dungeon = assets.tables.instance_dungeon.getDataById(scene.instance_id) orelse return;
    const roads = try autopilot.roadIdsForMap(fs, alloc, instance_dungeon.MapConfigId);
    if (roads.items.len == 0) return;

    try conn.push(alloc.gpa, io, pb.SceneRoadSyncNotify{
        .InstanceId = scene.instance_id,
        .EnabledRoads = roads,
    });
}

fn notifyInfrastructureRoadData(alloc: mem.Alloc, conn: *Connection, assets: *const Assets, io: std.Io) !void {
    var roads: std.ArrayList(pb.InfrOneRoad) = .empty;
    for (assets.tables.infr_road_build.items) |cfg| {
        if (cfg.DungeonId != lahai_roi_dungeon_id) continue;

        try roads.append(alloc.arena, .{
            .RoadId = cfg.Id,
            .status = .InfrStatusComplete,
            .CompleteTime = 0,
            .TotalGiftCount = 0,
            .LastGiftTime = 0,
        });
    }

    try conn.push(alloc.gpa, io, pb.InfrRoadUpdateNotify{
        .RoadInfo = .{ .Roads = roads },
    });
}

fn containsI32(items: []const i32, value: i32) bool {
    for (items) |item| {
        if (item == value) return true;
    }
    return false;
}

fn appendUniqueI32(items: *std.ArrayList(i32), arena: std.mem.Allocator, value: i32) !void {
    if (containsI32(items.items, value)) return;
    try items.append(arena, value);
}

fn appendCompletedRoadDataLayers(scene_info: *pb.SceneInformation, assets: *const Assets, arena: std.mem.Allocator) !void {
    var repaired_layers: std.ArrayList(i32) = .empty;
    var unrepaired_layers: std.ArrayList(i32) = .empty;

    for (assets.tables.infr_road_build.items) |cfg| {
        if (cfg.DungeonId != lahai_roi_dungeon_id) continue;

        for (cfg.LoadDataLayers) |layer| {
            try appendUniqueI32(&repaired_layers, arena, layer);
        }
        for (cfg.UnloadDataLayers) |layer| {
            try appendUniqueI32(&unrepaired_layers, arena, layer);
        }
    }

    var data_layers: std.ArrayList(i32) = .empty;
    for (scene_info.DataLayers.items) |layer| {
        if (!containsI32(unrepaired_layers.items, layer)) {
            try appendUniqueI32(&data_layers, arena, layer);
        }
    }
    for (repaired_layers.items) |layer| {
        try appendUniqueI32(&data_layers, arena, layer);
    }

    scene_info.DataLayers = data_layers;
}

pub fn handleScenePendingUpdates(
    _: EventQueue.Dequeue(.scene_pending_updates),
    scene: *Scene,
    conn: *Connection,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    var data: std.ArrayList(pb.CombatReceiveData) = .empty;
    _ = try scene.appendBattleStateNotify(alloc.arena, &data);
    const combine_detaches = scene.pendingCombineDetaches();
    for (combine_detaches) |detach| try data.append(alloc.arena, Scene.removeCombineNotify(detach));
    if (data.items.len == 0) return;

    try conn.push(alloc.gpa, io, pb.CombatReceivePackNotify{ .Data = data });
    for (combine_detaches) |detach| try scene.signalFsmDissolveCombine(alloc.gpa, detach.combine_entity_id);
    scene.clearPendingCombineDetaches();
}

pub fn exploreSkillNotify(alloc: mem.Alloc, scene: *Scene, conn: *Connection, io: std.Io) !void {
    var roulette_info: std.ArrayList(pb.ExploreSkillRoulette) = .empty;
    defer roulette_info.deinit(alloc.gpa);
    try roulette_info.append(alloc.gpa, .{
        .SkillIds = try rouletteSkillIds(alloc.arena, scene.explore_tools_info.roulette),
        .ExtraItemId = scene.explore_tools_info.explore_extra_item_id,
        .ExploreSkill = scene.explore_tools_info.active_explore_skill,
    });
    try roulette_info.append(alloc.gpa, .{
        .SkillIds = try rouletteSkillIds(alloc.arena, scene.explore_tools_info.function_roulette),
        .ExtraItemId = scene.explore_tools_info.function_extra_item_id,
        .ExploreSkill = scene.explore_tools_info.active_function_skill,
    });
    try roulette_info.append(alloc.gpa, .{});
    try roulette_info.append(alloc.gpa, .{
        .SkillIds = try rouletteSkillIds(alloc.arena, scene.explore_tools_info.motorcycle_roulette),
        .ExtraItemId = scene.explore_tools_info.motorcycle_extra_item_id,
        .ExploreSkill = scene.explore_tools_info.active_motorcycle_skill,
    });
    try roulette_info.append(alloc.gpa, .{
        .SkillIds = try rouletteSkillIds(alloc.arena, scene.explore_tools_info.mecha_roulette),
        .ExtraItemId = scene.explore_tools_info.mecha_extra_item_id,
        .ExploreSkill = scene.explore_tools_info.active_mecha_skill,
    });

    const vision_explore_notify: pb.VisionExploreSkillNotify = .{
        .ExploreSkill = scene.explore_tools_info.active_explore_skill,
    };
    try conn.push(alloc.gpa, io, pb.ExploreToolAllNotify{
        .ExploreSkill = scene.explore_tools_info.active_explore_skill,
        .SkillList = sliceToArrayList(i32, scene.explore_tools_info.unlocked_explore_skills),
    });
    try conn.push(alloc.gpa, io, pb.ExploreSkillRouletteUpdateNotify{
        .RouletteInfo = roulette_info,
    });
    try conn.push(alloc.gpa, io, vision_explore_notify);
}

fn has_scene_data(fs: *FileSystem, arena: std.mem.Allocator, player_id: i32) bool {
    const path = std.fmt.allocPrint(arena, "player/{d}/scene", .{player_id}) catch return false;
    const dir = fs.root_dir.openDir(fs.io, path, .{ .iterate = true }) catch return false;
    defer dir.close(fs.io);
    var it = dir.iterate();
    while (it.next(fs.io) catch return false) |entry| {
        if (entry.kind == .directory) return true;
    }
    return false;
}

pub fn onInitialSceneJoin(
    event: EventQueue.Dequeue(.initial_scene_join),
    events: *EventQueue,
    fs: *FileSystem,
    alloc: mem.Alloc,
    player_id: PlayerID,
    assets: *const Assets,
    scene_comp: *PlayerSceneComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    basic_comp: *PlayerBasicComponent,
    cur_scene: *?Scene,
    buff_timers: *BuffTimerScheduler,
    dirty_saves: *DirtySaveQueue,
    io: Io,
) !void {
    const log = std.log.scoped(.initial_scene_join);
    const no_scene_data = !has_scene_data(fs, alloc.arena, scene_comp.player_id);
    const now_ms = (Io.Clock.awake).now(io).toMilliseconds();

    if (cur_scene.*) |*active_scene| {
        try dirty_saves.captureWorldEnergy(alloc.gpa, active_scene, assets, role_comp, now_ms);
        try DirtySaveQueue.saveAllBuffs(
            alloc.gpa,
            fs,
            active_scene,
            buff_timers,
            assets,
            now_ms,
        );
    }

    try dirty_saves.flush(
        alloc.gpa,
        fs,
        role_comp,
        weapon_comp,
        if (cur_scene.*) |*active_scene| active_scene else null,
        buff_timers,
        assets,
        now_ms,
    );

    if (cur_scene.*) |*scene| {
        scene.deinit(alloc.gpa, fs);
        cur_scene.* = null;
    }
    buff_timers.reset(alloc.gpa);

    const instance_dungeon = assets.tables.instance_dungeon.getDataById(scene_comp.last_scene_info.instance_id) orelse {
        // TODO: fallback to default instance id?
        log.err(
            "player({d}) last scene instance id {d} doesn't exist",
            .{ player_id.id, scene_comp.last_scene_info.instance_id },
        );
        return;
    };

    var scene = try Scene.init(alloc.gpa, fs, player_id.id, instance_dungeon.Id);
    errdefer scene.deinit(alloc.gpa, fs);

    if (scene.instance.players.len == 0) {
        // A new scene. Player should be spawned.
        // TODO: add a check that actually searches for a player with matching ID. However this is only useful for MP, I guess?

        scene.instance.players = try alloc.gpa.alloc(SceneInstance.Player, 1);
        scene.instance.players[0] = .{
            .id = player_id.id,
            .location = event.data.location orelse .{
                @floatFromInt(instance_dungeon.BornPosition[0]),
                @floatFromInt(instance_dungeon.BornPosition[1]),
                @floatFromInt(instance_dungeon.BornPosition[2]),
            },
            .rotation = event.data.rotation orelse .{
                @floatFromInt(instance_dungeon.BornRotation[0]),
                @floatFromInt(instance_dungeon.BornRotation[1]),
                @floatFromInt(instance_dungeon.BornRotation[2]),
            },
        };
    } else if (event.data.location) |location| {
        scene.instance.players[0] = .{
            .id = player_id.id,
            .location = location,
            .rotation = event.data.rotation orelse .{
                @floatFromInt(instance_dungeon.BornRotation[0]),
                @floatFromInt(instance_dungeon.BornRotation[1]),
                @floatFromInt(instance_dungeon.BornRotation[2]),
            },
        };
    }

    if (no_scene_data and scene.explore_tools_info.unlocked_explore_skills.len == 0) {
        // The first Scene. Basic data should be initialized.
        scene.explore_tools_info.unlocked_explore_skills = blk: {
            var list: std.ArrayList(i32) = .empty;
            for (assets.tables.explore_tools.items) |tool| {
                if (tool.Authorization.map.entries.len == 0) {
                    try list.append(alloc.gpa, tool.PhantomSkillId);
                }
            }
            break :blk try list.toOwnedSlice(alloc.gpa);
        };
        if (scene.explore_tools_info.roulette.len == 0)
            scene.explore_tools_info.roulette = try alloc.gpa.dupe(i32, &[_]i32{ 6002, 1001, 1007, 1015, 1029, 1009, 7013, 0 });
        if (scene.explore_tools_info.motorcycle_roulette.len == 0)
            scene.explore_tools_info.motorcycle_roulette = try alloc.gpa.dupe(i32, &[_]i32{ 6001, 6003, 6007, 6011, 6012, 6020, 1029, 0 });
        if (scene.explore_tools_info.mecha_roulette.len == 0)
            scene.explore_tools_info.mecha_roulette = try alloc.gpa.dupe(i32, &[_]i32{ 7007, 7009, 7011, 6003, 0, 0, 1029, 0 });
    }

    fresh_player.ensureValidFormation(&scene.formation_info, assets, basic_comp.info.attributes.sex);

    const new_scene_now_ms = (Io.Clock.awake).now(io).toMilliseconds();
    try buff_timers.ensureAllRegistered(alloc.gpa, &scene, assets, new_scene_now_ms);
    buff_timers.syncAllLeftDurations(&scene, new_scene_now_ms);
    try scene.save(fs, alloc.gpa);
    try events.enqueue(.scene_switch, .{
        .pending_flow = event.data.pending_flow,
    });
    cur_scene.* = scene;
}

pub fn notifyJoinScene(
    event: EventQueue.Dequeue(.scene_switch),
    dungeon_comp: *PlayerDungeonComponent,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    events: *EventQueue,
    fs: *FileSystem,
    assets: *const Assets,
    conn: *Connection,
    alloc: mem.Alloc,
    player_id: PlayerID,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *PlayerBasicComponent, // we'll have to be able to query for component of each individual player if we're going to implement MP
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    motor_comp: *PlayerMotorComponent,
    echo_comp: *PlayerEchoComponent,
    mecha_comp: *PlayerMechaComponent,
    scene: *Scene,
    buff_timers: *BuffTimerScheduler,
    io: Io,
) !void {
    const log = std.log.scoped(.scene_join);
    try exploreSkillNotify(alloc, scene, conn, io);
    var scene_info: pb.SceneInformation = .{
        .InstanceId = scene.instance_id,
        .OwnerId = scene.instance.owner_id,
        .CurContextId = player_id.id,
        .Mode = .Single,
        .SceneBulletOwnerId = 2, // todo: unhardcode this
    };

    scene_info.TimeInfo = .{
        .Hour = scene.instance.map_time.hour,
        .Minute = scene.instance.map_time.minute,
        .OwnerTimeClockTimeSpan = scene.instance.map_time.owner_clock_time_span,
    };

    const instance_dungeon = assets.tables.instance_dungeon.getDataById(scene_comp.last_scene_info.instance_id) orelse {
        // TODO: fallback to default instance id?
        log.err(
            "player({d}) last scene instance id {d} doesn't exist",
            .{ player_id.id, scene_comp.last_scene_info.instance_id },
        );
        return;
    };
    if (instance_dungeon.Id == lahai_roi_dungeon_id) {
        try appendCompletedRoadDataLayers(&scene_info, assets, alloc.arena);
    }

    for (scene.instance.players) |scene_player| {
        if (scene_player.id == player_id.id) {
            var fight_role_groups: std.ArrayList(pb.FightRoleInfos) = .empty;

            const cur_idx = std.math.cast(usize, scene.formation_info.cur_formation) orelse 0;
            const formation = &scene.formation_info.formations[if (cur_idx < scene.formation_info.formations.len) cur_idx else 0];
            var infos: pb.FightRoleInfos = .{
                .GroupType = scene_player.group_type,
                .CurRole = formation.cur_role,
                .LivingStatus = .Alive, // TODO: keep track of this
            };

            const player_scene_entity = try PlayerEntityTemplates.createPlayerSceneEntity(
                fs,
                scene,
                alloc,
                player_id.id,
                assets,
            );
            _ = try PlayerEntityTemplates.createSceneBattleEntity(fs, scene, alloc, player_id.id, assets);
            const motorcycle_entity = try PlayerEntityTemplates.createMotorcycleEntity(
                fs,
                scene,
                alloc,
                player_id.id,
                assets,
                motor_comp,
            );
            _ = try PlayerEntityTemplates.ensureMotorcycleCompanionEntity(
                fs,
                scene,
                alloc,
                player_id.id,
                assets,
                motorcycle_entity,
                player_scene_entity,
            );
            const MechaJoin = struct { Entity, i32 };
            const mecha_result: ?MechaJoin = blk: {
                if (mecha_comp.info.equipped_model == 0) break :blk null;
                const created = RoleEntityTemplates.createMechaEntity(
                    fs,
                    scene,
                    alloc,
                    player_id.id,
                    assets,
                    role_comp,
                    weapon_comp,
                    echo_comp,
                    mecha_comp,
                    instance_dungeon,
                ) catch |err| switch (err) {
                    error.MechaModelNotFound,
                    error.MechaSuitNotFound,
                    error.MechaRoleNotOwned,
                    error.MechaWeaponNotFound,
                    => break :blk null,
                    else => return err,
                };
                break :blk created;
            };

            const slice = scene.entities.slice();
            var followers_buf: std.ArrayList(Entity.FollowerComponent.Entry) = .empty;
            try followers_buf.ensureTotalCapacity(alloc.gpa, 8);
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerDefault) });
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerExploreSkill) });
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerAuxiliary) });
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerSpecialItem) });
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerMax) });
            followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerMotor), .EntityId = motorcycle_entity.net_id });
            if (mecha_result) |mecha| {
                followers_buf.appendAssumeCapacity(.{ .Type = @intFromEnum(pb.FollowerType.EPlayerFollowerMecha), .EntityId = mecha[0].net_id });
            }
            const followers = try followers_buf.toOwnedSlice(alloc.gpa);
            slice.items(.follower)[player_scene_entity.index].?.list = followers;
            const storage = scene.entities.get(player_scene_entity.index);
            try storage.save(alloc.arena, fs, player_id.id, scene.instance_id);

            for (&formation.roles) |*maybe_role| if (maybe_role.*) |*role| {
                const entity = try RoleEntityTemplates.createRoleEntity(
                    fs,
                    scene,
                    alloc,
                    player_id.id,
                    assets,
                    role_comp,
                    weapon_comp,
                    echo_comp,
                    instance_dungeon,
                    role.role_id,
                );
                role.entity_id = entity.net_id;
                try infos.FightRoleInfos.append(alloc.arena, .{
                    .RoleId = role.role_id,
                    .EntityId = entity.net_id,
                    .OnStageWithoutControl = role.on_stage_without_control,
                });
            };

            if (mecha_result) |mecha| {
                try infos.FightRoleInfos.append(alloc.arena, .{
                    .RoleId = mecha[1],
                    .EntityId = mecha[0].net_id,
                    .OnStageWithoutControl = false,
                });
            }

            try fight_role_groups.append(alloc.arena, infos);

            try scene_info.PlayerInfos.append(alloc.arena, .{
                .PlayerId = player_id.id,
                .PlayerName = basic_comp.info.attributes.name,
                .Level = basic_comp.info.attributes.level,
                .GroupType = scene_player.group_type,
                .Location = .{ // maybe it should be extracted from the active entity instead of storing it? Not quite sure.
                    .X = scene_player.location[0],
                    .Y = scene_player.location[1],
                    .Z = scene_player.location[2],
                },
                .Rotation = .{
                    .Roll = scene_player.rotation[0],
                    .Pitch = scene_player.rotation[1],
                    .Yaw = scene_player.rotation[2],
                },
                .FightRoleInfos = fight_role_groups,
                .CurRole = formation.cur_role,
                .VehiclePlayerData = .{},
                .PlayerPrefix = 1,
                .PlayerGEIncHandle = 0,
                .Gravity = .{},
            });

            break;
        }
    } else {
        // Shouldn't happen unless scene instance file is corrupted. Maybe should log it as well?
        return error.PlayerNotFoundInScene;
    }
    const now_ms = (Io.Clock.awake).now(io).toMilliseconds();
    try buff_timers.ensureAllRegistered(alloc.gpa, scene, assets, now_ms);
    buff_timers.syncAllLeftDurations(scene, now_ms);
    const fsm_clock: Io.Clock = .awake;
    try scene.initFsmRuntimes(alloc.gpa, fsm_clock.now(io).toMilliseconds());
    try scene.save(fs, alloc.gpa);

    var aoi: pb.PlayerSceneAoiData = .{};

    const entities = scene.entities.slice();
    for (0..entities.len) |index| {
        const storage = entities.get(index);
        const entity = try storage.entityToProto(storage.entity_id.net_id, alloc, assets);
        try aoi.Entities.append(alloc.arena, entity);
    }

    scene_info.AoiData = aoi;
    const sent_layer = if (scene_info.InstanceId == 1541)
        try quest_runner.applyVaultLayers(&scene_info, alloc.arena, quest_runner.returningToVault(dungeon_comp), quest_comp.info.hasFinished(122000010) or side_quest.quest.info.hasFinished(122000010))
    else
        try quest_runner.applyRouteLayers(&scene_info, alloc.arena);

    try conn.push(alloc.gpa, io, pb.JoinSceneNotify{
        .MaxEntityId = 0,
        .SceneInfo = scene_info,
        .TransitionOption = .{},
    });

    scene.sent_route_layer = sent_layer;
    try events.enqueue(.after_scene_join, .{
        .pending_flow = event.data.pending_flow,
    });
}

pub fn formationUpdateNotify(
    _: EventQueue.Dequeue(.update_formations),
    conn: *Connection,
    scene: *Scene,
    query: Scene.Query(&.{
        Entity,
        *Entity.AttributeComponent,
    }),
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    alloc: mem.Alloc,
    io: std.Io,
) !void {
    const log = std.log.scoped(.update_formations);

    var update_formation_notify: pb.UpdateFormationNotify = .default;
    const main_scene_player = scene.instance.players[0];
    var formations: std.ArrayList(pb.FightFormationNotifyInfo) = .empty;

    for (scene.formation_info.formations, 1..) |formation, i| {
        const has_any_role = for (formation.roles) |maybe_role| {
            if (maybe_role != null) break true;
        } else false;
        if (!has_any_role) continue;
        const id: i32 = @intCast(i);
        var role_infos: std.ArrayList(pb.FormationRoleInfo) = .empty;

        for (formation.roles) |maybe_role| {
            const role = maybe_role orelse continue;

            const role_info = role_comp.role_map.get(role.role_id) orelse {
                log.warn("role {} not found in role_map, skipping", .{role.role_id});
                continue;
            };
            const weapon_info = weapon_comp.weapon_map.get(role_info.weapon) orelse {
                log.warn("weapon {} not found for formation role {}, skipping", .{ role_info.weapon, role.role_id });
                continue;
            };
            var dress_list: std.ArrayList(i32) = .empty;
            defer dress_list.deinit(alloc.arena);
            for (role_info.ornaments) |ornament| {
                try dress_list.append(alloc.arena, ornament.ornament_id);
            }

            if (role.entity_id != -1) {
                if (query.byNetId(role.entity_id)) |comps| {
                    const attribute_comp = comps[1];
                    try role_infos.append(alloc.arena, pb.FormationRoleInfo{
                        .roleId = role.role_id,
                        .MaxHp = attribute_comp.attributes[@intFromEnum(pb.EAttributeType.LifeMax)].current,
                        .CurHp = attribute_comp.attributes[@intFromEnum(pb.EAttributeType.Life)].current,
                        .Level = attribute_comp.attributes[@intFromEnum(pb.EAttributeType.Lv)].current,
                        .SkillBranchId = role_info.skill_branch,
                        .RoleSkinId = role_info.role_skin_id,
                        .WeaponBreachLevel = weapon_info.breach,
                        .WeaponId = weapon_info.id,
                        .WeaponSkinId = role_info.weapon_skin_id,
                        .DressList = dress_list,
                    });
                    continue;
                }
            }

            try role_infos.append(alloc.arena, pb.FormationRoleInfo{
                .roleId = role.role_id,
                .MaxHp = role_info.base_prop[@intFromEnum(pb.EAttributeType.LifeMax)],
                .CurHp = role_info.base_prop[@intFromEnum(pb.EAttributeType.Life)],
                .Level = role_info.level,
                .SkillBranchId = role_info.skill_branch,
                .RoleSkinId = role_info.role_skin_id,
                .WeaponBreachLevel = weapon_info.breach,
                .WeaponId = weapon_info.id,
                .WeaponSkinId = role_info.weapon_skin_id,
                .DressList = dress_list,
            });
        }

        try formations.append(alloc.arena, pb.FightFormationNotifyInfo{
            .FormationId = id,
            .Name = formation.name orelse "",
            .CurRole = formation.cur_role,
            .RoleInfos = role_infos,
            .IsCurrent = scene.formation_info.cur_formation == i - 1,
        });
    }

    try update_formation_notify.PlayersFormations.append(alloc.arena, pb.PlayerFightFormations{
        .Formations = formations,
        .PlayerId = main_scene_player.id,
    });

    for (update_formation_notify.PlayersFormations.items) |pf| {
        log.debug("Player {} formations:", .{pf.PlayerId});
        for (pf.Formations.items) |f| {
            log.debug(
                "  Formation {} cur={} roles={any}, is_current {}",
                .{ f.FormationId, f.CurRole, f.RoleInfos.items, f.IsCurrent },
            );
        }
    }

    try conn.push(alloc.gpa, io, update_formation_notify);
}

pub fn afterSceneJoin(
    event: EventQueue.Dequeue(.after_scene_join),
    events: *EventQueue,
    scene: *Scene,
    conn: *Connection,
    fs: *FileSystem,
    assets: *const Assets,
    io: Io,
    player_id: PlayerID,
    alloc: mem.Alloc,
    quest_comp: *PlayerQuestComponent,
    side_quest: *PlayerSideQuestComponent,
    scene_comp: *PlayerSceneComponent,
    basic_comp: *const PlayerBasicComponent,
    inventory_comp: *PlayerInventoryComponent,
    world_comp: *PlayerWorldComponent,
    dungeon_comp: *PlayerDungeonComponent,
    role_comp: *PlayerRoleComponent,
    weapon_comp: *PlayerWeaponComponent,
    echo_comp: *PlayerEchoComponent,
) !void {
    if (assets.tables.instance_dungeon.getDataById(scene.instance_id)) |inst|
        try dungeon_comp.joinScene(fs, alloc.arena, scene.instance_id, inst.InstType);
    // The client's LevelPlayModel drops its whole processing set ($pi) on every
    // scene (re)join, so the server's mirror must start empty too; otherwise a
    // play entered before this join would never be re-announced.
    world_comp.level_play_inside_now.clearRetainingCapacity();
    try conn.push(alloc.gpa, io, pb.AfterJoinSceneNotify{});
    try conn.push(alloc.gpa, io, pb.SwitchBattleModeNotify{});
    try notifyTransportRoadways(fs, alloc, scene, conn, assets, io);
    try notifyInfrastructureRoadData(alloc, conn, assets, io);

    const rtc: Io.Clock = .real;
    const monotonic_clock: Io.Clock = .awake;
    const now_ms = rtc.now(io).toMilliseconds();
    const monotonic_now = monotonic_clock.now(io).toMilliseconds();
    scene.scene_time.reset(now_ms, monotonic_now);
    try scene.initFsmRuntimes(alloc.gpa, monotonic_now);
    try conn.push(alloc.gpa, io, pb.TimeCheckNotify{
        .ClientTime = 0,
        .ServerTime = now_ms,
        .ServerCombatTime = now_ms,
        .ServerStopTime = now_ms,
        .ServerFlowTimestamp = scene.scene_time.currentFlowTimestamp(monotonic_now),
    });
    try events.enqueue(.update_formations, .{});

    // The client's FormationAttributeModel.OnInit seeds every attribute from
    // db_formationproperty (InitValue/InitMax/InitRecoveryRate) and then
    // Time-advances Value by Speed = InitRecoveryRate.  Sending the table
    // rows is what keeps the stamina gauge and the ascent bar in step; the
    // previous hand-written trio had a fake Max (24000) for Id 1 whose real
    // InitMax is 14000, so the bar could never fill correctly.
    var formation_attrs: std.ArrayList(pb.FormationAttr) = .empty;
    for (assets.tables.formation_property.items) |row| {
        try formation_attrs.append(alloc.arena, .{
            .AttrId = row.Id,
            .Ratio = row.InitRecoveryRate,
            .BaseMaxValue = row.InitMax,
            .MaxValue = row.InitMax,
            .CurrentValue = row.InitValue,
        });
    }
    const formation_attr_notify: pb.FormationAttrNotify = .{
        .Duration = 1534854458,
        .FormationAttrs = formation_attrs,
    };
    try conn.push(alloc.gpa, io, formation_attr_notify);

    // Keep stock client presentation. No optional join-time JS patches.
    _ = player_id;
    if (event.data.pending_flow) |flow| {
        try conn.push(alloc.gpa, io, pb.FlowStartNotify{
            .FlowIncId = flow.inc_id,
            .FlowListName = flow.namespace,
            .FlowId = flow.id,
            .StateId = flow.state,
        });
    }

    // The story engine stages its own cast, so it needs the player components
    // the plot party swaps between.
    scene.plot_party = .{ .roles = role_comp, .weapons = weapon_comp, .echoes = echo_comp };

    if (assets.story.quests.len != 0) {
        const quest_ctx: quest_runner.Ctx = .{
            .qc = quest_comp,
            .scene = scene,
            .scene_comp = scene_comp,
            .basic_comp = basic_comp,
            .conn = conn,
            .fs = fs,
            .assets = assets,
            .events = events,
            .alloc = alloc,
            .io = io,
            .dungeon_comp = dungeon_comp,
            .inventory_comp = inventory_comp,
            .world_comp = world_comp,
            .sibling = &side_quest.quest,
            .side_quest_comp = side_quest,
        };
        quest_comp.scene_loading = true;
        quest_runner.onSceneJoin(quest_ctx) catch |err| {
            std.log.scoped(.quest).err("failed to start story: {t}", .{err});
        };

        // The story engine may have requested a scene switch; running the side
        // engine now would act on the scene that is about to be torn down.
        if (scene_comp.last_scene_info.instance_id != scene.instance_id) return;

        const side_ctx: quest_runner.Ctx = .{
            .qc = &side_quest.quest,
            .scene = scene,
            .scene_comp = scene_comp,
            .basic_comp = basic_comp,
            .conn = conn,
            .fs = fs,
            .assets = assets,
            .events = events,
            .alloc = alloc,
            .io = io,
            .dungeon_comp = dungeon_comp,
            .inventory_comp = inventory_comp,
            .world_comp = world_comp,
            .side = true,
            .sibling = quest_comp,
            .side_quest_comp = side_quest,
        };
        quest_runner.onSceneJoin(side_ctx) catch |err| {
            std.log.scoped(.quest).err("failed to resume side story: {t}", .{err});
        };
    }
}
